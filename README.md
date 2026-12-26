# Botaniclip

植物の台帳のiOSアプリ「Botaniclip」（ボタニクリップ、iOS 26以上）。株ごとに、入手の情報、植え替えや施肥などの出来事、写真を記録する。記録は端末のSQLite 1つに持ち、通信はしない。

リポジトリとコードの中の名前は、作り始めたときの`plantlog`のまま。アイデアと問題は[Issue](https://github.com/nasa9084/plantlog/issues)で管理し、一覧と作る順番の案は[#5](https://github.com/nasa9084/plantlog/issues/5)にある。そこまでの経緯と調べたことは[検討資料](https://claude.ai/artifact/WBtersFtUZcCjHYVJvTS1S)にある。いまは段階1（3画面とNotionからの取り込み）で、Notionの表が正本。

## 構成

```text
App/                       画面（SwiftUI）
Packages/PlantlogKit/
  Sources/Domain/          記録の型、種類の一覧、検索の文字の揃え方、NotionのCSVの読み取りと株の照合
  Sources/Store/           SQLite（GRDB）への読み書き、取り込み、書き出し
  Tests/
Tests/Screenshots/         画面をひととおり操作して撮るUIテスト
tools/make-symbols.py      SF Symbolsにないアイコン（施肥、薬剤）を描いてApp/Assets.xcassetsに書き出す
project.yml                XcodeGenの設定。Xcodeプロジェクトはコミットしない
```

## 決めごと

- **後でiCloud同期を足す前提の表にする。** どの表も主キーは1列だけにし、ほかの列に重複禁止（UNIQUE）を付けない。テストで確かめている
- **タネはまとめて1件にする。** 株と同じ表に`seedCount`（タネの数）を持つ行として置くので、水やりや写真も株と同じように記録できる。発芽した分は、もとのタネを`lotId`で指す別の株にする。発芽した数は、その株を数えて出す。Notionの取り込みでは、タネの行を株と照合しない
- **最終植替日は持たない。** 植え替えの出来事から計算する
- **葉、花、枯れた・譲ったは出来事から決まる。** いちばん新しい出来事の状態になり、出来事を消すと戻る。初めての記録が「葉がある」「花がない」のときだけは、変化ではないので出来事を作らない
- **譲ったときの金額は出来事に持つ。** 何株かまとめて譲ったら、1株ずつではなく合計額を入れる。入れなくてもよい
- **写真は、写真ライブラリの写真の番号と、長辺800ピクセルの縮小版だけを持つ**

## Notionからの取り込み

Notionが書き出すCSVには行の番号がないので、前に取り込んだ行の内容で株を探す。まったく同じ行、名前と購入情報が同じ行、名前が1つしかない行、購入情報が1つしかない行（名前の変更）の順に当てる。CSVに`url`か`ID`の列があれば、それだけで決める。

前に取り込んだときの行を覚えておき、Notionで変わった項目だけを書き換える。アプリで直した項目は、Notionで同じ項目が変わらないかぎり残る。最終植替日が変わったら植え替えの出来事を足し、前の日付も残す。表からなくなった株は消さない。

「親株」は双方向のリレーションで、親の行にも子が入る。2行がお互いを指すときは、開始時状態が子株・根茎・茎でないほうを親にする。それで決まらなければ購入日の早いほうを親にし、それでも決まらなければ、どちらにも付けずに知らせる。同じ名前の株が複数あるときは、相手の行も自分を指している株、次に自分より後に買っていない株に絞る。

## テスト

```sh
swift test --package-path Packages/PlantlogKit
```

macOSでもLinuxでも動く（Linuxでは`libsqlite3-dev`が要る）。画面のテストは、アプリの中身を変えたPRのときだけMacで動き、画像を成果物`screens`に残す。

## TestFlight

Actionsの「Upload to TestFlight」を、mainで手動で動かす。要るものは次のとおりで、鍵が足りなければ何もせずに終わる。

- App Store Connectに登録したアプリ（`APP_BUNDLE_ID`と同じバンドルID）
- GitHubのEnvironment「testflight」（mainだけに絞る）のシークレット`ASC_KEY_ID`、`ASC_ISSUER_ID`、`ASC_KEY_P8`
