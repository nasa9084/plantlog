import Domain
import PhotosUI
import Store
import SwiftUI

/// 出来事の記録: one kind of work on one or many plants. Also edits an event.
struct RecordView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("record.lastType") private var lastType = EventType.repot.rawValue

    @ScaledMetric(relativeTo: .caption) private var tileWidth = 76.0

    private let eventId: ULID?
    private let onSaved: () -> Void
    @State private var draft: EventDraft
    @State private var materials: [PlantMaterial] = []
    @State private var picked: [PhotosPickerItem] = []
    @State private var isLoadingPhotos = false
    @State private var confirmsDelete = false

    init(plantIds: [ULID], onSaved: @escaping () -> Void = {}) {
        eventId = nil
        self.onSaved = onSaved
        _draft = State(initialValue: EventDraft(event: Event(type: .repot, date: .today), plantIds: plantIds))
    }

    init(eventId: ULID) {
        self.eventId = eventId
        onSaved = {}
        _draft = State(initialValue: EventDraft(event: Event(type: .repot, date: .today), plantIds: []))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section { typeGrid }
                Section {
                    DatePicker(
                        "日付", selection: $draft.event.date.pickerDate, in: ...Date(), displayedComponents: .date
                    )
                    NavigationLink {
                        PlantPicker(selection: $draft.plantIds)
                    } label: {
                        LabeledContent("株", value: plantsText)
                    }
                }
                if draft.event.type.usesPrice {
                    Section {
                        YenRow(title: draft.plantIds.count > 1 ? "合計額" : "金額", value: $draft.event.price)
                            .accessibilityIdentifier("event-price")
                    } footer: {
                        if draft.plantIds.count > 1 { Text("\(draft.plantIds.count)株を合わせた額を入れます。") }
                    }
                }
                if draft.event.type.usesMaterials { materialSection }
                photoSection
                Section("メモ") {
                    TextField("メモ", text: $draft.event.note.orEmpty, axis: .vertical)
                        .lineLimit(2...)
                }
                if eventId != nil {
                    Section {
                        Button("この出来事を消す", role: .destructive) { confirmsDelete = true }
                            .confirmationDialog("この出来事を消しますか？", isPresented: $confirmsDelete, titleVisibility: .visible) {
                                Button("消す", role: .destructive) { delete() }
                            } message: {
                                if draft.plantIds.count > 1 { Text("\(draft.plantIds.count)株すべてから消えます。") }
                            }
                    }
                }
            }
            .navigationTitle(eventId == nil ? "出来事の記録" : "出来事")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("やめる", systemImage: "xmark", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", systemImage: "checkmark") { save() }
                        .disabled(draft.plantIds.isEmpty || isLoadingPhotos)
                        .accessibilityIdentifier("save-event")
                }
            }
            .task {
                do {
                    for try await materials in model.store.materialUpdates() { self.materials = materials }
                } catch {
                    model.errorMessage = "資材を読めませんでした。\(error.localizedDescription)"
                }
            }
            .onAppear(perform: prepare)
            .onChange(of: draft.plantIds) { leaveSproutForLots() }
        }
        .interactiveDismissDisabled(!draft.newPhotos.isEmpty || draft.event.note != nil || draft.event.price != nil)
    }

    @State private var isPrepared = false

    /// `onAppear` also runs when coming back from the plant picker.
    private func prepare() {
        guard !isPrepared else { return }
        isPrepared = true
        if let eventId {
            if let stored = try? model.store.eventDraft(eventId) { draft = stored } else { dismiss() }
        } else {
            let type = EventType(rawValue: lastType)
            if EventType.known.contains(type) { draft.event.type = type }
            leaveSproutForLots()
        }
    }

    /// Sprouting of a seed lot makes new plants, so it is recorded with `SproutView`.
    private var canChooseSprout: Bool {
        eventId != nil || !model.plants(draft.plantIds).contains(where: \.isSeedLot)
    }

    private func leaveSproutForLots() {
        if draft.event.type == .sprout, !canChooseSprout { draft.event.type = .observe }
    }

    private var plantsText: String {
        let names = model.plants(draft.plantIds).map(\.title)
        return names.count > 1 ? "\(names[0]) ほか\(names.count - 1)株" : names.first ?? "選ぶ"
    }

    private var typeGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth), spacing: 8)], spacing: 8) {
            ForEach(EventType.known.filter { $0 != .sprout || canChooseSprout }) { type in
                let isSelected = draft.event.type == type
                Button { draft.event.type = type } label: {
                    VStack(spacing: 4) {
                        type.icon
                            .font(.title3)
                            .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(type.color))
                        Text(type.title)
                            .font(.caption)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .foregroundStyle(isSelected ? .white : .primary)
                    }
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: 60)
                    .background(
                        isSelected ? AnyShapeStyle(type.color) : AnyShapeStyle(.fill.tertiary), in: .rect(cornerRadius: 12)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
        .sensoryFeedback(.selection, trigger: draft.event.type)
    }

    private var materialSection: some View {
        Section("使ったもの") {
            ForEach(shownMaterials) { material in
                let index = draft.materials.firstIndex { $0.materialId == material.id }
                HStack {
                    Button {
                        if let index {
                            draft.materials.remove(at: index)
                        } else {
                            draft.materials.append(.init(material))
                        }
                    } label: {
                        Label {
                            Text(material.name).foregroundStyle(Color.primary)
                        } icon: {
                            Image(systemName: index == nil ? "circle" : "checkmark.circle.fill")
                        }
                    }
                    .buttonStyle(.borderless)
                    .accessibilityAddTraits(index == nil ? [] : .isSelected)
                    Spacer()
                    if let index, material.kind.isDiluted || draft.materials[index].dilution != nil {
                        DilutionField(dilution: $draft.materials[index].dilution)
                            .frame(maxWidth: 100)
                    }
                }
            }
            NavigationLink("肥料・薬剤を追加") {
                // What is added here was used here
                MaterialEditView(newKind: draft.event.type.usualMaterialKind) { draft.materials.append(.init($0)) }
            }
        }
    }

    /// Those that fit the kind of event, and any already chosen.
    private var shownMaterials: [PlantMaterial] {
        materials.filter { material in
            draft.materials.contains { $0.materialId == material.id }
                || (draft.event.type == .pesticide) == (material.kind == .pesticide)
        }
    }

    private var photoSection: some View {
        Section("写真") {
            if !draft.photoIds.isEmpty || !draft.newPhotos.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(draft.photoIds, id: \.self) { id in
                            removable { draft.photoIds.removeAll { $0 == id } } content: { Thumbnail(photoId: id) }
                        }
                        ForEach(draft.newPhotos) { photo in
                            removable { draft.newPhotos.removeAll { $0.id == photo.id } } content: {
                                Image(uiImage: UIImage(data: photo.jpeg) ?? UIImage()).resizable().scaledToFill()
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            PhotosPicker(selection: $picked, matching: .images, photoLibrary: .shared()) {
                HStack {
                    Label("写真を選ぶ", systemImage: "photo.on.rectangle")
                    if isLoadingPhotos {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(isLoadingPhotos)
            .onChange(of: picked) { _, items in
                guard !items.isEmpty else { return }
                picked = []
                isLoadingPhotos = true
                Task {
                    let photos = await PhotoImport.load(items)
                    draft.newPhotos += photos
                    isLoadingPhotos = false
                    if photos.count < items.count { model.errorMessage = "読めない写真がありました。" }
                }
            }
        }
    }

    private func removable(remove: @escaping () -> Void, @ViewBuilder content: () -> some View) -> some View {
        content()
            .frame(width: 84, height: 84)
            .clipShape(.rect(cornerRadius: 10))
            .overlay(alignment: .topTrailing) {
                Button("外す", systemImage: "xmark.circle.fill", action: remove)
                    .labelStyle(.iconOnly)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.6))
                    .frame(width: 44, height: 44, alignment: .topTrailing)
                    .padding(4)
                    .buttonStyle(.borderless)
            }
    }

    private func save() {
        guard model.perform({ try $0.save(draft) }) else { return }
        if eventId == nil { lastType = draft.event.type.rawValue }
        onSaved()
        dismiss()
    }

    private func delete() {
        guard let eventId, model.perform({ try $0.deleteEvent(eventId) }) else { return }
        dismiss()
    }
}

extension Optional where Wrapped == String {
    /// For text fields: empty text is no value.
    var orEmpty: String {
        get { self ?? "" }
        set { self = newValue.isEmpty ? nil : newValue }
    }
}

extension Optional where Wrapped == Int {
    /// For number fields that must not wait for the end of editing. Anything but digits is dropped, and 0 is no value.
    var digits: String {
        get { map(String.init) ?? "" }
        set { self = Int(newValue.filter { $0.isASCII && $0.isNumber }).flatMap { $0 > 0 ? $0 : nil } }
    }
}

/// A number followed by 倍.
struct DilutionField: View {
    @Binding var dilution: Int?
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 4) {
            TextField("倍率", text: $dilution.digits)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .focused($isFocused)
                .accessibilityLabel("倍率")
                // Typing replaces the usual dilution instead of adding digits to it
                .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
                    guard let field = note.object as? UITextField else { return }
                    // After the tap has placed the cursor, and the focus is known
                    Task {
                        guard isFocused, field.isFirstResponder else { return }
                        field.selectedTextRange = field.textRange(from: field.beginningOfDocument, to: field.endOfDocument)
                    }
                }
            Text("倍").foregroundStyle(.secondary)
        }
    }
}

/// Adds or edits a fertilizer, tonic or pesticide. Pushed onto a navigation stack.
struct MaterialEditView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    private let isNew: Bool
    private let onSaved: (PlantMaterial) -> Void
    @State private var material: PlantMaterial
    @State private var confirmsDelete = false

    init(material: PlantMaterial) {
        isNew = false
        onSaved = { _ in }
        _material = State(initialValue: material)
    }

    init(newKind: MaterialKind, onSaved: @escaping (PlantMaterial) -> Void = { _ in }) {
        isNew = true
        self.onSaved = onSaved
        _material = State(initialValue: PlantMaterial(kind: newKind, name: ""))
    }

    var body: some View {
        Form {
            Section {
                TextField("名前", text: $material.name)
                    .accessibilityIdentifier("material-name")
                Picker("種別", selection: $material.kind) {
                    ForEach(MaterialKind.known) { Text($0.title).tag($0) }
                }
                TextField("メモ", text: $material.note.orEmpty, axis: .vertical)
            }
            if material.kind.isDiluted {
                Section {
                    LabeledContent("普段の倍率") { DilutionField(dilution: $material.dilution) }
                } footer: {
                    Text("記録で選ぶと、この倍率が入ります。その回だけ変えることもできます。")
                }
            }
            if !isNew {
                Section {
                    Button("消す", role: .destructive) { confirmsDelete = true }
                        .confirmationDialog("「\(material.name)」を消しますか？", isPresented: $confirmsDelete, titleVisibility: .visible) {
                            Button("消す", role: .destructive) {
                                if model.perform({ try $0.deleteMaterial(material.id) }) { dismiss() }
                            }
                        } message: {
                            Text("使った記録からも消えます。出来事は残ります。")
                        }
                }
            }
        }
        .navigationTitle(isNew ? "肥料・薬剤の追加" : material.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存", systemImage: "checkmark") {
                    if !material.kind.isDiluted { material.dilution = nil }
                    if model.perform({ try $0.save(material) }) {
                        onSaved(material)
                        dismiss()
                    }
                }
                .accessibilityIdentifier("save-material")
                .disabled(material.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}
