import XCTest

/// Shared helpers for the focus-trap tests.
/// A "focus trap" is a state where no element has focus: the Siri Remote then does nothing.
class FocusTestCase: XCTestCase {
    var app: XCUIApplication!
    let remote = XCUIRemote.shared

    /// Every remote press of the running test, oldest first (printed when a check fails).
    var pressLog: [String] = []

    /// Side menu rows in display order (identifiers are "menu.<name>").
    static let menuSections = ["home", "live", "movies", "series", "search", "settings"]

    private let focusPredicate = NSPredicate(format: "hasFocus == true")

    // MARK: Set up / tear down

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        pressLog = []
        app = XCUIApplication()
        // Demo mode: fake account, fake data, no network (see DemoMode.swift in the app).
        app.launchArguments = ["-UITestDemo"]
        app.launch()

        XCTAssertTrue(element("menu.home").waitForExistence(timeout: 30),
                      "The side menu never appeared after launch.")
        assertSomethingFocused("launch")
    }

    override func tearDown() {
        let text = "Remote presses of this test (oldest first):\n" + pressLog.joined(separator: "\n")
        let attachment = XCTAttachment(string: text)
        attachment.name = "press-log"
        attachment.lifetime = .keepAlways
        add(attachment)
        super.tearDown()
    }

    // MARK: Elements

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    func count(of identifier: String) -> Int {
        app.descendants(matching: .any).matching(identifier: identifier).count
    }

    /// The element that has focus right now (first match).
    var focusedElement: XCUIElement {
        app.descendants(matching: .any).matching(focusPredicate).firstMatch
    }

    /// True when an element whose identifier starts with `prefix` has focus.
    func isFocused(prefix: String) -> Bool {
        let predicate = NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true", prefix)
        return app.descendants(matching: .any).matching(predicate).count > 0
    }

    /// Counting a query never fails the test, even when the screen changes while we look.
    func isFocused(identifier: String) -> Bool {
        let predicate = NSPredicate(format: "identifier == %@ AND hasFocus == true", identifier)
        return app.descendants(matching: .any).matching(predicate).count > 0
    }

    var anyChannelFocused: Bool { isFocused(prefix: "channel.") }
    var anyUpcomingFocused: Bool { isFocused(prefix: "upcoming.") }

    /// Index (in `menuSections`) of the side menu row that has focus, if any.
    var focusedMenuIndex: Int? {
        for (index, name) in Self.menuSections.enumerated() where isFocused(identifier: "menu.\(name)") {
            return index
        }
        return nil
    }

    /// True while the side menu is open (its rows are in the hierarchy).
    var menuIsOpen: Bool { element("menu.home").exists }

    /// True when focus is inside the side menu or its Movies/Series option list (menu open, focus on the left strip).
    var focusIsInSideMenu: Bool {
        if focusedMenuIndex != nil { return true }
        guard menuIsOpen else { return false }
        // snapshot() throws (instead of failing the test) when the element disappeared meanwhile.
        guard let snapshot = try? focusedElement.snapshot() else { return false }
        return snapshot.frame.midX < 290
    }

    // MARK: Waiting

    @discardableResult
    func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        repeat {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.25)
        } while Date() < end
        return condition()
    }

    // MARK: Remote

    func name(of button: XCUIRemote.Button) -> String {
        switch button {
        case .up: return "up"
        case .down: return "down"
        case .left: return "left"
        case .right: return "right"
        case .select: return "select"
        case .menu: return "menu"
        case .playPause: return "playPause"
        default: return "other"
        }
    }

    func press(_ button: XCUIRemote.Button) {
        pressLog.append(name(of: button))
        remote.press(button)
    }

    /// The last few presses, for failure messages.
    func recentPresses(_ n: Int = 15) -> String {
        pressLog.suffix(n).joined(separator: " > ")
    }

    // MARK: Checks

    /// Fails (with a screenshot) when nothing has focus for 3 seconds.
    func assertSomethingFocused(_ step: String, file: StaticString = #filePath, line: UInt = #line) {
        if app.state != .runningForeground {
            attachScreenshot("app-not-running-\(step)")
            XCTFail("App is not running in the foreground (crashed or left?) at step: \(step). Last presses: \(recentPresses())",
                    file: file, line: line)
            return
        }
        if focusedElement.waitForExistence(timeout: 3) { return }
        attachScreenshot("no-focus-\(step)")
        XCTFail("FOCUS TRAP: nothing has focus at step: \(step). Last presses: \(recentPresses())",
                file: file, line: line)
    }

    func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Fails (with a screenshot) when `condition` is not true within `timeout` seconds.
    func assertEventually(_ step: String, timeout: TimeInterval = 5,
                          file: StaticString = #filePath, line: UInt = #line,
                          _ condition: () -> Bool) {
        if waitUntil(timeout, condition) { return }
        attachScreenshot("failed-\(step)")
        XCTFail("Expected state not reached at step: \(step). Last presses: \(recentPresses())",
                file: file, line: line)
    }

    // MARK: Navigation

    /// Moves focus to a side menu row (the menu must have focus) without selecting it.
    func focusMenuRow(_ section: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let target = Self.menuSections.firstIndex(of: section) else {
            XCTFail("Unknown menu section \(section)", file: file, line: line)
            return
        }
        // Movies and Series: focus is in the genre column, the main sections are one step left.
        if focusedMenuIndex == nil && focusIsInSideMenu {
            press(.left)
            Thread.sleep(forTimeInterval: 0.6)
        }
        var attempts = 0
        while let current = focusedMenuIndex, current != target, attempts < 12 {
            press(current < target ? .down : .up)
            Thread.sleep(forTimeInterval: 0.3)
            attempts += 1
        }
        assertEventually("focus menu row \(section)", file: file, line: line) {
            self.focusedMenuIndex == target
        }
    }

    /// Opens a section from the side menu (focus stays on its row, or goes to the genres in Movies and Series).
    func openSection(_ section: String, file: StaticString = #filePath, line: UInt = #line) {
        focusMenuRow(section, file: file, line: line)
        press(.select)
        Thread.sleep(forTimeInterval: 0.8)
        assertSomethingFocused("select menu.\(section)", file: file, line: line)
    }

    /// Live TV: opens the section, waits for the channels, and moves focus onto the channel list.
    func openLiveTVAndFocusChannels(file: StaticString = #filePath, line: UInt = #line) {
        openSection("live", file: file, line: line)
        assertEventually("live channels loaded", timeout: 30, file: file, line: line) {
            self.element("channel.1001").exists
        }
        press(.right)
        assertSomethingFocused("live: right from menu", file: file, line: line)
        assertEventually("live: a channel has focus", file: file, line: line) { self.anyChannelFocused }
    }
}
