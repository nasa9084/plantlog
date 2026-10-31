# 植物管理iOSアプリ 設計書

Sep 24, 2026 · nasa9084

> 2026-11-01にClaude Docsから書き出した。実装したのはフェーズ0（plants-data）と、フェーズ1のうちDomain・Store・GitHubSyncまでで、画面は作っていない。開発はここで止めている。
>
> 実装では、Pullの5番目（初回などにtarballでまとめて取り込む）は採らず、初回もGraphQLでblobを100件ずつ取る形にした。

## 概要とゴール

150鉢を超える植物の購入情報・施肥/薬剤の履歴・生死の状態・写真を、iPhoneから記録する個人用アプリを自前サーバーなしで作る。記録データの正（source of truth）はGitHubのprivateリポジトリに置き、アプリはローカルキャッシュを読み書きして裏で同期する。写真はアプリに取り込まず、iPhoneの写真ライブラリにある写真を鉢に紐づけるだけにする。

### 設計方針

- **Gitが正**：植物と履歴は1レコード1ファイルのJSONでGitHubに置く。差分・履歴・巻き戻しはgitに任せる
- **ローカルファースト**：画面はローカルキャッシュだけで描画し、変更はアウトボックスに積んで後で送る。圏外やAPI障害中でも記録できる
- **キャッシュは使い捨て**：ローカルDBはいつでもGitHubから作り直せる。作り直せないのは未送信の変更だけなので、それだけを別に永続化する
- **写真は参照だけ持つ**：原本はiPhoneの写真ライブラリにあり、バックアップはこれまで通りGoogle Photosアプリが担う。アプリは「どの写真がどの鉢のものか」だけをGitHubに書く
- **サーバーレス**：アプリが呼ぶ外部APIはGitHubだけ。サーバー側の処理はGitHub Actions（スキーマ検証・集計）に限る

### MVPのスコープ

- 植物の基本情報：名前、学名、入手日、入手先、価格、タグ、入手経路（購入・譲受・株分け・挿し木）
- 施肥・薬剤の投与履歴：資材マスタ、希釈倍率、複数鉢への一括記録
- 状態：生育中・枯死・譲渡などと、その変化履歴
- 写真：アプリで撮るか写真ライブラリから選んで鉢に紐づけ、鉢ごとの写真一覧とタイムラインに表示

### 非ゴール

- 複数人での共同編集、公開・共有
- 置き場所・鉢・用土の記録（手間に見合わない）
- 水やりの網羅的な記録（同じイベント型で後から足せる形にはしておく）
- 写真の保存とバックアップ（これまで通りGoogle Photosアプリに任せる）
- iPad・Android・Webクライアント（データがJSONなので、読むだけなら後から何でも作れる）

## 全体アーキテクチャ

アプリはローカルキャッシュだけを見て動き、外部と通信するのはGitHub同期エンジンだけ。写真は端末内の写真ライブラリから直接読むので、通信もGoogleのAPIも使わない。

```mermaid
flowchart LR
  subgraph phone["iPhone"]
    UI["SwiftUI画面"]
    Cache[("ローカルキャッシュ")]
    Outbox[("アウトボックス")]
    Sync["GitHub同期エンジン"]
    Thumb[("サムネイル")]
    Lib[("写真ライブラリ")]
  end
  GH[("GitHub private repo<br/>記録の正")]
  CI["GitHub Actions<br/>検証・集計"]
  GP[("Google Photos<br/>既存のバックアップ")]
  UI -- 読む --> Cache
  UI -- 書く --> Outbox
  Outbox --> Sync
  Sync -- commit / pull --> GH
  Sync -- 反映 --> Cache
  UI -- 撮影・参照 --> Lib
  Lib -- 縮小して保存 --> Thumb
  GH --> CI
  Lib -. Google Photosアプリ .-> GP
```

画面の読み書きは端末内で完結し、外部と通信するのは同期エンジンだけ。写真は、写真ライブラリの識別子や撮影日時などの参照だけが記録としてGitHubへ流れる。Google Photosへのバックアップはアプリと関係なく、これまで通り動く。

| コンポーネント | 持つもの | 役割 | 失ったときの影響 |
| --- | --- | --- | --- |
| GitHubリポジトリ | 植物・イベント・資材・入手先のJSON | 記録の正。履歴・差分・復元 | 記録を失う（リポジトリ自体のバックアップで守る） |
| 写真ライブラリ | 写真の原本 | 撮影と保存。アプリは読むのと、アプリ内で撮った写真を足すだけ | アプリではサムネイルだけ見られる。原本はGoogle Photosに残る |
| Google Photos | 写真ライブラリのバックアップ | 原本の保全。アプリは触らない | アプリへの影響なし |
| ローカルキャッシュ | GitHubの写し＋集計用インデックス | 描画、検索、集計、オフライン閲覧 | GitHubから再構築できる |
| アウトボックス | 未送信の変更操作 | オフライン記録、再送、競合時の再適用 | 未送信分だけ失う |
| サムネイル | 紐づけた写真の縮小版 | 一覧の高速表示、原本が端末から消えたときの代わり | 原本が端末にあれば作り直せる |
| GitHub Actions | なし | スキーマ検証、集計ファイル生成 | 影響なし |

写真やサムネイルをGitに入れない理由は容量だ。仮に150鉢を月1枚ずつ撮ると年1,800枚、1枚3MBなら年5GBを超え、cloneもAPI取得も年々重くなる。

## データモデル

記録の単位は「植物（1鉢）」と「イベント（1回の作業）」の2つで、資材・購入場所・即売会はマスタとして参照する。フィールドは現行のNotion「植物管理」「薬剤管理」をそのまま移せるように対応づけている。

### 植物（plants）

| フィールド | 型 | 内容 | Notionの対応 |
| --- | --- | --- | --- |
| id | ULID | 不変ID。ファイル名にも使う | — |
| label | 文字列 | 鉢札・QR用の短い番号（例 P-042） | — |
| name | 文字列 | 表示名 | 名前 |
| scientificName, genus | 文字列 | 学名と属（絞り込み用） | — |
| acquisition.date | 日付 | 入手日 | 購入日 |
| acquisition.method | 列挙 | purchase / gift / propagation | — |
| acquisition.form | 列挙 | seedling / bare\_root / seed / bulb / offset / rhizome / cutting | 開始時状態 |
| acquisition.vendorId | 参照 | 購入場所 | 購入場所 |
| acquisition.fairId | 参照 | 即売会・イベント | 購入イベント |
| acquisition.price | 金額 | amount（整数・税込）＋currency | 価格 |
| acquisition.sowedOn | 日付 | 播種日（form=seedのとき） | 播種日 |
| parentId | 参照 | 親株（株分け・挿し木の元） | 親株 |
| status | 列挙 | alive / dead / transferred | 状態（☆/★） |
| tags, note | 文字列 | 自由分類とメモ | memo |
| coverPhoto | 写真参照 | 一覧に出す代表写真。未指定なら最新の写真 | — |

Notionの最終植替日は、移行時に植替えイベントへ変換する。ページ内の画像は移さず、Notionに残す。

### イベント（events）

| フィールド | 内容 |
| --- | --- |
| type | fertilize（施肥）/ pesticide（薬剤）/ repot（植替え）/ status（状態変化）/ observe（観察・写真）/ water / note |
| date | 実施日。時刻は持たず、同じ日の記録はIDの順（＝記録した順）に並べる |
| plantIds | 対象の鉢（1〜N） |
| applications | 資材ごとの materialId・希釈倍率・量・施用方法（葉面散布 / 灌注 / 株元） |
| targetPests | 対象の病害虫（薬剤のとき） |
| statusChange | 変化後の状態と理由（例 根腐れ） |
| photos | 紐づけた写真の参照（写真ライブラリの識別子・撮影日時・ファイル名・サイズ）。写真そのものは持たない |
| note | メモ。植替えで何か残したいときもここに書く |

### マスタ

- **資材（materials）**：種別（肥料 / 薬剤 / 活力剤）、名前、形態（Notionの形態）、有効成分とRACコード（Notionの成分）、ラベル記載の使用回数上限、よく使う倍率、在庫の有無
- **購入場所（vendors）**：名前、種別（実店舗 / 通販 / 個人）、別名リスト。Notion側には「コメリパワー 札幌発寒店」と「コメリパワー札幌発寒店」のような表記ゆれがあるので、別名で吸収する
- **即売会（fairs）**：名前、開催日、会場

### 状態の持ち方

```mermaid
stateDiagram-v2
  [*] --> alive: 入手
  alive --> dead: 枯死
  dead --> alive: 復活
  alive --> transferred: 譲渡・売却
```

状態は上書きせず、変化をstatusイベントとして積む。塊根や球根が翌年芽吹く「復活」もそのまま記録できる。plants側のstatusは最新イベントの写しで、同じコミットで更新する。

### 鉢ごとの回数集計

イベントは「1回の散布＝1ファイル」のまま複数鉢・複数資材を持ち、ローカルDBで「鉢×資材×有効成分」の行に展開して数える。30鉢に2剤を使えば展開後は60行になり、「この鉢にクロチアニジンを含む剤を今年何回使ったか」が一度のSQLで出る。Notionのリレーションとロールアップでは難しかった集計を、記録ファイルを細切れにせずに解ける。

## GitHubリポジトリ設計

privateリポジトリ1つに、1レコード1ファイルのJSONを種類別のディレクトリで置く。ファイル名は生成時に作るULIDなので、アプリとMac（手編集やスクリプト）から同時に記録を足しても衝突しない。

```text
plants-data/
├── plants/<ulid>.json            # 1鍢1ファイル（更新される）
├── events/2026/09/<ulid>.json    # 1作業1ファイル。実施月で分割
├── materials/  vendors/  fairs/
├── schema/*.schema.json          # JSON Schema
├── derived/                      # Actionsが生成する集計（任意）
└── .github/workflows/validate.yml
```

eventsを月で分けるのは、GitHubのWeb画面で一覧できる件数に収めるため。実施日を編集して月が変わったら、同じコミット内で削除＋追加として移動する。

### ファイル形式

```json
{
  "applications": [
    { "dilution": 1000, "materialId": "01M38FZY5KT9XSTMB5RFWY5PPG", "method": "foliar" }
  ],
  "date": "2026-09-24",
  "id": "01M38FZXRRZMKGS7EGV0JEQKFV",
  "note": "葉裏中心に散布",
  "photos": [],
  "plantIds": ["01KJQ6Y3W0WKSSYV4AVM47ME2J", "01M38FZY9W159M279HY8ZCYA36"],
  "schemaVersion": 1,
  "targetPests": ["ハダニ"],
  "type": "pesticide"
}
```

- **正規形で書く**：キー順ソート・固定インデント・末尾改行。同じ内容なら同じバイト列になり、diffがノイズにならない（上の例は読みやすさのため配列を1行に畳んでいる）。Swift標準のJSONEncoderはコロンの前に空白を入れるなど書式が独特なので、CIのフォーマッタを正とし、アプリの出力が一致することをゴールデンテストで担保する
- **日付と金額**：実施日や入手日は日付だけ（2025-04-29）。時刻を持つのは写真の撮影日時だけで、+09:00付きのISO 8601で書く。金額は整数と通貨コードの組
- **知らないフィールドを消さない**：アプリは読んだJSONの未知キーを保持したまま書き戻す。Macで手編集した項目や、新しい版のアプリが足した項目を古いアプリが消さないため
- **schemaVersion**：全ファイルに持たせ、読み込み時に旧版を変換する。一括変換が必要になったら、スクリプトで1コミットで書き換える
- **gitとIDで分かることは書かない**：変更日時と変更元はコミットの日時とトレーラーで、記録した時刻はID（ULID）で分かる。createdAt・updatedAt・deviceはファイルに持たない

YAMLではなくJSONにするのは、SwiftのCodableで追加ライブラリなしに扱え、アプリが書き戻したときにコメントが消える問題も起きないため。

### ID

- レコードIDはULID（26文字、生成時刻順に並ぶ）。端末で生成するのでオフラインでも採番できる
- 鉢札用のlabel（P-042）は人間向けの別名。オフライン中の追加やMacでの追加と重複しうるので、作成時は同期済みの最大値＋1を提案し、重複はCIで検出する
- Notionから移行するレコードは、Notionの作成日時でULIDを作ると並び順が保てる

### CIでの検証

- pushごとにGitHub Actionsで、JSON Schema検証・正規形チェック・参照整合性（plantIdsやmaterialIdの参照先があるか）・label重複・植物のstatusと最新の状態変化の一致・イベントの種類と資材の種別の一致を調べる
- 検証ツール（plantctl）はGoで書く。Notion移行スクリプトや集計、将来のMCPサーバーと型定義を共有できる
- アプリはmainに直接コミットするので、ブランチ保護や必須チェックは掛けない。CIは「壊れたら気づく」ためのものとし、失敗したら修正コミットで直す

## 同期設計

書き込みは「未送信の操作をGitHubの最新HEADの上に当て直し、1コミットにまとめて送る」。GraphQLの [createCommitOnBranch](https://docs.github.com/en/graphql/reference/commits) は複数ファイルを1回でコミットでき、expectedHeadOid（コミット前に期待するHEAD）が合わなければ失敗するので、これを楽観的排他に使う。

### Pull（GitHub → キャッシュ）

1. `git/ref/heads/main` を If-None-Match 付きで取得する。変化がなければ304が返り、[レート制限を消費しない](https://docs.github.com/en/rest/using-the-rest-api/best-practices-for-using-the-rest-api)
2. HEADが進んでいたら `git/trees/{sha}?recursive=1` で全ファイルのパスとblob SHAを1回で取る（[上限10万件・7MB](https://docs.github.com/en/rest/git/trees)で、数十年分は収まる）
3. ローカルの「パス→blob SHA」表と比べ、変わったblobだけ取得して、消えたパスはキャッシュから消す
4. キャッシュを1トランザクションで更新し、lastSyncedCommit を進める
5. 初回や数百ファイル以上の差分のときは、tarballを1回落としてまとめて取り込む

### Push（アウトボックス → GitHub）

アウトボックスには結果のファイルではなく「操作」を積む。createEvent・updatePlant（変更したフィールドと、編集時点の元の値）・attachPhotos などで、最新の状態に何度でも当て直せる。

```mermaid
sequenceDiagram
  participant A as アプリ
  participant G as GitHub
  A->>G: ref取得
  G-->>A: HEAD = c1
  A->>A: アウトボックスをc1に適用
  A->>G: createCommitOnBranch(expected=c1)
  G-->>A: 失敗（Macでの編集でc2ができていた）
  A->>G: treeと差分blobを取得
  A->>A: c2に当て直す（フィールド単位でマージ）
  A->>G: createCommitOnBranch(expected=c2)
  G-->>A: 成功（HEAD = c3）
```

成功したら操作をアウトボックスから消し、書いたファイルをそのままキャッシュへ反映する。失敗時はpullして当て直し、指数バックオフで数回まで再試行する。RESTのContents APIは1コミット1ファイルなので、「イベント追加＋植物のstatus更新」を原子的に書けず採らない。

### 競合の解き方

| ケース | 扱い |
| --- | --- |
| アプリとMacの両方で新規作成 | IDが別なので衝突しない |
| 同じ植物の別フィールドを編集 | 両方取り込む（元の値と比べる3-wayマージ） |
| 同じフィールドを別の値に編集 | 後から送った変更が勝ち、負けた値を競合ログに残す |
| 片方が削除、片方が編集 | 削除が勝ち、編集内容を競合ログに残す |
| Macなどで手編集したJSONが壊れている | そのファイルだけ読み飛ばし、「同期の問題」にパスを出す |

利用者は1人なので、同じフィールドを同時に別の値へ変えることはまず起きない。マージUIは作らず、競合ログを設定画面で見られれば十分とする。植物の削除は誤登録の取り消しに限り、手放した鉢はstatusで表す。

### 同期のタイミング

- 起動時とフォアグラウンド復帰時にpull
- 記録の直後は10秒ほど待ってからpushし、連続入力を1コミットにまとめる
- バックグラウンドへ移るとき、未送信があればpushする
- BGAppRefreshTaskは起動タイミングをOSが決めるので、補助としてだけ使う

想定の呼び出し回数は1日数十〜数百で、PATの[上限5,000回/時](https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api)や、書き込み系の二次制限（80回/分、500回/時）には届かない。トークン切れや圏外ではpushだけ止まり、記録はアウトボックスに溜まり続ける。

## 写真設計（写真ライブラリへの紐づけ）

写真はアプリに取り込まず、アップロードもしない。iPhoneの写真ライブラリにある写真を鉢に紐づけ、その参照だけをGitHubに書く。原本のバックアップはこれまで通りGoogle Photosアプリに任せ、鉢ごとの写真一覧はアプリで見る。

### Google Photosに上げない理由

- バックアップ済みの写真は、APIから読めない。[2025年3月31日以降](https://developers.google.com/photos/support/updates)、Library APIが扱えるのはアプリ自身が上げた写真とアルバムだけになった
- 同じ理由で、バックアップ済みの写真を鉢ごとのアルバムに入れることもAPIではできない。やるなら縮小版を別に上げることになり、バックアップと二重になる
- [Picker API](https://developers.google.com/photos/picker/guides/media-items)で選ばせる方法もあるが、選んだ写真のURLは60分で切れ、後から表示できない
- 上げなければ、Google CloudのOAuth設定・審査・クォータ・トークン失効の面倒がまるごと消える

### 紐づけ方

| 撮り方 | 紐づけ方 |
| --- | --- |
| アプリ内で撮る | 写真ライブラリに保存し、開いている鉢にその場で紐づける。保存した写真はGoogle Photosアプリがいつも通りバックアップする |
| 標準カメラで撮る | 「最近の写真」画面で撮影日ごとに並べ、鉢を選ぶかQRを読んで振り分ける |
| 記録と一緒に | 施肥・薬剤の記録シートで写真を選ぶと、そのイベントの写真になる |

写真ライブラリにはフルアクセスの許可をもらう。[限定アクセスでは、選んだ写真しか存在しないものとして扱われる](https://mackuba.eu/notes/wwdc21/improve-access-to-photos/)ため、後から参照を解決できなくなる。

### GitHubに書く参照

```json
{
  "cloudId": "…",
  "filename": "IMG_4821.HEIC",
  "height": 4284,
  "localId": "…/L0/001",
  "takenAt": "2026-09-24T10:12:04+09:00",
  "width": 5712
}
```

- localId（PHAssetのlocalIdentifier）は端末ごとに違うので、機種変更に備えて[クラウド識別子](https://mackuba.eu/notes/wwdc21/improve-access-to-photos/)（PHCloudIdentifier）も持つ
- 撮影日時・ファイル名・サイズも一緒に持ち、識別子で見つからないときはこれで探し直す。Google Photos側で人が探すときの手がかりにもなる
- 位置情報や画像そのものはGitHubに書かない

### 表示とサムネイル

- 一覧と詳細はPhotoKitで写真ライブラリから読み、長辺1,024px程度のサムネイルをアプリ内に保存する。一覧用の小さい画像はそこから作り、原本を端末から消したあとは詳細表示にも使う
- 端末から写真を消しても（Google Photosの「空き容量を増やす」など）、アプリではサムネイルで見られる。原本はGoogle Photosで探す
- サムネイルはApplication Supportに置くので端末のバックアップには含まれるが、GitHubには入れない
- 鉢の詳細では写真を時系列のグリッドで並べ、同じ鉢の育ち具合を見比べられるようにする

### 紐づけの解除と参照切れ

- 紐づけを外しても、写真そのものは消さない
- 月に1回、参照先が写真ライブラリにあるかを確かめ、見つからないものは「端末になし（サムネイルのみ）」と表示する

### 後から足せるもの

Google Photos側でも鉢ごとに見たくなったら、縮小版を鉢ごとのアプリ専用アルバムへ上げるモードを足せる。バックアップとは二重になるが、縮小版なら容量は小さい。要否は未決事項に置く。

## 認証とセキュリティ

認可が要る外部サービスはGitHubだけで、対象リポジトリ1つに絞ったfine-grained PATをKeychainに置く。写真は端末内の写真ライブラリを読むだけなので、OSの写真アクセス許可だけで済む。

### GitHub

- fine-grained PATを、対象リポジトリだけ・ContentsのRead and writeで作る（Metadataの読み取りは必須で付く）
- fine-grained PATは[2023年4月からGraphQLでも使える](https://github.blog/changelog/2023-04-27-graphql-improvements-for-fine-grained-pats-and-github-apps/)。トークンのリソースオーナーはリポジトリの持ち主（自分）に合わせる
- 個人用なら[期限なしも選べる](https://github.blog/changelog/2024-10-18-new-pat-rotation-policies-preview-and-optional-expiration-for-fine-grained-pats/)が、1年の期限を付ける。APIのレスポンスに載る[GitHub-Authentication-Token-Expirationヘッダ](https://github.blog/changelog/2021-07-26-expiration-options-for-personal-access-tokens/)を見て、期限2週間前からアプリ内で警告する
- 入力は初回に設定画面へ貼り付けるだけ
- createCommitOnBranchのコミットはトークンの持ち主名義になり、[GitHubが自動で署名する](https://docs.github.com/en/graphql/reference/commits)。どの端末からの変更かは、コミットメッセージのトレーラーに残す

### 写真ライブラリ

- 写真ライブラリへのフルアクセスを許可してもらう（理由は前節）。読むのは紐づけた写真とそのメタデータだけ
- アプリ内で撮った写真は、写真ライブラリへの追加として保存する

### 端末内

- トークンはKeychainに、「初回ロック解除後に読める」設定で置く。ロック中のバックグラウンド同期でも使えるようにするため
- リポジトリには秘密情報を置かない
- 写真の位置情報や画像はGitHubに書かない（前節）

## iOSアプリ構成

SwiftUIとSwift 6で作り、ドメインロジックをI/Oを持たない純Swiftのパッケージに切り出して、同期・写真・永続化をその外側に置く。最小OSはiOS 26とする（[iOS 27は2026年9月14日に出たばかり](https://www.macrumors.com/2026/09/13/ios-27-release-date-new-features/)で、iPhone 15 Proも対応）。

### 技術スタック

| 領域 | 採用 | 理由 |
| --- | --- | --- |
| UI | SwiftUI、Observation | 標準のまま一人で保守できる |
| ローカルDB | GRDB（SQLite） | 鉢×資材×成分の集計をSQLで書け、FTS5で検索もできる |
| 通信 | URLSession（async/await） | 追加依存なし |
| GitHub | REST＋GraphQLを手書き | 使うミューテーションは1つで、コード生成は不要 |
| 写真 | PhotoKit | 参照の解決、サムネイル取得、撮った写真の保存。通信は要らない |
| 撮影 | AVFoundationのカメラ | 撮ってすぐ、開いている鉢に紐づける |
| QR | VisionKitのDataScannerViewController | 鉢札を連続で読める |

SwiftDataでも作れるが、GROUP BYのような集計はメモリ上で組むことになる。150鉢規模なら性能は困らないので、SQLを書きたいかどうかで選べばよい。

### モジュール

| モジュール | 中身 |
| --- | --- |
| Domain | モデル、ULID、正規形JSON、操作の適用と3-wayマージ。UIもI/Oも持たない |
| Store | cache.sqlite（使い捨て）と outbox.sqlite（消さない）、集計クエリ |
| GitHubSync | APIクライアントと同期エンジン。actorで処理を直列化する |
| Photos | 写真ライブラリの参照解決、サムネイル保存、アプリ内カメラ |
| App | 画面、App Intents、バックグラウンドタスクの登録 |

DBファイルをキャッシュとアウトボックスで分けるのは、「キャッシュ再構築」をファイル削除だけで安全にするため。Domainは単体でテストでき、Goの検証ツールと同じゴールデンファイルで正規形を突き合わせる。

### バックグラウンド処理

| 処理 | 仕組み |
| --- | --- |
| 画面を閉じたときのpush | beginBackgroundTaskの猶予内で送る |
| 定期同期 | BGAppRefreshTask。実行時刻はOS任せなので補助扱い |
| 写真の参照切れチェック | BGProcessingTaskで月1回 |

### 画面

| 画面 | 主な機能 |
| --- | --- |
| 植物一覧 | 写真グリッドとリストの切替、状態・属・タグで絞り込み、最終施肥からの日数で並べ替え |
| 植物詳細 | 代表写真、基本情報、記録と写真のタイムライン、写真の時系列グリッド、撮影・施肥・薬剤・状態のクイック操作 |
| 記録シート | 種類 → 資材と倍率 → 対象鉢 → 日付・写真・メモ。対象鉢はタグでの一括選択、QR連続スキャン、前回と同じ鉢から選ぶ |
| 最近の写真 | 標準カメラで撮った写真を撮影日ごとに並べ、鉢を選ぶかQRを読んで振り分ける |
| マスタ | 資材・購入場所・即売会の編集 |
| 設定 | GitHubの接続、同期状態（最終同期コミット、未送信件数）、競合ログ、同期の問題、キャッシュ再構築 |

150鉢を回すうえで効くのは一括記録だ。Notionでは鉢×薬剤ごとに1行ずつ作っていた散布記録が、1回の入力で済む。薬剤を選んだ時点で、対象鉢ごとの今年の使用回数とラベルの上限を並べて出し、超える鉢は警告する。鉢札のQRには plantlog://p/P-042 のようなURLを入れ、標準カメラで読んでも該当の鉢が開くようにする。

### 配布

- 開発はMacBook ProのXcodeで行い、自分のiPhoneに直接入れる
- まずは無料のApple IDで試す。署名が7日で切れるので週に1回Xcodeから入れ直し、使い続けると決めたら[Apple Developer Program](https://developer.apple.com/jp/support/purchase-activation/)（年99米ドル相当、円価格は登録時に表示）に入る。入れば署名は1年持ち、TestFlightも使える

## リスクと代替案

外部APIへの依存はGitHubだけになったので、残る大きなリスクはGitHubのデータを失うことと、紐づけた写真が端末から消えることだ。どちらも副本（ミラーとサムネイル）で備える。

### リスク

| リスク | 起きると | 備え |
| --- | --- | --- |
| GitHubのリポジトリやアカウントを失う | 記録の正を失う | 自宅k8sのCronJobで毎日 git clone --mirror を取る。Macの作業コピーも副本になる |
| 紐づけた写真を端末から消す | アプリで原本が見られない | サムネイルをアプリ内に残す。原本はGoogle Photosのバックアップにある |
| 機種変更で写真の識別子が変わる | 紐づけが解決できない | クラウド識別子と、撮影日時・ファイル名・サイズで探し直す |
| トークンの漏えい | 植物データの改ざん | 権限は1リポジトリに限定済み。失効させて再発行する |
| アプリの不具合でデータを壊す | 誤った一括更新 | 全変更がコミットなので git revert で戻せる |
| 手編集で壊れたJSON | そのレコードだけ読めない | CIで検出し、アプリは該当ファイルだけ飛ばす |
| ファイル数の増加 | tree取得が重くなる | 年に数千ファイル増えても、tree APIの上限10万件まで数十年ある |

### 検討して採らなかった案

| 案 | 採らない理由 |
| --- | --- |
| 写真を年別・鉢別のアプリ専用アルバムへアップロード（初版の案） | Google Photosでも見られるが、バックアップと二重になり、OAuthの審査・クォータ・トークン失効の面倒も抱える |
| Picker APIでGoogle Photosの写真に紐づける | 選んだ写真のURLは60分で切れ、後から表示できない |
| 写真もGitHubに置く（LFS含む） | 容量と転送量が年々増え、cloneも重くなる |
| 端末にリポジトリをcloneする（libgit2） | iOSへの組み込みが重い。Gitの行単位マージはJSONの意味を知らず、結局アプリ側でマージが要る |
| RESTのContents APIで1ファイルずつ書く | 複数ファイルを原子的にコミットできない |
| Git Data API（blob → tree → commit → ref） | 原子的に書けるが呼び出しが4回以上。createCommitOnBranchなら1回で済み、署名も付く |
| GitHub App＋デバイスフロー | PATの手動更新はなくなるが、[ユーザーアクセストークンは8時間で切れる](https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/refreshing-user-access-tokens)ので更新処理が増える。1人で使うならPATで足りる |
| CloudKit（iCloud） | 正がAppleの中に閉じ、Macでの手編集やGo・CIでの集計がしにくい |
| 自宅サーバーにRDBとAPIを立てる | 常時稼働の面倒を見る必要があり、外出先から書くには公開経路も要る。RDBはGitHubのデータから後でいつでも作れる |

## 実装ロードマップ

写真なしで記録の同期を先に完成させ、Notionから移行して日常の記録を切り替えてから、写真と効率化を足す。同期がこの設計の一番難しい部分なので、最初に潰す。フェーズ3までで、概要に書いたMVPのスコープがそろう。

| フェーズ | 作るもの | 完了の目安 |
| --- | --- | --- |
| 0 準備 | リポジトリ、JSON Schema、Goの検証ツールとCI、PAT | 手書きのサンプルJSONがCIを通る |
| 1 記録の同期 | Domain・Store・GitHubSync、一覧・詳細・記録シート・設定 | 機内モードで記録し、復帰後に1コミットで反映される。Macで同時に編集しても両方残る |
| 2 Notion移行 | Goの移行スクリプト（植物管理・薬剤管理・散布履歴） | 全鉢と散布履歴が入り、件数がNotionと一致する |
| 3 写真の紐づけ | 写真ライブラリの参照、アプリ内カメラ、最近の写真の振り分け、サムネイル保存 | 標準カメラで撮った写真を、QRを使って各鉢へ振り分けられる |
| 4 150鉢向けの効率化 | QR鉢札、一括記録の強化、使用回数の警告、ショートカット、ウィジェット | 棚1段分の散布を1分以内で記録できる |
| 5 拡張 | Home Assistantの土壌水分センサーと鉢の紐づけ、リポジトリから作るSQLiteとMCPサーバー、Google Photosの鉢別アルバム（任意） | — |

移行では、購入場所と購入イベントの選択肢をマスタに変えて表記ゆれを寄せ、散布履歴は「同じ日・同じ薬剤」の行を1つのイベントにまとめ直す。最終植替日は植替えイベントに変える。Notionはそのまま残すので、ページ内の画像は移さない。

## 決定事項と未決事項

コメントで決まったものにはチェックを付け、→ の後に決定内容を書いて本文に反映した。チェックのないものは仮置きのまま設計している。

- [x] **アルバムの切り方**：年ごと（推奨）か、植物ごとか → アップロードをやめ、写真ライブラリの写真を鉢に紐づける形にした。鉢ごとの一覧はアプリで見る
- [x] **Notionの「状態」の意味**：☆＝生育中、★＝枯死または手放した、と読んで対応させている。★に譲渡も含むなら、移行時に分けたい → この読みで確定。★はdeadとして移行し、譲渡した鉢は移行後に個別に直す
- [x] **使う端末**：iPhoneだけか、iPad miniやiPad Proでも記録するか（iPadで使うならiPadOS 26の対応世代かを確認） → いったんiPhoneだけ
- [x] **移行後のNotion**：止めるか、読み取り専用で残すか → そのまま残す（ページ内の画像もNotionに置いておく）
- [x] **写真の解像度**：原寸のままでよいか（Googleアカウントの容量を使う） → アップロードをやめたので不要になった
- [x] **PATの期限**：1年＋期限前の警告でよいか、期限なしにするか → 1年＋期限前の警告で確定
- [x] **Apple Developer Program**：入るか（入らないと署名が7日で切れる） → まずは無料で7日ごとに入れ直して試し、続けるなら加入する
- [x] **端末の写真を消すか**：Google Photosの「空き容量を増やす」などで、端末から写真を消すことがあるか。消すなら、アプリ内に残すサムネイルを大きめにする → 消すことはある。サムネイルは長辺1,024px程度で残す
- [ ] **Google Photosの鉢別アルバム**：アプリ内の一覧で足りるか、Google Photosでも鉢ごとに見たいか。見たいなら縮小版を上げるモードを足す（バックアップとは二重になる） → 保留。写真機能を作るフェーズ3で決める

## 出典

- Google Photos（アップロードしない理由）：[APIの変更](https://developers.google.com/photos/support/updates)、[Picker API](https://developers.google.com/photos/picker/guides/media-items)
- PhotoKit：[クラウド識別子と限定アクセス（WWDC21セッションのノート）](https://mackuba.eu/notes/wwdc21/improve-access-to-photos/)
- GitHub：[createCommitOnBranch](https://docs.github.com/en/graphql/reference/commits)、[RESTのレート制限](https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api)、[条件付きリクエスト](https://docs.github.com/en/rest/using-the-rest-api/best-practices-for-using-the-rest-api)、[Git Trees API](https://docs.github.com/en/rest/git/trees)、[fine-grained PATとGraphQL](https://github.blog/changelog/2023-04-27-graphql-improvements-for-fine-grained-pats-and-github-apps/)、[期限なしPAT](https://github.blog/changelog/2024-10-18-new-pat-rotation-policies-preview-and-optional-expiration-for-fine-grained-pats/)、[トークン期限ヘッダ](https://github.blog/changelog/2021-07-26-expiration-options-for-personal-access-tokens/)、[GitHub Appのユーザートークン](https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/refreshing-user-access-tokens)
- Apple：[Apple Developer Programの登録料](https://developer.apple.com/jp/support/purchase-activation/)、[iOS 27のリリース（MacRumors）](https://www.macrumors.com/2026/09/13/ios-27-release-date-new-features/)
- Notion（移行元のスキーマ）：[植物管理](https://app.notion.com/p/98d43461e41f442ea5af1bf252da0884)、[薬剤管理](https://app.notion.com/p/31678ac61b1a8044ba27d979ef69a22b)
