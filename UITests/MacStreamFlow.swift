#if targetEnvironment(simulator) && DEBUG
import XCTest
import NearDeskKit

final class MacStreamFlow: XCTestCase {
    @MainActor private func shot(_ name: String) {
        for (i, screen) in XCUIScreen.screens.enumerated() {
            let attachment = XCTAttachment(screenshot: screen.screenshot())
            attachment.name = "\(name)-\(i)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    @MainActor func testMacToDuo() throws {
        continueAfterFailure = false
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let marker = root.appendingPathComponent(".build/stream-probe")
        guard let name = try? String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
              name.hasPrefix("session."), !name.contains("/") else { throw XCTSkip("Use make test-stream") }
        let directory = marker.deletingLastPathComponent().appendingPathComponent(name)
        let app = XCUIApplication()
        app.launchArguments = ["-loopback-ui"]
        app.launch()
        XCTAssertTrue(app.buttons["prepare"].waitForExistence(timeout: 10))
        app.buttons["prepare"].tap()
        let field = app.staticTexts["phonePin"]
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        let phone = try XCTUnwrap(Fingerprint(field.label))
        try phone.value.write(to: directory.appendingPathComponent("phone"), atomically: true, encoding: .utf8)
        let file = directory.appendingPathComponent("invitation")
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            FileManager.default.fileExists(atPath: file.path)
        }, object: nil)
        wait(for: [ready], timeout: 14)
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("NDVL1|127.0.0.1|"))
        let input = app.textFields["invite"]
        input.tap()
        input.typeText(text + "\n")
        app.buttons["connect"].tap()
        XCTAssertTrue(app.staticTexts["测试画面"].waitForExistence(timeout: 10))
        let desktop = app.otherElements["desktop"]
        XCTAssertFalse(desktop.exists)
        shot("DuoFromMacWatch")
        XCTAssertTrue(desktop.waitForExistence(timeout: 10))
        let center = desktop.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.tap()
        let drag = desktop.coordinate(withNormalizedOffset: CGVector(dx: 0.39, dy: 0.52))
        let end = desktop.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.54))
        drag.press(forDuration: 0.55, thenDragTo: end)
        XCTAssertTrue(app.staticTexts["模拟控制"].exists)
        shot("DuoFromMacControl")
        app.buttons["sessionAction"].tap()
        XCTAssertTrue(app.buttons["prepare"].waitForExistence(timeout: 8))
    }
}
#endif
