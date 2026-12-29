#if DEBUG
import XCTest

@MainActor
final class FavoriteFilterTests: XCTestCase {
    func testRootFilterOnlyAppearsOnDemand() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("旧系统使用常驻搜索抽屉") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AngelLivePosterDemo", "favorite-root-tab"]
        app.launch()
        defer { app.terminate() }

        let filter = app.buttons["favorite.toolbar.filter"]
        let field = app.textFields["favorite.filter.field"]
        let clear = app.buttons["favorite.filter.clear"]
        let cancel = app.buttons["favorite.filter.cancel"]
        let noMatches = app.staticTexts["未找到相关主播"]
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        XCTAssertEqual(filter.label, "搜索收藏")
        XCTAssertFalse(app.searchFields.firstMatch.exists)
        XCTAssertFalse(field.exists)
        app.swipeUp()
        XCTAssertFalse(app.searchFields.firstMatch.exists)
        XCTAssertFalse(field.exists)

        filter.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        // 不点输入框，直接向目前拥有键盘焦点的控件键入。
        field.typeText("99")
        XCTAssertTrue(noMatches.waitForExistence(timeout: 5))
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        clear.tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 5))
        XCTAssertTrue(noMatches.waitForNonExistence(timeout: 5))
        XCTAssertTrue(field.exists)
        field.typeText("12")
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        cancel.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.searchFields.firstMatch.exists)
        XCTAssertFalse(filter.isSelected)

        filter.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertFalse(clear.exists)
        filter.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
    }
}
#endif
