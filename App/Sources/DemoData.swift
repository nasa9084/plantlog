#if DEBUG
import Domain
import Store
import UIKit

/// Made-up plants for screenshots, kept in memory (launch argument `-PlantlogDemo`).
enum DemoData {
    static func store() throws -> Store {
        let store = try Store.inMemory()
        let csv = """
            名前,状態,購入日,購入場所,購入イベント,価格,最終植替日,開始時状態,親株,memo,Claudeメモ
            モンステラ デリシオーサ,☆,2024/05/12,みどり園芸,,1980,2026/05/02,苗,,,支柱を足すとよい
            アガベ チタノタ,☆,2026/03/20,サボテンの店,春の多肉市,3300,2026/04/11,抜き苗,,,
            ハオルチア オブツーサ,☆,2025/10/04,サボテンの店,,800,,苗,,,
            コチョウラン,☆,2025/12/20,みどり園芸,,2500,2026/05/30,苗,,贈り物,花が終わったら植え替える
            パキラ,☆,2023/04/01,みどり園芸,,980,2025/06/14,苗,,,
            ビカクシダ,☆,2025/06/21,シダの森,,4400,2026/06/20,苗,,,
            ビカクシダ 子株,☆,2026/06/20,,,,2026/06/20,子株,ビカクシダ,,
            アデニウム,☆,2026/07/04,たねや,,120,2026/09/17,タネ,,1200円/10個,
            アデニウム,★,2026/07/04,たねや,,120,,タネ,,1200円/10個,
            シクラメン,☆,2026/11/15,みどり園芸,,680,,苗,,,
            ペペロミア,★,2024/09/01,みどり園芸,,550,,苗,,,
            """
        _ = try store.importNotion(csv: Data(csv.utf8))
        let plants = try store.summaries()
        func ids(_ names: String...) -> [ULID] { plants.filter { names.contains($0.name) }.map(\.id) }
        func day(_ text: String) -> LocalDate { LocalDate(rawValue: text)! }

        let liquid = PlantMaterial(kind: .liquid, name: "液肥（観葉用）")
        let slow = PlantMaterial(kind: .slowRelease, name: "置き肥（粒）")
        let tonic = PlantMaterial(kind: .tonic, name: "活力剤")
        for material in [liquid, slow, tonic, PlantMaterial(kind: .pesticide, name: "殺虫剤（粒）")] {
            try store.save(material)
        }
        let monstera = ids("モンステラ デリシオーサ")
        try store.save(EventDraft(
            event: Event(type: .fertilize, date: day("2026-09-12")), plantIds: ids("モンステラ デリシオーサ", "パキラ", "ビカクシダ"),
            materials: [.init(materialId: liquid.id, dilution: 1000)]
        ))
        try store.save(EventDraft(
            event: Event(type: .observe, date: day("2026-10-03"), note: "新しい葉が開いた。穴が前より多い"), plantIds: monstera,
            newPhotos: [photo("2026-10-03", .systemGreen), photo("2026-10-03", .systemTeal)]
        ))
        try store.save(EventDraft(event: Event(type: .bloom, date: day("2026-11-15")), plantIds: ids("シクラメン")))
        try store.addPhotos([photo("2026-05-02", .systemMint)], plant: monstera[0])
        try store.addPhotos([photo("2026-11-15", .systemPink)], plant: ids("シクラメン")[0])
        try store.setHasLeaves(true, plant: monstera[0], today: .today)
        try store.setPlace(.heated, plant: monstera[0])
        let lot = try store.addPlants(
            Plant(name: "パキポディウム", kind: "Pachypodium", price: 120, form: .seed, sowedOn: day("2026-10-10"), seedCount: 10),
            acquisition: Acquisition(date: day("2026-10-01"), shop: "たねや", total: 1200, quantity: 10)
        )[0]
        try store.sprout(2, from: lot.id, on: day("2026-10-18"))
        return store
    }

    private static func photo(_ date: String, _ color: UIColor) -> NewPhoto {
        let size = CGSize(width: 600, height: 600)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let jpeg = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.7) { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let leaf = UIImage(systemName: "leaf.fill")?.withTintColor(.white.withAlphaComponent(0.8))
            leaf?.draw(in: CGRect(x: 150, y: 150, width: 300, height: 300))
        }
        return NewPhoto(assetId: nil, takenOn: LocalDate(rawValue: date), jpeg: jpeg)
    }
}
#endif
