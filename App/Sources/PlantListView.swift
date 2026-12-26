import Domain
import Store
import SwiftUI

/// 一覧: search, filter and choose plants to record something for.
struct PlantListView: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @SceneStorage("list.status") private var status = PlantStatus.alive.rawValue
    @SceneStorage("list.sort") private var sort = PlantSort.name
    @State private var selection: Set<ULID> = []
    @State private var editMode = EditMode.inactive
    @State private var sheet: Sheet?

    private enum Sheet: Identifiable {
        case add
        case record([ULID])
        case sprout(PlantSummary)
        case settings

        var id: String {
            switch self {
            case .add: "add"
            case .record: "record"
            case .sprout: "sprout"
            case .settings: "settings"
            }
        }
    }

    /// The status filter's value for all plants.
    private static let everyStatus = ""

    private var shown: [PlantSummary] {
        sort.sorted((model.plants ?? []).filter { plant in
            (status == Self.everyStatus || plant.status.rawValue == status) && plant.matches(search)
        })
    }

    var body: some View {
        @Bindable var model = model
        let shown = shown
        let lots = shown.filter(\.isSeedLot)
        let plants = shown.filter { !$0.isSeedLot }
        NavigationStack {
            // With a selection, a tap on a row would select it instead of opening the plant
            List(selection: editMode.isEditing ? $selection : nil) {
                if lots.isEmpty {
                    rows(plants)
                } else {
                    Section("タネ") { rows(lots) }
                    if !plants.isEmpty { Section("株") { rows(plants) } }
                }
            }
            .listStyle(.plain)
            .overlay { emptyState(isEmpty: shown.isEmpty) }
            .environment(\.editMode, $editMode)
            .navigationTitle("植物")
            .navigationSubtitle(subtitle(plants: plants.count, lots: lots.count))
            .searchable(text: $search, prompt: "名前、店、メモ")
            .toolbar { toolbar(shown) }
            .navigationDestination(for: ULID.self) { PlantView(id: $0) }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .add: PlantEditView(plant: nil)
            case .record(let ids): RecordView(plantIds: ids) { endSelecting() }
            case .sprout(let lot): SproutView(lot: lot)
            case .settings: SettingsView()
            }
        }
        .alert(
            "エラー", isPresented: Binding { model.errorMessage != nil } set: { if !$0 { model.errorMessage = nil } },
            presenting: model.errorMessage
        ) { _ in
        } message: { Text($0) }
        .task { await model.followPlants() }
    }

    private func rows(_ plants: [PlantSummary]) -> some View {
        ForEach(plants) { plant in
            NavigationLink(value: plant.id) { PlantRow(plant: plant, sort: sort) }
                .swipeActions(edge: .leading) {
                    if plant.isSeedLot, plant.status == .alive {
                        Button("発芽", systemImage: "leaf.fill") { sheet = .sprout(plant) }
                            .tint(.green)
                    }
                    Button("記録", systemImage: "square.and.pencil") { sheet = .record([plant.id]) }
                        .tint(plant.isSeedLot ? .blue : .green)
                }
        }
    }

    private func subtitle(plants: Int, lots: Int) -> String {
        guard model.plants != nil else { return "" }
        if status == PlantStatus.finished.rawValue { return "\(PlantStatus.finished.title) \(lots)件" }
        let title = status == Self.everyStatus ? "すべて" : PlantStatus(rawValue: status).title
        return "\(title) \(plants)株" + (lots > 0 ? "、タネ\(lots)件" : "")
    }

    @ViewBuilder
    private func emptyState(isEmpty: Bool) -> some View {
        if model.plants == nil {
            ProgressView()
        } else if model.plants?.isEmpty == true {
            ContentUnavailableView {
                Label("まだ株がありません", systemImage: "leaf")
            } description: {
                Text("1株ずつ追加するか、Notionの表を取り込みます。")
            } actions: {
                Button("株を追加") { sheet = .add }
                    .buttonStyle(.borderedProminent)
                Button("Notionから取り込む") { sheet = .settings }
            }
        } else if isEmpty, !search.isEmpty {
            ContentUnavailableView.search(text: search)
        } else if isEmpty {
            ContentUnavailableView("この状態のものはありません", systemImage: "line.3.horizontal.decrease")
        }
    }

    @ToolbarContentBuilder
    private func toolbar(_ shown: [PlantSummary]) -> some ToolbarContent {
        if editMode.isEditing {
            ToolbarItem(placement: .topBarLeading) {
                Button(selection.count == shown.count ? "選択を解除" : "すべて選択") {
                    selection = selection.count == shown.count ? [] : Set(shown.map(\.id))
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("終わる", systemImage: "checkmark", role: .close) { endSelecting() }
            }
            ToolbarItem(placement: .bottomBar) {
                Button(selection.isEmpty ? "株を選んでください" : "\(selection.count)株に記録") {
                    // In the order of the list, also those a new search has hidden
                    let visible = shown.map(\.id).filter(selection.contains)
                    sheet = .record(visible + selection.subtracting(visible).sorted())
                }
                .buttonStyle(.borderedProminent)
                .disabled(selection.isEmpty)
                .accessibilityIdentifier("record-selected")
            }
        } else {
            ToolbarItem(placement: .topBarLeading) {
                Button("設定", systemImage: "gearshape") { sheet = .settings }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu("絞り込みと並び順", systemImage: "line.3.horizontal.decrease") {
                    Picker("状態", selection: $status) {
                        ForEach(PlantStatus.known) { Label($0.title, systemImage: $0.symbol).tag($0.rawValue) }
                        Text("すべて").tag(Self.everyStatus)
                    }
                    Picker("並び順", selection: $sort) {
                        ForEach(PlantSort.allCases) { Text($0.title).tag($0) }
                    }
                }
                Button("選択", systemImage: "checklist") {
                    withAnimation { editMode = .active }
                }
                .disabled(shown.isEmpty)
                Button("株を追加", systemImage: "plus") { sheet = .add }
            }
        }
    }

    private func endSelecting() {
        selection = []
        withAnimation { editMode = .inactive }
    }
}

struct PlantRow: View {
    let plant: PlantSummary
    var sort = PlantSort.name

    var body: some View {
        HStack(spacing: 12) {
            Thumbnail(photoId: plant.photoId)
                .frame(width: 48, height: 48)
                .clipShape(.rect(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(plant.title.keepingKatakanaWords)
                        .accessibilityLabel(plant.title)
                    if plant.isBlooming {
                        Image(systemName: "camera.macro")
                            .font(.caption)
                            .foregroundStyle(.pink)
                            .accessibilityLabel("開花中")
                    }
                }
                Text(caption)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .opacity(plant.status == .alive ? 1 : 0.6)
        }
        .accessibilityElement(children: .combine)
    }

    private var caption: String {
        var parts: [String] = []
        if plant.status != .alive { parts.append(plant.status.title) }
        if let cultivar = plant.cultivar { parts.append(cultivar) }
        if let seedCount = plant.seedCount {
            parts.append("\(seedCount)粒のうち\(plant.sproutCount)株が発芽")
            parts.append(plant.sowedOn.map { "播種 \($0.text)" } ?? "まだまいていない")
            return parts.joined(separator: "・")
        }
        if sort.isByAcquisition {
            parts.append(plant.acquiredOn.map { "入手 \($0.text)" } ?? "入手日なし")
        } else {
            parts.append(plant.lastRepottedOn.map { "植え替え \($0.text)" } ?? "植え替えの記録なし")
            // The date the order goes by instead
            if sort == .oldestRepot, plant.lastRepottedOn == nil, let date = plant.acquiredOn {
                parts.append("入手 \(date.text)")
            }
        }
        return parts.joined(separator: "・")
    }
}

/// Chooses one or several plants, for an event or as a parent.
struct PlantPicker: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @Binding var selection: [ULID]
    var allowsMany = true
    var excluded: ULID?

    private var shown: [PlantSummary] {
        PlantSort.name.sorted((model.plants ?? []).filter { plant in
            plant.id != excluded && (allowsMany || !plant.isSeedLot) && (plant.status == .alive || selection.contains(plant.id) || !search.isEmpty)
                && plant.matches(search)
        })
    }

    var body: some View {
        List(shown) { plant in
            let isSelected = selection.contains(plant.id)
            Button {
                if isSelected {
                    selection.removeAll { $0 == plant.id }
                } else if allowsMany {
                    selection.append(plant.id)
                } else {
                    selection = [plant.id]
                }
            } label: {
                HStack {
                    PlantRow(plant: plant)
                    Spacer()
                    if isSelected {
                        Image(systemName: "checkmark")
                            .foregroundStyle(.tint)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
        .listStyle(.plain)
        .overlay { if shown.isEmpty { ContentUnavailableView.search(text: search) } }
        .searchable(text: $search, prompt: "枯れた株も検索で出ます")
        .navigationTitle(allowsMany ? "\(selection.count)株" : "親株")
        .navigationBarTitleDisplayMode(.inline)
    }
}
