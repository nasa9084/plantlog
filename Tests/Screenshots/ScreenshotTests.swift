import XCTest

/// Goes through the three screens as a user would, on made-up plants (DemoData), and keeps a picture of each step.
final class ScreenshotTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ arguments: String...) {
        app.launchArguments = ["-PlantlogDemo", "-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"] + arguments
        app.launch()
        // The first row: with large text the others are below the edge
        XCTAssertTrue(plant("アガベ").waitForExistence(timeout: 30), "一覧が出ない")
    }

    private func plant(_ name: String) -> XCUIElement {
        app.buttons.containing(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
    }

    func testScreens() {
        launch()
        snapshot("01-list")

        // The page of a plant, reached through a search that must still be there afterwards
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("もんす")
        XCTAssertTrue(plant("パキラ").waitForNonExistence(timeout: 5), "検索で絞り込まれない")
        snapshot("02-search")
        plant("モンステラ").tap()
        XCTAssertTrue(app.staticTexts["出来事"].firstMatch.waitForExistence(timeout: 10), "株のページが出ない")
        sleep(1)
        snapshot("03-plant")
        app.buttons["咲いている"].firstMatch.tap()
        XCTAssertTrue(app.buttons["咲いている"].firstMatch.isSelected)
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS '開花'")).firstMatch.exists, "開花が出来事に残らない")
        snapshot("04-bloom")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(plant("モンステラ").waitForExistence(timeout: 5))
        XCTAssertFalse(plant("パキラ").exists, "戻ると検索が消える")
    }

    func testRecordingForSeveralPlants() {
        launch()
        app.buttons["選択"].firstMatch.tap()
        plant("モンステラ").tap()
        plant("パキラ").tap()
        snapshot("05-select")
        app.buttons["record-selected"].firstMatch.tap()
        XCTAssertTrue(app.buttons["施肥"].firstMatch.waitForExistence(timeout: 10), "記録の画面が出ない")
        app.buttons["施肥"].firstMatch.tap()
        app.buttons["活力剤"].firstMatch.tap()
        snapshot("06-record")
        app.buttons["save-event"].firstMatch.tap()

        XCTAssertTrue(app.buttons["選択"].firstMatch.waitForExistence(timeout: 10), "保存しても選択が終わらない")
        plant("パキラ").tap()
        let event = app.buttons.containing(NSPredicate(format: "label CONTAINS '活力剤 500倍'")).firstMatch
        for _ in 0 ..< 4 where !event.exists { app.swipeUp() }
        XCTAssertTrue(event.exists, "記録した出来事が出ない")
    }

    func testAddingAPesticideWhileRecording() {
        launch()
        plant("アガベ").tap()
        app.buttons["記録"].firstMatch.tap()
        XCTAssertTrue(app.buttons["薬剤"].firstMatch.waitForExistence(timeout: 10), "記録の画面が出ない")
        app.buttons["薬剤"].firstMatch.tap()
        app.buttons["肥料・薬剤を追加"].firstMatch.tap()
        let name = app.textFields["material-name"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText("殺菌剤見本")
        let usual = app.textFields["倍率"].firstMatch
        usual.tap()
        usual.typeText("2000")
        snapshot("20-add-material")
        // Straight from the number field, which must not lose what was typed
        app.buttons["save-material"].firstMatch.tap()

        XCTAssertTrue(app.buttons["save-event"].firstMatch.waitForExistence(timeout: 10))
        let dilution = app.textFields["倍率"].firstMatch
        XCTAssertTrue(dilution.waitForExistence(timeout: 5), "追加した薬剤が選ばれていない")
        XCTAssertEqual(dilution.value as? String, "2000")
        dilution.tap()
        // A tap selects the usual dilution, so typing replaces it
        sleep(1)
        dilution.typeText("1500")
        snapshot("21-record-pesticide")
        app.buttons["save-event"].firstMatch.tap()
        let event = app.buttons.containing(NSPredicate(format: "label CONTAINS '殺菌剤見本 1500倍'")).firstMatch
        XCTAssertTrue(event.waitForExistence(timeout: 10), "使った薬剤と倍率が出来事に出ない")
        snapshot("22-pesticide-event")
    }

    func testTransferringForAPrice() {
        launch()
        plant("アガベ").tap()
        XCTAssertTrue(app.buttons["記録"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["記録"].firstMatch.tap()
        XCTAssertTrue(app.buttons["譲った"].firstMatch.waitForExistence(timeout: 10), "記録の画面が出ない")
        app.buttons["譲った"].firstMatch.tap()
        let price = app.textFields["event-price"].firstMatch
        XCTAssertTrue(price.waitForExistence(timeout: 5), "金額の欄が出ない")
        price.tap()
        price.typeText("1500")
        snapshot("14-transfer")
        // Straight from the keyboard, without leaving the field first
        app.buttons["save-event"].firstMatch.tap()
        let event = app.buttons.containing(NSPredicate(format: "label CONTAINS '1,500円'")).firstMatch
        XCTAssertTrue(event.waitForExistence(timeout: 10), "金額が出来事に出ない")
        snapshot("15-transferred")
    }

    func testAddingAPlant() {
        launch()
        app.buttons["株を追加"].firstMatch.tap()
        let name = app.textFields["plant-name"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText("アガベ 見本")
        snapshot("07-add")
        app.buttons["保存"].firstMatch.tap()
        XCTAssertTrue(plant("アガベ 見本").waitForExistence(timeout: 10), "追加した株が一覧に出ない")
        app.buttons["設定"].firstMatch.tap()
        XCTAssertTrue(app.buttons["すべてを書き出す"].firstMatch.waitForExistence(timeout: 10))
        snapshot("08-settings")
    }

    func testSeeds() {
        launch()
        // A lot of seeds is one entry
        app.buttons["株を追加"].firstMatch.tap()
        XCTAssertTrue(app.buttons["タネをまとめて"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["タネをまとめて"].firstMatch.tap()
        let name = app.textFields["plant-name"].firstMatch
        name.tap()
        name.typeText("タネ見本")
        let count = app.textFields["タネの数"].firstMatch
        count.tap()
        count.typeText("3")
        snapshot("14-add-seeds")
        app.buttons["保存"].firstMatch.tap()
        XCTAssertTrue(plant("タネ見本").waitForExistence(timeout: 10), "追加したタネが一覧に出ない")
        snapshot("15-list-seeds")

        // Two of them sprout and become plants
        plant("タネ見本").tap()
        let sprout = app.buttons["発芽した分を株にする"].firstMatch
        XCTAssertTrue(sprout.waitForExistence(timeout: 10), "タネのページが出ない")
        sprout.tap()
        let increment = app.steppers.buttons.element(boundBy: 1)
        XCTAssertTrue(increment.waitForExistence(timeout: 10))
        increment.tap()
        snapshot("16-sprout")
        app.buttons["save-sprouts"].firstMatch.tap()
        XCTAssertTrue(plant("タネ見本 2").waitForExistence(timeout: 10), "発芽した株がタネのページに出ない")
        sleep(1)
        snapshot("17-seed-lot")
        plant("タネ見本 2").tap()
        let lot = plant("もとのタネ")
        for _ in 0 ..< 4 where !lot.exists { app.swipeUp() }
        XCTAssertTrue(lot.exists, "株からもとのタネをたどれない")
        snapshot("18-sprouted-plant")
    }

    func testLargeText() {
        launch("-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL")
        snapshot("09-large-list")
        plant("アガベ").tap()
        XCTAssertTrue(app.buttons["編集"].firstMatch.waitForExistence(timeout: 10))
        sleep(1)
        snapshot("10-large-plant")
        app.buttons["記録"].firstMatch.tap()
        XCTAssertTrue(app.buttons["save-event"].firstMatch.waitForExistence(timeout: 10))
        sleep(1)
        snapshot("11-large-record")
    }

    func testDarkMode() {
        launch("-PlantlogDark")
        snapshot("12-dark-list")
        plant("モンステラ").tap()
        XCTAssertTrue(app.buttons["編集"].firstMatch.waitForExistence(timeout: 10))
        sleep(1)
        snapshot("13-dark-plant")
    }

    private func snapshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
