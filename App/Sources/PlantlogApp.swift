import Domain
import Store
import SwiftUI

// SwiftUI has a Material of its own
typealias PlantMaterial = Domain.Material

@main
struct PlantlogApp: App {
    @State private var model = AppModel.launch()

    var body: some Scene {
        WindowGroup {
            Group {
                if let model {
                    PlantListView()
                        .environment(model)
                } else {
                    ContentUnavailableView(
                        "記録を開けません", systemImage: "exclamationmark.triangle",
                        description: Text("空き容量を確かめてから、アプリを開き直してください。")
                    )
                }
            }
            .tint(.green)
            #if DEBUG
            .preferredColorScheme(ProcessInfo.processInfo.arguments.contains("-PlantlogDark") ? .dark : nil)
            #endif
        }
    }
}

/// The store and what every screen needs from it.
@MainActor
@Observable
final class AppModel {
    let store: Store
    /// Nil until the first read.
    private(set) var plants: [PlantSummary]?
    /// Shown in an alert by the root view.
    var errorMessage: String?
    @ObservationIgnored let thumbnails = ThumbnailCache()

    init(store: Store) {
        self.store = store
    }

    static func launch() -> AppModel? {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-PlantlogDemo") {
            return try? AppModel(store: DemoData.store())
        }
        #endif
        do {
            let folder = URL.applicationSupportDirectory
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return AppModel(store: try Store(path: folder.appending(path: "plantlog.sqlite").path(percentEncoded: false)))
        } catch {
            return nil
        }
    }

    func followPlants() async {
        do {
            for try await plants in store.summaryUpdates() { self.plants = plants }
        } catch {
            errorMessage = "株の一覧を読めませんでした。\(error.localizedDescription)"
        }
    }

    /// Runs a change. A failure is shown to the user and gives false.
    @discardableResult
    func perform(_ change: (Store) throws -> Void) -> Bool {
        do {
            try change(store)
            return true
        } catch {
            errorMessage = "保存できませんでした。\(error.localizedDescription)"
            return false
        }
    }

    func plants(_ ids: [ULID]) -> [PlantSummary] {
        let byId = Dictionary(uniqueKeysWithValues: (plants ?? []).map { ($0.id, $0) })
        return ids.compactMap { byId[$0] }
    }
}

extension LocalDate {
    static var today: LocalDate { LocalDate(Date(), in: .current) }

    /// For a DatePicker.
    var pickerDate: Date {
        get { date(in: .current) }
        set { self = LocalDate(newValue, in: .current) }
    }

    /// For example 2026/12/26.
    var text: String {
        pickerDate.formatted(Date.FormatStyle(locale: Locale(identifier: "ja_JP")).year().month(.twoDigits).day(.twoDigits))
    }
}

extension PlantSummary {
    /// The name with what tells it apart from others of the same name.
    var title: String { [name, number].compactMap(\.self).joined(separator: " ") }
}

extension Double {
    /// Yen, with decimals only when there are any.
    var yen: String { "\(formatted(.number.precision(.fractionLength(0 ... 2))))円" }
}

extension PlantStatus {
    var symbol: String {
        switch self {
        case .alive: "leaf.fill"
        case .dead: "xmark.circle"
        case .transferred: "gift"
        case .finished: "checkmark.circle"
        default: "questionmark.circle"
        }
    }
}

extension EventType {
    var icon: Image {
        switch self {
        // Drawn by tools/make-symbols.py: SF Symbols has neither a spray bottle nor a bag of fertilizer
        case .fertilize: Image("event.fertilize")
        case .pesticide: Image("event.pesticide")
        default: Image(systemName: systemSymbol)
        }
    }

    private var systemSymbol: String {
        switch self {
        case .repot: "arrow.up.bin"
        case .divide: "scissors"
        case .water: "drop"
        case .bloom: "camera.macro"
        case .bloomEnd: "circle.dotted"
        case .sprout: "leaf.fill"
        case .leafOut: "leaf"
        case .leafDrop: "wind"
        case .observe: "eye"
        case .died: "xmark.circle"
        case .transferred: "gift"
        default: "circle"
        }
    }

    var color: Color {
        switch self {
        case .repot, .divide: .brown
        case .fertilize: .orange
        case .pesticide: .purple
        case .water: .blue
        case .bloom, .bloomEnd: .pink
        case .sprout, .leafOut, .leafDrop: .green
        default: .gray
        }
    }
}
