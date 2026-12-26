import Domain
import Store
import SwiftUI

/// Adds one or more plants or a lot of seeds, or edits one.
struct PlantEditView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private let isNew: Bool
    @State private var plant: Plant
    @State private var acquisition: Acquisition
    @State private var count = 1
    /// Apart from `plant.seedCount`, which is nil while its field is empty.
    @State private var isSeedLot: Bool
    @State private var suggestions: Suggestions?
    /// The kind follows the name until the user chooses one.
    @State private var guessesKind: Bool
    @State private var confirmsDelete = false

    init(plant: Plant?, acquisition: Acquisition? = nil) {
        isNew = plant == nil
        _plant = State(initialValue: plant ?? Plant(name: ""))
        _isSeedLot = State(initialValue: plant?.isSeedLot ?? false)
        _acquisition = State(initialValue: acquisition ?? Acquisition(date: plant == nil ? .today : nil))
        _guessesKind = State(initialValue: plant == nil)
    }

    var body: some View {
        NavigationStack {
            Form {
                if isNew {
                    Picker("登録するもの", selection: $isSeedLot) {
                        Text("株").tag(false)
                        Text("タネをまとめて").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                Section {
                    SuggestingField(title: "名前", text: $plant.name, suggestions: isNew ? suggestions?.names ?? [] : [])
                        .accessibilityIdentifier("plant-name")
                    TextField("品種", text: $plant.cultivar.orEmpty)
                    if isSeedLot {
                        countRow("タネの数", $plant.seedCount, prompt: "およその数でよい")
                        OptionalDateRow(title: "播種日", date: $plant.sowedOn)
                    } else if isNew {
                        Stepper("株数 \(count)", value: $count, in: 1 ... 100)
                    } else {
                        TextField("個体番号", text: $plant.number.orEmpty)
                    }
                    if !isNew {
                        Picker("状態", selection: $plant.status) {
                            ForEach(isSeedLot ? PlantStatus.known : PlantStatus.knownForPlants) {
                                Text(isSeedLot ? $0.titleForSeedLot : $0.title).tag($0)
                            }
                        }
                    }
                    NavigationLink {
                        KindPicker(selection: Binding { plant.kind } set: { kind in
                            plant.kind = kind
                            guessesKind = false
                        })
                    } label: {
                        LabeledContent("種類", value: plant.kind.map { PlantKind.named($0)?.title ?? $0 } ?? "未設定")
                    }
                    NavigationLink {
                        PlantPicker(
                            selection: Binding { plant.parentId.map { [$0] } ?? [] } set: { plant.parentId = $0.last },
                            allowsMany: false, excluded: plant.id
                        )
                    } label: {
                        LabeledContent("親株", value: plant.parentId.flatMap { model.plants([$0]).first?.title } ?? "なし")
                    }
                } footer: {
                    if isNew, isSeedLot {
                        Text("1件として登録します。発芽したら、その数だけ株に分けられます。")
                    } else if isNew, count > 1 {
                        Text("\(count)株を登録し、個体番号を続けて付けます。")
                    }
                }

                Section("入手") {
                    OptionalDateRow(title: "入手日", date: $acquisition.date)
                    SuggestingField(title: "店", text: $acquisition.shop.orEmpty, suggestions: suggestions?.shops ?? [])
                    SuggestingField(title: "イベント", text: $acquisition.fair.orEmpty, suggestions: suggestions?.fairs ?? [])
                    YenRow(title: isSeedLot ? "1粒の価格" : "1株の価格", value: $plant.price)
                    if !isSeedLot {
                        Picker("入手時の形", selection: $plant.form) {
                            Text("未記録").tag(StartForm?.none)
                            ForEach(StartForm.known) { Text($0.title).tag(StartForm?.some($0)) }
                        }
                        if plant.form == .seed || plant.sowedOn != nil {
                            OptionalDateRow(title: "播種日", date: $plant.sowedOn)
                        }
                    }
                    DisclosureGroup("まとめて買ったとき") {
                        YenRow(title: "合計額", value: $acquisition.total)
                        countRow("個数", $acquisition.quantity)
                        countRow("おまけの数", $acquisition.bonus)
                    }
                }

                Section("メモ") {
                    TextField("メモ", text: $plant.note.orEmpty, axis: .vertical)
                    TextField("管理メモ（いまの様子、気をつけること）", text: $plant.careNote.orEmpty, axis: .vertical)
                }

                if !isNew {
                    Section {
                        Button(isSeedLot ? "このタネを消す" : "この株を消す", role: .destructive) { confirmsDelete = true }
                            .confirmationDialog("「\(plant.name)」を消しますか？", isPresented: $confirmsDelete, titleVisibility: .visible) {
                                Button("消す", role: .destructive) {
                                    if model.perform({ try $0.deletePlant(plant.id) }) { dismiss() }
                                }
                            } message: {
                                Text(
                                    isSeedLot
                                        ? "このタネだけの出来事と写真の記録も消えます。発芽した株は残ります。"
                                        : "この株だけの出来事と写真の記録も消えます。枯れた株は、消さずに「枯れた」と記録すると残せます。"
                                )
                            }
                    }
                }
            }
            .navigationTitle(isNew ? "追加" : isSeedLot ? "タネの編集" : "株の編集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("やめる", systemImage: "xmark", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", systemImage: "checkmark") { save() }
                        .disabled(!canSave)
                }
            }
            .onAppear {
                if suggestions == nil { suggestions = try? model.store.suggestions() }
            }
            .onChange(of: plant.name) { _, name in
                if guessesKind { plant.kind = PlantKind.guess(from: name)?.genus }
            }
        }
    }

    private var canSave: Bool {
        !plant.name.trimmingCharacters(in: .whitespaces).isEmpty && (!isSeedLot || (plant.seedCount ?? 0) > 0)
    }

    private func countRow(_ title: String, _ value: Binding<Int?>, prompt: String = "なし") -> some View {
        LabeledContent(title) {
            TextField(title, value: value, format: .number, prompt: Text(prompt))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
        }
    }

    private func save() {
        plant.name = plant.name.trimmingCharacters(in: .whitespaces)
        if isSeedLot { plant.form = .seed } else { plant.seedCount = nil }
        let saved = model.perform { store in
            if isNew {
                try store.addPlants(plant, acquisition: acquisition, count: isSeedLot ? 1 : count)
            } else {
                try store.updatePlant(plant, acquisition: acquisition)
            }
        }
        if saved { dismiss() }
    }
}

/// A text field that offers values used before, so they are always spelled the same.
struct SuggestingField: View {
    let title: String
    @Binding var text: String
    let suggestions: [String]
    @FocusState private var isFocused: Bool

    private var shown: [String] {
        guard isFocused else { return [] }
        return Array(suggestions.filter { $0 != text && SearchText.matches(SearchText.normalize($0), query: text) }.prefix(4))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(title, text: $text)
                .focused($isFocused)
            if !shown.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(shown, id: \.self) { value in
                            Button(value) {
                                text = value
                                isFocused = false
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .font(.footnote)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }
}

struct YenRow: View {
    let title: String
    @Binding var value: Double?

    var body: some View {
        LabeledContent(title) {
            HStack {
                TextField(title, value: $value, format: .number, prompt: Text("なし"))
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                Text("円")
            }
        }
    }
}

struct OptionalDateRow: View {
    let title: String
    @Binding var date: LocalDate?

    var body: some View {
        HStack {
            if date != nil {
                DatePicker(
                    title, selection: Binding { date?.pickerDate ?? Date() } set: { date = LocalDate($0, in: .current) },
                    displayedComponents: .date
                )
                Button("\(title)を消す", systemImage: "xmark.circle.fill") { date = nil }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.borderless)
            } else {
                Text(title)
                Spacer()
                Button("日付を入れる") { date = .today }
                    .buttonStyle(.borderless)
            }
        }
    }
}

struct KindPicker: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var selection: String?
    @State private var search = ""

    var body: some View {
        List {
            if search.isEmpty { row("未設定", genus: nil) }
            ForEach(PlantKind.all.filter { SearchText.matches(SearchText.normalize("\($0.title) \($0.genus)"), query: search) }) {
                row($0.title, genus: $0.genus)
            }
        }
        .searchable(text: $search, prompt: "和名か学名")
        .navigationTitle("種類")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ title: String, genus: String?) -> some View {
        Button {
            selection = genus
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(title)
                    if let genus { Text(genus).font(.footnote).italic().foregroundStyle(.secondary) }
                }
                Spacer()
                if selection == genus { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selection == genus ? .isSelected : [])
    }
}
