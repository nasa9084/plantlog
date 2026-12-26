import Domain
import Store
import SwiftUI
import UniformTypeIdentifiers

/// Import, export, and the fertilizers and pesticides.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private enum FileKind {
        case notion
        case backup
    }

    @State private var fileKind = FileKind.notion
    @State private var picksFile = false
    @State private var preview: ImportPreview?
    @State private var backupToRestore: Backup?
    @State private var export: BackupFile?
    @State private var message: String?

    struct ImportPreview: Identifiable {
        let id = UUID()
        let csv: Data
        let report: ImportReport
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink("肥料・薬剤") { MaterialListView() }
                }
                Section {
                    Button("NotionのCSVを取り込む", systemImage: "square.and.arrow.down") {
                        fileKind = .notion
                        picksFile = true
                    }
                } header: {
                    Text("Notionから取り込む")
                } footer: {
                    Text(
                        "Notionの植物の表で、右上の「…」から「エクスポート」を選び、形式を「マークダウンとCSV」にします。届いたzipをファイルアプリで開くと、中にCSVがあります。\n何度でも取り込めます。前に取り込んだ株は、Notionで変わったところだけを直します。"
                    )
                }
                Section {
                    Button("すべてを書き出す", systemImage: "square.and.arrow.up") {
                        do {
                            export = BackupFile(data: try model.store.backup().json())
                        } catch {
                            message = "書き出せませんでした。\(error.localizedDescription)"
                        }
                    }
                    Button("書き出したファイルから戻す", systemImage: "arrow.counterclockwise") {
                        fileKind = .backup
                        picksFile = true
                    }
                } header: {
                    Text("書き出し")
                } footer: {
                    Text("株、出来事、写真の縮小版を1つのファイルにまとめます。元の写真は入りません。")
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる", systemImage: "xmark") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $picksFile, allowedContentTypes: fileKind == .notion ? [.commaSeparatedText] : [.json]
            ) { result in
                switch result {
                case .success(let url): open(url)
                case .failure(let error): message = error.localizedDescription
                }
            }
            .fileExporter(
                isPresented: Binding { export != nil } set: { if !$0 { export = nil } }, document: export,
                contentType: .json, defaultFilename: "botaniclip-\(LocalDate.today)"
            ) { result in
                if case .failure(let error) = result { message = error.localizedDescription }
            }
            .sheet(item: $preview) { preview in
                ImportPreviewView(preview: preview) { report in
                    message = "\(report.added.count)株を追加し、\(report.updated.count)株を直しました。"
                }
            }
            .confirmationDialog(
                "いまの記録をすべて置き換えますか？",
                isPresented: Binding { backupToRestore != nil } set: { if !$0 { backupToRestore = nil } },
                titleVisibility: .visible, presenting: backupToRestore
            ) { backup in
                Button("置き換える", role: .destructive) {
                    if model.perform({ try $0.restore(backup) }) { message = "\(backup.plantCount)株を戻しました。" }
                }
            } message: { backup in
                Text("ファイルには\(backup.plantCount)株、\(backup.eventCount)件の出来事があります。いまの記録は消えます。")
            }
            .alert(message ?? "", isPresented: Binding { message != nil } set: { if !$0 { message = nil } }) {}
        }
    }

    private func open(_ url: URL) {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            switch fileKind {
            case .notion:
                preview = ImportPreview(csv: data, report: try model.store.importNotion(csv: data, dryRun: true))
            case .backup:
                backupToRestore = try Backup(json: data)
            }
        } catch NotionTable.ReadError.noNameColumn {
            message = "「名前」の列がありません。Notionの植物の表から書き出したCSVを選んでください。"
        } catch NotionTable.ReadError.notUTF8 {
            message = "文字を読めないファイルです。Notionから書き出したCSVを、そのまま選んでください。"
        } catch Backup.ReadError.notABackup {
            message = "このアプリから書き出したファイルではありません。"
        } catch Backup.ReadError.newer {
            message = "新しい版のアプリで書き出したファイルです。アプリを更新してください。"
        } catch {
            message = "ファイルを読めませんでした。\(error.localizedDescription)"
        }
    }
}

struct BackupFile: FileDocument {
    static let readableContentTypes = [UTType.json]
    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// What the import would do, before doing it.
struct ImportPreviewView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let preview: SettingsView.ImportPreview
    let onImported: (ImportReport) -> Void

    var body: some View {
        let report = preview.report
        NavigationStack {
            List {
                Section {
                    LabeledContent("追加する株", value: "\(report.added.count)")
                    LabeledContent("直す株", value: "\(report.updated.count)")
                    LabeledContent("変わらない株", value: "\(report.unchanged)")
                }
                section("読めなかったところ", report.problems, footer: "その項目だけを空にして取り込みます。")
                section(
                    "直す株", report.updated.map { "\($0.name): \($0.columns.joined(separator: "、"))" }
                )
                section("Notionの表にない株", report.missing, footer: "アプリには残します。要らなければ、株のページから消してください。")
                section("追加する株", report.added)
            }
            .navigationTitle("取り込みの確認")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("やめる", systemImage: "xmark", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("取り込む", systemImage: "checkmark") {
                        var done: ImportReport?
                        if model.perform({ done = try $0.importNotion(csv: preview.csv) }), let done { onImported(done) }
                        dismiss()
                    }
                    .disabled(report.added.isEmpty && report.updated.isEmpty)
                }
            }
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ lines: [String], footer: String = "") -> some View {
        if !lines.isEmpty {
            Section {
                ForEach(Array(lines.enumerated()), id: \.offset) { Text($0.element) }
            } header: {
                Text("\(title)（\(lines.count)）")
            } footer: {
                Text(footer)
            }
        }
    }
}

struct MaterialListView: View {
    @Environment(AppModel.self) private var model
    @State private var materials: [PlantMaterial]?

    var body: some View {
        List {
            ForEach(MaterialKind.known) { kind in
                let shown = (materials ?? []).filter { $0.kind == kind }
                if !shown.isEmpty {
                    Section(kind.title) {
                        ForEach(shown) { material in
                            NavigationLink { MaterialEditView(material: material) } label: {
                                LabeledContent(material.name, value: material.dilution.map { "\($0)倍" } ?? "")
                            }
                        }
                    }
                }
            }
        }
        .overlay {
            if materials?.isEmpty == true {
                ContentUnavailableView(
                    "まだありません", image: "event.fertilize", description: Text("持っている肥料や薬剤を足すと、記録のときに選べます。")
                )
            }
        }
        .navigationTitle("肥料・薬剤")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            NavigationLink { MaterialEditView(newKind: .liquid) } label: { Label("追加", systemImage: "plus") }
        }
        .task {
            do {
                for try await materials in model.store.materialUpdates() { self.materials = materials }
            } catch {
                model.errorMessage = "資材を読めませんでした。\(error.localizedDescription)"
            }
        }
    }
}
