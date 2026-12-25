import Foundation

/// A kind of plant: the unit of the care catalogue, one per genus.
public struct PlantKind: Hashable, Sendable, Identifiable {
    /// The scientific genus name, stored in `Plant.kind`.
    public let genus: String
    public let title: String
    /// Other names that show up in the names of plants.
    let aliases: [String]

    public var id: String { genus }

    init(_ genus: String, _ title: String, _ aliases: [String] = []) {
        self.genus = genus
        self.title = title
        self.aliases = aliases
    }

    public static func named(_ genus: String) -> PlantKind? {
        all.first { $0.genus == genus }
    }

    /// Guesses the kind from a plant's name. The longest name found in it wins,
    /// so ヒメモンステラ is not taken for モンステラ.
    public static func guess(from name: String) -> PlantKind? {
        let key = SearchText.normalize(name).filter { !$0.isWhitespace }
        return keys.filter { key.contains($0.key) }.max { $0.key.count < $1.key.count }?.kind
    }

    private static let keys: [(key: String, kind: PlantKind)] = all.flatMap { kind in
        ([kind.genus, kind.title] + kind.aliases).map { (SearchText.normalize($0), kind) }
    }

    /// The genera of the care catalogue.
    public static let all: [PlantKind] = [
        PlantKind("Acer", "カエデ", ["モミジ"]),
        PlantKind("Adansonia", "バオバブ", ["アダンソニア"]),
        PlantKind("Adenium", "アデニウム"),
        PlantKind("Aeonium", "アエオニウム", ["グリーノビア"]),
        PlantKind("Agave", "アガベ"),
        PlantKind("Aglaonema", "アグラオネマ"),
        PlantKind("Albuca", "アルブカ"),
        PlantKind("Alocasia", "アロカシア"),
        PlantKind("Aloe", "アロエ"),
        PlantKind("Ananas", "ミニパイン", ["パイナップル"]),
        PlantKind("Angiopteris", "リュウビンタイ"),
        PlantKind("Angraecum", "アングレカム"),
        PlantKind("Anoectochilus", "アネクトキルス"),
        PlantKind("Anthurium", "アンスリウム"),
        PlantKind("Asparagus", "アスパラガス"),
        PlantKind("Asplenium", "アスプレニウム"),
        PlantKind("Begonia", "ベゴニア"),
        PlantKind("Campanula", "カンパニュラ"),
        PlantKind("Chiloschista", "キロスキスタ"),
        PlantKind("Chlorophytum", "オリヅルラン"),
        PlantKind("Citrus", "キンカン", ["金柑", "ぷちまる"]),
        PlantKind("Clivia", "クンシラン", ["君子蘭"]),
        PlantKind("Cojoba", "エバーフレッシュ"),
        PlantKind("Coleus", "コリウス"),
        PlantKind("Crassula", "クラッスラ", ["南十字星", "ピラミダリス", "緑塔"]),
        PlantKind("Cyclamen", "シクラメン"),
        PlantKind("Dahlia", "ダリア"),
        PlantKind("Davallia", "シノブ", ["トキワシノブ", "ダバリア"]),
        PlantKind("Dendrobium", "デンドロビウム"),
        PlantKind("Deutzia", "ウツギ"),
        PlantKind("Dianthus", "カーネーション", ["ナデシコ"]),
        PlantKind("Dioscorea", "亀甲竜", ["ディオスコレア"]),
        PlantKind("Dischidia", "ディスキディア"),
        PlantKind("Dracaena", "ドラセナ", ["サンスベリア", "サンセベリア"]),
        PlantKind("Drosanthemum", "ドロサンテマム", ["紅宝石"]),
        PlantKind("Drynaria", "ドリナリア"),
        PlantKind("Dryopteris", "ベニシダ"),
        PlantKind("Echeveria", "エケベリア"),
        PlantKind("Epipremnum", "ポトス", ["エピプレムヌム"]),
        PlantKind("Ficus", "フィカス", ["ガジュマル", "ウンベラータ", "ゴムノキ"]),
        PlantKind("Fockea", "フォッケア", ["火星人"]),
        PlantKind("Fuchsia", "フクシア"),
        PlantKind("Furcraea", "フルクラエア"),
        PlantKind("Gentiana", "リンドウ"),
        PlantKind("Graptopetalum", "グラプトペタルム"),
        PlantKind("Graptoveria", "グラプトベリア"),
        PlantKind("Haworthia", "ハオルチア", ["錦ハオルチア", "オブツーサ"]),
        PlantKind("Helleborus", "クリスマスローズ"),
        PlantKind("Heptapleurum", "シェフレラ"),
        PlantKind("Hosta", "ホスタ", ["ギボウシ"]),
        PlantKind("Ilex", "ツゲ"),
        PlantKind("Kalanchoe", "カランコエ"),
        PlantKind("Lavandula", "ラベンダー"),
        PlantKind("Lewisia", "レウィシア"),
        PlantKind("Macodes", "マコデス"),
        PlantKind("Maianthemum", "マイヅルソウ"),
        PlantKind("Mammillaria", "マミラリア", ["春星", "桃花丸"]),
        PlantKind("Mandevilla", "サンパラソル", ["マンデビラ"]),
        PlantKind("Matelea", "マテレア", ["ゴノロブス"]),
        PlantKind("Mentha", "ミント"),
        PlantKind("Monstera", "モンステラ", ["マドカズラ"]),
        PlantKind("Myrmecodia", "ミルメコディア", ["アリ植物"]),
        PlantKind("Nemesia", "ネメシア"),
        PlantKind("Nepenthes", "ウツボカズラ", ["ネペンテス"]),
        PlantKind("Nephrolepis", "ネフロレピス", ["ネフロレピシス", "タマシダ"]),
        PlantKind("Olea", "オリーブ"),
        PlantKind("Pachira", "パキラ"),
        PlantKind("Pachypodium", "パキポディウム"),
        PlantKind("Peperomia", "ペペロミア", ["スイカペペ"]),
        PlantKind("Phalaenopsis", "コチョウラン", ["胡蝶蘭", "ファレノプシス"]),
        PlantKind("Philodendron", "フィロデンドロン"),
        PlantKind("Phlebodium", "フレボディウム", ["フレポディウム", "ブルースター"]),
        PlantKind("Phlegmariurus", "フペルジア", ["ヒモラン"]),
        PlantKind("Phymatosorus", "フィマトソラス"),
        PlantKind("Platycerium", "ビカクシダ", ["コウモリラン", "プラティケリウム"]),
        PlantKind("Pleione", "プレオネ"),
        PlantKind("Pleurothallis", "プレウロタリス"),
        PlantKind("Polypodium", "オオエゾデンダ"),
        PlantKind("Rhaphidophora", "ラフィドフォラ", ["ヒメモンステラ"]),
        PlantKind("Rhipsalis", "リプサリス"),
        PlantKind("Rhododendron", "サツキ", ["ツツジ"]),
        PlantKind("Rhynchospora", "シラサギカヤツリ"),
        PlantKind("Salvia", "ローズマリー", ["サルビア"]),
        PlantKind("Schlumbergera", "シャコバサボテン"),
        PlantKind("Scindapsus", "スキンダプサス", ["シンダプサス", "scindupsus"]),
        PlantKind("Sempervivum", "センペルビウム", ["センペルビブム", "巻絹"]),
        PlantKind("Senna", "センナ"),
        PlantKind("Serissa", "ハクチョウゲ", ["白丁花"]),
        PlantKind("Sinningia", "シンニンギア", ["断崖の女王"]),
        PlantKind("Sorbaria", "ホザキナナカマド"),
        PlantKind("Stephania", "ステファニア"),
        PlantKind("Syringa", "ライラック"),
        PlantKind("Thaumatophyllum", "セローム", ["フィロデンドロンセローム"]),
        PlantKind("Tillandsia", "チランジア", ["ティランジア", "ウスネオイデス", "キセログラフィカ", "イオナンタ", "ionanta"]),
        PlantKind("Tradescantia", "トラディスカンチア"),
        PlantKind("Trichodiadema", "トリコディアデマ"),
        PlantKind("Tricyrtis", "ホトトギス"),
        PlantKind("Vanda", "バンダ"),
        PlantKind("Welwitschia", "ウェルウィッチア", ["奇想天外"]),
        PlantKind("Zamioculcas", "ザミオクルカス"),
        PlantKind("Zanthoxylum", "サンショウ", ["山椒"]),
    ]
}
