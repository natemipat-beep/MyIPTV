import XCTest

/// Focus-trap tests: after every remote press, something must still have focus.
/// Each test starts a fresh app launch in demo mode (no network, fake data).
final class FocusTrapTests: FocusTestCase {

    // MARK: Side menu

    func testSideMenuNavigation() {
        for section in Self.menuSections {
            focusMenuRow(section)
            press(.select)
            Thread.sleep(forTimeInterval: 1.0)
            assertSomethingFocused("\(section): select")

            press(.right)
            Thread.sleep(forTimeInterval: 0.5)
            assertSomethingFocused("\(section): right")

            press(.left)
            Thread.sleep(forTimeInterval: 0.5)
            assertSomethingFocused("\(section): left")

            // Left from the content must reopen the side menu. If it did not, try Back
            // (never press Back while the menu already has focus: that would leave the app).
            if !isFocused(identifier: "menu.\(section)") && !waitUntil(2, { self.isFocused(identifier: "menu.\(section)") }) {
                if !focusIsInSideMenu {
                    press(.menu)
                }
                assertEventually("\(section): menu row focused after left/back") {
                    self.isFocused(identifier: "menu.\(section)")
                }
            }
        }
    }

    // MARK: Live TV

    func testLiveTVBasics() {
        openLiveTVAndFocusChannels()

        // The programme list must have loaded for "right" to go there.
        assertEventually("live: upcoming rows loaded", timeout: 15) { self.element("upcoming.0").exists }
        press(.right)
        assertSomethingFocused("live: right to upcoming")
        assertEventually("live: an upcoming row has focus") { self.anyUpcomingFocused }

        press(.left)
        assertSomethingFocused("live: left from upcoming")
        assertEventually("live: a channel has focus again") { self.anyChannelFocused }

        for i in 1...3 {
            press(.down)
            assertSomethingFocused("live: down #\(i)")
        }
        press(.up)
        assertSomethingFocused("live: up")
        assertEventually("live: still on a channel") { self.anyChannelFocused }

        // Back from the channel list opens the side menu on the Live TV row.
        press(.menu)
        assertSomethingFocused("live: back to menu")
        assertEventually("live: menu row focused after back") { self.isFocused(identifier: "menu.live") }
    }

    func testLivePlayerOpenClose() {
        openLiveTVAndFocusChannels()

        // Rounds 1-3: wait for the preview to start first (the player then zooms from the preview).
        // Rounds 4-6: open and close quickly (no preview yet), the "open/close stress".
        for round in 1...6 {
            let patient = round <= 3
            Thread.sleep(forTimeInterval: patient ? 1.5 : 0.1)

            press(.select)
            assertEventually("player opens (round \(round))", timeout: 10) { self.count(of: "player.live") > 0 }
            Thread.sleep(forTimeInterval: patient ? 1.5 : 0.5)

            press(.menu)
            Thread.sleep(forTimeInterval: 2)
            assertEventually("player closed (round \(round))", timeout: 1) { self.count(of: "player.live") == 0 }
            assertSomethingFocused("after closing the player (round \(round))")
            assertEventually("Live TV channels visible after player (round \(round))", timeout: 3) {
                self.element("channel.1001").exists
            }
        }
    }

    func testLayoutEditor() {
        openLiveTVAndFocusChannels()

        // Play/Pause starts the editor, Play/Pause saves.
        press(.playPause)
        assertEventually("editor opens", timeout: 5) { self.count(of: "editor.overlay") > 0 }
        assertSomethingFocused("editor: opened")
        let editorPresses: [XCUIRemote.Button] = [.left, .right, .up, .down, .select, .select, .select]
        for button in editorPresses {
            press(button)
            Thread.sleep(forTimeInterval: 0.3)
            assertSomethingFocused("editor: \(name(of: button))")
        }
        press(.playPause)
        assertEventually("editor closes after save", timeout: 5) { self.count(of: "editor.overlay") == 0 }
        Thread.sleep(forTimeInterval: 1)
        assertSomethingFocused("editor: after save")

        // Again, this time cancelled with Back.
        press(.playPause)
        assertEventually("editor opens again", timeout: 5) { self.count(of: "editor.overlay") > 0 }
        assertSomethingFocused("editor: opened again")
        press(.menu)
        assertEventually("editor closes after back", timeout: 5) { self.count(of: "editor.overlay") == 0 }
        Thread.sleep(forTimeInterval: 1)
        assertSomethingFocused("editor: after back")
    }

    // MARK: Movies and series

    func testMoviesGridAndDetail() {
        openSection("movies")
        Thread.sleep(forTimeInterval: 2)   // the demo catalog builds its index off the main thread

        press(.right)
        Thread.sleep(forTimeInterval: 1)
        assertSomethingFocused("movies: right to grid")
        assertEventually("movies: focus left the side menu") { !self.focusIsInSideMenu }

        press(.select)
        assertEventually("movie detail opens", timeout: 10) { self.count(of: "movie.detail") > 0 }
        Thread.sleep(forTimeInterval: 1)
        assertSomethingFocused("movie detail: opened")

        press(.menu)
        assertEventually("movie detail closes", timeout: 5) { self.count(of: "movie.detail") == 0 }
        Thread.sleep(forTimeInterval: 1)
        assertSomethingFocused("movies: back to grid")
        assertEventually("movies: grid has focus (not the menu)") { !self.focusIsInSideMenu }

        press(.left)
        assertSomethingFocused("movies: left to menu")
        assertEventually("movies: menu row focused after left") { self.isFocused(identifier: "menu.movies") }
    }

    func testSeriesGridAndDetail() {
        openSection("series")
        Thread.sleep(forTimeInterval: 2)

        press(.right)
        Thread.sleep(forTimeInterval: 1)
        assertSomethingFocused("series: right to grid")
        assertEventually("series: focus left the side menu") { !self.focusIsInSideMenu }

        press(.select)
        assertEventually("series detail opens", timeout: 10) { self.count(of: "series.detail") > 0 }
        Thread.sleep(forTimeInterval: 1)
        assertSomethingFocused("series detail: opened")

        press(.menu)
        assertEventually("series detail closes", timeout: 5) { self.count(of: "series.detail") == 0 }
        Thread.sleep(forTimeInterval: 1)
        assertSomethingFocused("series: back to grid")

        press(.left)
        assertSomethingFocused("series: left to menu")
        assertEventually("series: menu row focused after left") { self.isFocused(identifier: "menu.series") }
    }

    // MARK: Search and Settings

    func testSearchAndSettings() {
        for section in ["search", "settings"] {
            openSection(section)
            press(.right)
            Thread.sleep(forTimeInterval: 0.8)
            assertSomethingFocused("\(section): right")

            // Back (or Left) must bring the menu back; never press Back while the menu has focus.
            if !focusIsInSideMenu {
                press(.menu)
                Thread.sleep(forTimeInterval: 0.8)
            }
            assertSomethingFocused("\(section): back")
            assertEventually("\(section): menu row focused after back") {
                self.isFocused(identifier: "menu.\(section)")
            }
        }
    }

    // MARK: Monkey

    /// 150 pseudo-random presses (fixed seed, so a failure can be replayed). After each one, something must have focus.
    func testMonkey() {
        var generator = SeededGenerator(seed: 20261221)
        let all: [XCUIRemote.Button] = [.up, .down, .left, .right, .select, .menu, .playPause]

        for step in 1...150 {
            var button = all[Int(generator.next() % UInt64(all.count))]
            // Back with the side menu focused would leave the app: pick something else.
            while button == .menu && focusIsInSideMenu {
                button = all[Int(generator.next() % UInt64(all.count))]
            }
            press(button)
            Thread.sleep(forTimeInterval: 0.35)
            assertSomethingFocused("monkey step \(step) (\(name(of: button)))")
        }
        print("Monkey finished. Last presses: \(recentPresses(15))")
    }
}

/// Small deterministic random generator (SplitMix64): the same seed always gives the same presses.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
