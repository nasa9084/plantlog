# plantlog

植物管理iOSアプリ。記録の正（source of truth）は [plants-data](https://github.com/nasa9084/plants-data) で、アプリはGitHub APIでそこを読み書きし、端末にはキャッシュと未送信の操作だけを持つ。

## 構成

```text
Packages/PlantlogKit/          アプリの中身（Swift Package）
  Sources/Domain/              モデル、ULID、正規形JSON、操作の適用と3-wayマージ。UIもI/Oも持たない
  Tests/DomainTests/           Domainのテスト（Swift Testing）
    Fixtures/canonical/        plantctlのCanonicalが出力したゴールデンファイル
    Fixtures/records/          plants-dataの tools/plantctl/testdata/valid/ の写し
```

Store（キャッシュとアウトボックス）、GitHubSync、写真、アプリ本体は、このあと足していく。

## Domain

- 植物・イベント・資材・購入場所・即売会のファイルを読み書きする。知らない項目や値も持ったまま書き戻すので、新しい版やMacでの手編集が消えない
- JSONはplantctlと1バイトも違わない形で書く。plants-dataの形式を変えたら、`Fixtures/` をplantctlから作り直す
- 変更は「操作」としてアウトボックスに積む（作成、フィールド単位の更新、削除、写真の紐づけ）。pushが競合したら、新しいコミットに当て直す
  - 別々のフィールドの変更は両方残る。`acquisition` の中も項目ごとに合わせる
  - 同じフィールドは後から送った変更が勝ち、上書きした値を競合として返す
  - 削除と編集がぶつかったら削除が勝ち、消えた内容を競合として返す
  - 状態変化イベントを足すと、同じコミットで植物の `status` も最新の状態変化に合わせる

## テスト

```sh
swift test --package-path Packages/PlantlogKit
```

macOSでもLinuxでも動く。pushのたびに、GitHub ActionsがLinuxで同じテストを実行する。
