import Domain
import Store
import SwiftUI

/// 発芽: turns some seeds of a lot into plants of their own.
struct SproutView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let lot: PlantSummary

    @State private var count = 1
    @State private var date = LocalDate.today

    private var left: Int { (lot.seedCount ?? 0) - lot.sproutCount - count }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Stepper("発芽した数 \(count)", value: $count, in: 1 ... 100)
                        .accessibilityIdentifier("sprout-count")
                    DatePicker("発芽した日", selection: $date.pickerDate, in: ...Date(), displayedComponents: .date)
                } footer: {
                    Text(explanation)
                }
            }
            .navigationTitle(lot.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("やめる", systemImage: "xmark", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("株にする", systemImage: "checkmark") {
                        if model.perform({ try $0.sprout(count, from: lot.id, on: date) }) { dismiss() }
                    }
                    .accessibilityIdentifier("save-sprouts")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var explanation: String {
        let plants = "\(count)株を登録し、個体番号を続けて付けます。店や播種日などはタネから引き継ぎます。"
        if left > 0 { return plants + "\n残りは\(left)粒です。" }
        let end = "\nこれで全部なので、このタネは「終わったタネ」に移ります。"
        return plants + end + (left < 0 ? "登録した数より多いので、タネの数も直します。" : "")
    }
}
