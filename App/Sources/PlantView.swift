import Domain
import PhotosUI
import Store
import SwiftUI

/// 株のページ: what the plant is, how it is now, and its events.
struct PlantView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let id: ULID

    @State private var detail: PlantDetail?
    @State private var sheet: Sheet?
    @State private var picked: [PhotosPickerItem] = []
    @State private var shownPhoto: Photo?
    @State private var eventToDelete: EventDetail?
    @State private var showsAllEvents = false

    /// How many events show at first, so that the basic information stays near.
    private static let recentEvents = 5

    private enum Sheet: Identifiable {
        case edit(PlantDetail)
        case record
        case sprout(PlantSummary)
        case event(ULID)

        var id: String {
            switch self {
            case .edit: "edit"
            case .record: "record"
            case .sprout: "sprout"
            case .event(let id): id.rawValue
            }
        }
    }

    var body: some View {
        List {
            if let detail {
                photos(detail)
                if let seedCount = detail.plant.seedCount { seeds(detail, seedCount: seedCount) }
                now(detail.plant)
                events(detail)
                basics(detail)
            }
        }
        .overlay { if detail == nil { ProgressView() } }
        .navigationTitle(detail.map { [$0.plant.name, $0.plant.number].compactMap(\.self).joined(separator: " ") } ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("編集") { if let detail { sheet = .edit(detail) } }
                Button("記録", systemImage: "square.and.pencil") { sheet = .record }
            }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .edit(let detail): PlantEditView(plant: detail.plant, acquisition: detail.acquisition)
            case .record: RecordView(plantIds: [id])
            case .sprout(let lot): SproutView(lot: lot)
            case .event(let event): RecordView(eventId: event)
            }
        }
        .sheet(item: $shownPhoto) { PhotoView(photo: $0) }
        .confirmationDialog(
            "この出来事を消しますか？",
            isPresented: Binding { eventToDelete != nil } set: { if !$0 { eventToDelete = nil } },
            titleVisibility: .visible, presenting: eventToDelete
        ) { event in
            Button("消す", role: .destructive) { model.perform { try $0.deleteEvent(event.id) } }
        } message: { event in
            if event.plantCount > 1 { Text("一緒に記録したほかの\(event.plantCount - 1)株からも消えます。") }
        }
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            Task {
                let photos = await PhotoImport.load(items)
                if photos.count < items.count { model.errorMessage = "読めない写真がありました。" }
                model.perform { try $0.addPhotos(photos, plant: id) }
            }
        }
        .task {
            do {
                for try await detail in model.store.detailUpdates(id) {
                    guard let detail else { return dismiss() }
                    self.detail = detail
                }
            } catch {
                model.errorMessage = "株を読めませんでした。\(error.localizedDescription)"
            }
        }
    }

    private func photos(_ detail: PlantDetail) -> some View {
        Section {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    PhotosPicker(selection: $picked, matching: .images, photoLibrary: .shared()) {
                        Label("写真を追加", systemImage: "photo.badge.plus")
                            .labelStyle(.iconOnly)
                            .font(.title2)
                            .frame(width: 96, height: 96)
                            .background(.fill.tertiary, in: .rect(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
                    ForEach(detail.photos) { photo in
                        Button { shownPhoto = photo } label: {
                            Thumbnail(photoId: photo.id)
                                .frame(width: 96, height: 96)
                                .clipShape(.rect(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(photo.takenOn.map { "\($0.text)の写真" } ?? "写真")
                    }
                }
            }
            .scrollIndicators(.hidden)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
    }

    /// How far a seed lot has come, and the way to turn seeds into plants.
    private func seeds(_ detail: PlantDetail, seedCount: Int) -> some View {
        let sprouted = detail.sprouts.count
        let isWaiting = detail.plant.status == .alive
        return Section {
            LabeledContent("タネの数", value: "\(seedCount)粒")
            LabeledContent(
                "発芽", value: "\(sprouted)株（\((Double(sprouted) / Double(max(seedCount, 1))).formatted(.percent.precision(.fractionLength(0))))）"
            )
            if isWaiting {
                Button("発芽した分を株にする", systemImage: EventType.sprout.symbol) {
                    if let lot = model.plants([id]).first { sheet = .sprout(lot) }
                }
                Button("残りの発芽を待つのをやめる", systemImage: PlantStatus.finished.symbol) {
                    model.perform { try $0.setFinished(true, lot: id) }
                }
            } else if detail.plant.status == .finished {
                Button("発芽待ちに戻す", systemImage: "arrow.uturn.backward") {
                    model.perform { try $0.setFinished(false, lot: id) }
                }
            }
            ForEach(detail.sprouts) { sprout in
                NavigationLink(value: sprout.id) { LabeledContent("発芽した株", value: sprout.name) }
            }
        } header: {
            Text("タネ")
        } footer: {
            if detail.plant.status == .finished { Text("一覧では「終わったタネ」に絞り込むと出ます。") }
        }
    }

    /// The three things that change through the year, each recorded in one tap.
    private func now(_ plant: Plant) -> some View {
        Section {
            if !plant.isSeedLot {
                stateRow("葉", isOn: plant.hasLeaves, yes: "ある", no: "ない") { value in
                    model.perform { try $0.setHasLeaves(value, plant: id, today: .today) }
                }
                stateRow("花", isOn: plant.isBlooming, yes: "咲いている", no: "ない") { value in
                    model.perform { try $0.setBlooming(value, plant: id, today: .today) }
                }
            }
            Picker("置き場所", selection: Binding { plant.place } set: { place in
                model.perform { try $0.setPlace(place, plant: id) }
            }) {
                Text("未記録").tag(Place?.none)
                ForEach(Place.known) { Text($0.title).tag(Place?.some($0)) }
            }
        } header: {
            Text("いま")
        } footer: {
            if !plant.isSeedLot { Text("変わったときに押すと、今日の出来事として残ります。") }
        }
    }

    private func stateRow(
        _ title: String, isOn: Bool?, yes: String, no: String, set: @escaping (Bool) -> Void
    ) -> some View {
        LabeledContent(title) {
            Picker(title, selection: Binding { isOn } set: { if let value = $0 { set(value) } }) {
                Text(yes).tag(Bool?.some(true))
                Text(no).tag(Bool?.some(false))
            }
            .pickerStyle(.segmented)
            .fixedSize()
        }
    }

    private func basics(_ detail: PlantDetail) -> some View {
        let plant = detail.plant
        let acquisition = detail.acquisition
        return Section("基本") {
            LabeledContent("状態", value: plant.isSeedLot ? plant.status.titleForSeedLot : plant.status.title)
            row("品種", plant.cultivar)
            row("種類", plant.kind.map { genus in PlantKind.named(genus).map { "\($0.title)（\(genus)）" } ?? genus })
            row("最終植え替え", detail.lastRepottedOn?.text)
            row("入手日", acquisition?.date?.text)
            row("店", acquisition?.shop)
            row("イベント", acquisition?.fair)
            row("価格", plant.price?.yen)
            row("まとめて買った額", total(acquisition))
            row("入手時の形", plant.form?.title)
            row("播種日", plant.sowedOn?.text)
            if let lot = detail.lot {
                NavigationLink(value: lot.id) { LabeledContent("もとのタネ", value: lot.name) }
            }
            if let parent = detail.parent {
                NavigationLink(value: parent.id) { LabeledContent("親株", value: parent.name) }
            }
            ForEach(detail.children) { child in
                NavigationLink(value: child.id) { LabeledContent("子株", value: child.name) }
            }
            longText("メモ", plant.note)
            longText("管理メモ", plant.careNote)
        }
    }

    private func total(_ acquisition: Acquisition?) -> String? {
        guard let acquisition else { return nil }
        let parts = [
            acquisition.total?.yen, acquisition.quantity.map { "\($0)個" }, acquisition.bonus.map { "おまけ\($0)個" },
        ].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: "、")
    }

    @ViewBuilder
    private func row(_ title: String, _ value: String?) -> some View {
        if let value { LabeledContent(title, value: value) }
    }

    @ViewBuilder
    private func longText(_ title: String, _ text: String?) -> some View {
        if let text {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.footnote).foregroundStyle(.secondary)
                Text(text).textSelection(.enabled)
            }
        }
    }

    private func events(_ detail: PlantDetail) -> some View {
        Section("出来事") {
            if detail.events.isEmpty {
                Button("最初の出来事を記録", systemImage: "square.and.pencil") { sheet = .record }
            }
            ForEach(showsAllEvents ? detail.events : Array(detail.events.prefix(Self.recentEvents))) { event in
                Button { sheet = .event(event.id) } label: { EventRow(detail: event) }
                    .buttonStyle(.plain)
                    .swipeActions {
                        Button("消す", systemImage: "trash") { eventToDelete = event }
                            .tint(.red)
                    }
            }
            if !showsAllEvents, detail.events.count > Self.recentEvents {
                Button("すべて見る（\(detail.events.count)件）") { withAnimation { showsAllEvents = true } }
            }
        }
    }
}

struct EventRow: View {
    let detail: EventDetail

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: detail.event.type.symbol)
                .foregroundStyle(detail.event.type.color)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(detail.event.type.title)
                    Spacer()
                    Text(detail.event.date.text)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if !detail.materials.isEmpty {
                    Text(detail.materials.joined(separator: "、")).font(.footnote)
                }
                if let price = detail.event.price {
                    Text(detail.plantCount > 1 ? "\(detail.plantCount)株で\(price.yen)" : price.yen).font(.footnote)
                }
                if let note = detail.event.note {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                }
                if detail.plantCount > 1 {
                    Text("ほか\(detail.plantCount - 1)株も一緒に").font(.caption).foregroundStyle(.secondary)
                }
                if !detail.photoIds.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(detail.photoIds.prefix(4), id: \.self) { photo in
                            Thumbnail(photoId: photo)
                                .frame(width: 52, height: 52)
                                .clipShape(.rect(cornerRadius: 8))
                        }
                    }
                }
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}
