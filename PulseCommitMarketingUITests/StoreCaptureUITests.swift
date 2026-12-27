import XCTest

final class StoreCaptureUITests: XCTestCase {
    private let topInset: CGFloat = 110
    private let codeBlockPadding: CGFloat = 14
    private let menuPadding: CGFloat = 10
    private let dragSlop: CGFloat = 10
    private let eveningTimeZone = StoreCaptureUITests.timeZone(whereHourIs: 20)
    private var focus: [String: [Double]] = [:]

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func test_captureStoreScreens() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-marketingDemo", "-onboarding_completed", "YES", "-AppleICUForce24HourTime", "YES",
        ]
        app.launchEnvironment["TZ"] = eveningTimeZone.identifier
        app.launch()

        XCTAssertTrue(app.buttons["home.bigButton.topZone"].waitForExistence(timeout: 20))
        pause(2)
        scrollToEnd(app)
        let shareMenus = app.buttons.matching(identifier: "shareDay.menu")
        XCTAssertEqual(shareMenus.count, 2)
        assertVisible([app.staticTexts["SHARE A DAY"], shareMenus.element(boundBy: 1)], in: app)
        shareMenus.element(boundBy: 0).tap()
        let actions = ["Share ZIP", "Share summary.md", "Copy as Markdown"].map { app.buttons[$0] }
        XCTAssertTrue(actions[0].waitForExistence(timeout: 5))
        assertVisible(actions, in: app)
        pause(1.5)
        let menu = actions.dropFirst().reduce(actions[0].frame) { $0.union($1.frame) }
        capture("store-share", focus: menu.insetBy(dx: 0, dy: -menuPadding), in: app)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        pause(1)

        app.tabBars.buttons["History"].tap()
        pause(1.5)
        let newest = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "^[0-9a-f]{8}$")).firstMatch
        let host = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "agent.example.net")).element(boundBy: 2)
        let rows = CGRect(x: 20, y: newest.frame.minY - 10, width: app.frame.width - 40, height: host.frame.maxY - newest.frame.minY + 22)
        capture("store-history", focus: rows, in: app)

        app.tabBars.buttons["Destinations"].tap()
        XCTAssertTrue(app.staticTexts["agent.example.net"].waitForExistence(timeout: 10))
        app.staticTexts["GitHub"].tap()
        let agentFiles = app.switches["Agent files"]
        XCTAssertTrue(agentFiles.waitForExistence(timeout: 10))
        XCTAssertEqual(agentFiles.value as? String, "1")
        let tree = codeBlock(startingWith: "octo-runner/health-log@main", containing: "latest.json", in: app)
        align(app.staticTexts["REPOSITORY"], toTop: topInset + 3, in: app)
        assertVisible([agentFiles, tree], in: app)
        pause(1.5)
        capture("store-github", focus: tree.frame.insetBy(dx: -codeBlockPadding, dy: -codeBlockPadding), in: app)
        app.navigationBars.buttons.element(boundBy: 0).tap()

        XCTAssertTrue(app.staticTexts["agent.example.net"].waitForExistence(timeout: 10))
        app.staticTexts["agent.example.net"].tap()
        let endpoint = app.textFields["webhook.endpoint"]
        XCTAssertTrue(endpoint.waitForExistence(timeout: 10))
        let loaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS 'agent.example.net'"), object: endpoint)
        XCTAssertEqual(XCTWaiter().wait(for: [loaded], timeout: 10), .completed)
        let workouts = app.switches["webhookWorkout.toggle"]
        XCTAssertTrue(workouts.waitForExistence(timeout: 10))
        let payload = codeBlock(startingWith: "{", containing: "workout_text", in: app)
        scrollToEnd(app)
        XCTAssertEqual(workouts.value as? String, "1")
        assertVisible([workouts, payload], in: app)
        pause(1.5)
        capture("store-webhook", focus: payload.frame, in: app)

        try saveFrames()
    }

    @MainActor
    private func codeBlock(startingWith prefix: String, containing text: String, in app: XCUIApplication) -> XCUIElement {
        app.staticTexts
            .matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", prefix, text))
            .firstMatch
    }

    @MainActor
    private func scrollToEnd(_ app: XCUIApplication) {
        for _ in 0..<4 {
            app.swipeUp(velocity: .fast)
        }
        pause(1)
    }

    @MainActor
    private func align(_ element: XCUIElement, toTop top: CGFloat, in app: XCUIApplication) {
        for _ in 0..<8 {
            let distance = top - element.frame.minY
            if abs(distance) < 3 { return }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            let travel = distance + (distance > 0 ? dragSlop : -dragSlop)
            start.press(
                forDuration: 0.05,
                thenDragTo: start.withOffset(CGVector(dx: 0, dy: travel)),
                withVelocity: .slow,
                thenHoldForDuration: 0.3
            )
        }
    }

    @MainActor
    private func assertVisible(_ elements: [XCUIElement], in app: XCUIApplication) {
        let bottom = app.tabBars.firstMatch.frame.minY
        for element in elements {
            XCTAssertTrue(element.exists, "\(element)")
            XCTAssertGreaterThanOrEqual(element.frame.minY, topInset, "\(element) is under the navigation bar")
            XCTAssertLessThanOrEqual(element.frame.maxY, bottom, "\(element) is under the tab bar")
        }
    }

    private func pause(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    @MainActor
    private func capture(_ name: String, focus rect: CGRect, in app: XCUIApplication) {
        let screenshot = XCUIScreen.main.screenshot()
        let scale = screenshot.image.size.width * screenshot.image.scale / app.frame.width
        focus[name] = [rect.minX, rect.minY, rect.width, rect.height].map { Double(($0 * scale).rounded()) }
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func saveFrames() throws {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = eveningTimeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let content: [String: Any] = ["date": formatter.string(from: Date()), "focus": focus]
        let json = try JSONSerialization.data(withJSONObject: content, options: [.prettyPrinted, .sortedKeys])
        let attachment = XCTAttachment(data: json, uniformTypeIdentifier: "public.json")
        attachment.name = "frames"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private static func timeZone(whereHourIs hour: Int) -> TimeZone {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        let difference = hour - utc.component(.hour, from: Date())
        let offset = difference > 14 ? difference - 24 : difference
        let identifier = offset == 0 ? "Etc/GMT" : "Etc/GMT\(offset > 0 ? "-" : "+")\(abs(offset))"
        return TimeZone(identifier: identifier) ?? .gmt
    }
}
