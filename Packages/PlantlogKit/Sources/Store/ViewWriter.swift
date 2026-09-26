import Domain
import GRDB

/// Writes records into the query tables of cache.sqlite.
enum ViewWriter {
    static let tables = ["plantTag", "plant", "application", "eventPlant", "event", "ingredient", "material", "vendor", "fair"]

    /// Replaces every row. `remote` tells which records have unsent changes.
    static func rebuild(_ db: Database, remote: RecordSet, effective: RecordSet) throws {
        for table in tables {
            try db.execute(sql: "DELETE FROM \(table)")
        }
        for record in effective.all {
            try insert(record, pending: remote[record.ref] != record, db)
        }
    }

    /// Rewrites only the rows whose record or unsent state changed.
    static func update(
        _ db: Database,
        from old: (remote: RecordSet, effective: RecordSet),
        to new: (remote: RecordSet, effective: RecordSet)
    ) throws {
        var refs = Set(old.effective.refs)
        refs.formUnion(new.effective.refs)
        for ref in refs {
            let before = old.effective[ref]
            let after = new.effective[ref]
            let wasPending = before != nil && old.remote[ref] != before
            let isPending = after != nil && new.remote[ref] != after
            guard before != after || wasPending != isPending else { continue }
            try delete(ref, db)
            if let after {
                try insert(after, pending: isPending, db)
            }
        }
    }

    private static func table(_ kind: RecordKind) -> String {
        switch kind {
        case .plant: "plant"
        case .event: "event"
        case .material: "material"
        case .vendor: "vendor"
        case .fair: "fair"
        }
    }

    /// Child rows (tags, event plants, applications, ingredients) go with the
    /// parent row through ON DELETE CASCADE.
    private static func delete(_ ref: RecordRef, _ db: Database) throws {
        try db.execute(sql: "DELETE FROM \(table(ref.kind)) WHERE id = ?", arguments: [ref.id.rawValue])
    }

    private static func insert(_ record: Domain.Record, pending: Bool, _ db: Database) throws {
        let json = String(decoding: record.encoded(), as: UTF8.self)
        switch record {
        case .plant(let plant):
            let acquisition = plant.acquisition
            try db.execute(
                sql: """
                    INSERT INTO plant (id, label, name, scientificName, genus, status, acquiredOn, acquisitionMethod,
                      acquisitionForm, vendorId, fairId, price, currency, parentId, note, json, pending)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    plant.id.rawValue, plant.label, plant.name, plant.scientificName, plant.genus,
                    plant.status.rawValue, acquisition?.date?.rawValue, acquisition?.method?.rawValue,
                    acquisition?.form?.rawValue, acquisition?.vendorId?.rawValue, acquisition?.fairId?.rawValue,
                    acquisition?.price?.amount, acquisition?.price?.currency, plant.parentId?.rawValue, plant.note,
                    json, pending,
                ]
            )
            for (position, tag) in (plant.tags ?? []).enumerated() {
                try db.execute(
                    sql: "INSERT INTO plantTag (plantId, position, tag) VALUES (?, ?, ?)",
                    arguments: [plant.id.rawValue, position, tag]
                )
            }

        case .event(let event):
            try db.execute(
                sql: "INSERT INTO event (id, type, date, statusTo, note, json, pending) VALUES (?, ?, ?, ?, ?, ?, ?)",
                arguments: [
                    event.id.rawValue, event.type.rawValue, event.date.rawValue, event.statusChange?.to.rawValue,
                    event.note, json, pending,
                ]
            )
            for plantId in event.plantIds {
                try db.execute(
                    sql: "INSERT OR IGNORE INTO eventPlant (eventId, plantId) VALUES (?, ?)",
                    arguments: [event.id.rawValue, plantId.rawValue]
                )
            }
            for (position, application) in (event.applications ?? []).enumerated() {
                try db.execute(
                    sql: """
                        INSERT INTO application (eventId, position, materialId, dilution, amount, unit, method)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                        """,
                    arguments: [
                        event.id.rawValue, position, application.materialId.rawValue, application.dilution,
                        application.amount?.value.literal, application.amount?.unit.rawValue,
                        application.method?.rawValue,
                    ]
                )
            }

        case .material(let material):
            try db.execute(
                sql: """
                    INSERT INTO material (id, kind, name, form, useLimit, defaultDilution, inStock, note, json, pending)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    material.id.rawValue, material.kind.rawValue, material.name, material.form?.rawValue,
                    material.useLimit, material.defaultDilution, material.inStock, material.note, json, pending,
                ]
            )
            for (position, ingredient) in (material.ingredients ?? []).enumerated() {
                try db.execute(
                    sql: """
                        INSERT INTO ingredient (materialId, position, name, racCode, totalUseLimit)
                        VALUES (?, ?, ?, ?, ?)
                        """,
                    arguments: [
                        material.id.rawValue, position, ingredient.name, ingredient.racCode, ingredient.totalUseLimit,
                    ]
                )
            }

        case .vendor(let vendor):
            try db.execute(
                sql: "INSERT INTO vendor (id, name, kind, url, note, json, pending) VALUES (?, ?, ?, ?, ?, ?, ?)",
                arguments: [
                    vendor.id.rawValue, vendor.name, vendor.kind?.rawValue, vendor.url, vendor.note, json, pending,
                ]
            )

        case .fair(let fair):
            try db.execute(
                sql: "INSERT INTO fair (id, name, heldOn, venue, note, json, pending) VALUES (?, ?, ?, ?, ?, ?, ?)",
                arguments: [
                    fair.id.rawValue, fair.name, fair.heldOn?.rawValue, fair.venue, fair.note, json, pending,
                ]
            )
        }
    }
}
