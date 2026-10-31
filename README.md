# plantlog

植物管理iOSアプリ。記録の正（source of truth）は [plants-data](https://github.com/nasa9084/plants-data) で、アプリはGitHub APIでそこを読み書きし、端末にはキャッシュと未送信の変更だけを持つ。

## 構成

```text
Packages/PlantlogKit/          アプリの中身（Swift Package）
  Sources/Domain/              モデル、ULID、正規形JSON、変更の適用と3-wayマージ。UIもI/Oも持たない
  Sources/Store/               cache.sqlite（使い捨て）と outbox.sqlite（消さない）、画面用のクエリ（GRDB）
  Sources/GitHubSync/          GitHub APIクライアントと同期エンジン
  Tests/DomainTests/           Domainのテスト（Swift Testing）
    Fixtures/canonical/        plantctlのCanonicalが出力したゴールデンファイル
    Fixtures/records/          plants-dataの tools/plantctl/testdata/valid/ の写し
  Tests/StoreTests/
  Tests/GitHubSyncTests/       偽のGitHubを相手にした同期のテストを含む
docs/design.md                 設計書（Claude Docsから書き出したもの）
```

写真とアプリ本体（Xcodeプロジェクト）は作っていない。開発はここで止めている。設計は [docs/design.md](docs/design.md) にある。

## Domain

- 植物・イベント・資材・購入場所・即売会のファイルを読み書きする。知らない項目や値も持ったまま書き戻すので、新しい版やMacでの手編集が消えない
- JSONはplantctlと1バイトも違わない形で書く。plants-dataの形式を変えたら、`Fixtures/` をplantctlから作り直す
- 変更（`Change`）は、作成、フィールド単位の更新、削除、写真の紐づけの4種類。pushが競合したら、新しいコミットに当て直す
  - 別々のフィールドの変更は両方残る。`acquisition` の中も項目ごとに合わせる
  - 同じフィールドは後から送った変更が勝ち、上書きした値を競合として返す
  - 削除と編集がぶつかったら削除が勝ち、消えた内容を競合として返す
  - 状態変化イベントを足すと、同じコミットで植物の `status` も最新の状態変化に合わせる

## Store

- `cache.sqlite`：最後に同期したコミットの全レコードファイル（パス、blob SHA、中身）と、画面用のテーブル。画面用のテーブルは、未送信の変更を当てた後の状態を映す。消しても次のpullで元に戻る。スキーマを変えたら中身を捨てて作り直す
- `outbox.sqlite`：未送信の変更、送信中のpush、競合ログ。消さない。スキーマはマイグレーションで変える
- 読めないファイル（Macで壊したJSONなど）は読み飛ばし、「同期の問題」として残す
- 画面は `Queries` の関数をGRDBのValueObservationで監視する

## GitHubSync

- pull：refを If-None-Match 付きで読み、変わっていたらコミットのツリーを1回で取り、blob SHAが変わったファイルだけをGraphQLで100件ずつ取る
- push：pullしてから未送信の変更を当て直し、createCommitOnBranch（expectedHeadOid付き）で1コミットにする。ブランチが動いていたら、待ち時間を倍にしながら5回まで当て直す
- コミットメッセージは変更の要約（例：`施肥 2件、植物の編集 1件`）と、トレーラー `Plantlog-Device` と `Plantlog-Push`
- pushの応答が失われたら、次の同期で最近のコミットから `Plantlog-Push` を探し、届いていれば二重にコミットしない
- 同期は1本ずつ走らせる（actor）
- PATの期限は `GitHub-Authentication-Token-Expiration` ヘッダから読む

## テスト

```sh
swift test --package-path Packages/PlantlogKit
```

macOSでもLinuxでも動く（Linuxでは `libsqlite3-dev` が要る）。pushのたびに、GitHub ActionsがLinuxで同じテストを実行する。

アプリが書くファイルがplantctlの検査を通るかは、次のように確かめられる。

```sh
PLANTLOG_EXPORT_DIR=/tmp/export swift test --package-path Packages/PlantlogKit --filter writesCanonicalRecords
cd ../plants-data/tools/plantctl && go run . validate -root /tmp/export -schema ../../schema
```
