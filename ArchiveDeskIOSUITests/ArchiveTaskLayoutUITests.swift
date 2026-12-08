import XCTest

final class ArchiveTaskLayoutUITests: XCTestCase {
    @MainActor
    func testOpenCurrentTaskAndCancelAtAccessibilitySize() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--packing-fixtures", "--performance-fixture", "--long-task-ui-fixture", "--accessibility-text",
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"
        ]
        app.launch()
        let source = app.descendants(matching: .any)["packingSource.Performance.bin"].firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 30))
        let create = app.buttons["createArchive"].firstMatch
        reveal(create, in: app)
        create.tap()
        let local = app.buttons["本机 ArchiveDesk 文件夹"].firstMatch
        XCTAssertTrue(local.waitForExistence(timeout: 5))
        local.tap()

        let cancel = app.buttons["liveCancelTask"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        XCTAssertTrue(cancel.isHittable)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(cancel.frame))
        XCTAssertTrue(app.descendants(matching: .any)["liveOperationPercent"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["liveOperationSpeed"].firstMatch.exists)

        app.buttons["文件"].firstMatch.tap()
        let task = app.buttons["currentTaskLanding"].firstMatch
        XCTAssertTrue(task.waitForExistence(timeout: 5))
        XCTAssertTrue(task.isHittable)
        XCTAssertLessThanOrEqual(task.frame.maxY, cancel.frame.minY)
        XCTAssertTrue(task.isEnabled)
        XCTAssertFalse(app.buttons["openArchive"].firstMatch.isEnabled)
        task.tap()
        XCTAssertTrue(app.descendants(matching: .any)["operationSpeed"].firstMatch.waitForExistence(timeout: 4))
        XCTAssertTrue(cancel.isHittable)
        cancel.tap()
        XCTAssertTrue(app.staticTexts["已取消"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(cancel.exists)
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<5 {
            if element.exists && element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.isHittable)
    }
}
