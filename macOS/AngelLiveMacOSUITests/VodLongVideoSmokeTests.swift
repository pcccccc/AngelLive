import XCTest

@MainActor
final class VodLongVideoSmokeTests: XCTestCase {
    func testLongVideoPosterPlaybackEpisodeRefreshAndClose() async {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AngelLiveVodDemo", "-AngelLiveVodDemoWork", "longVideo"]
        defer {
            if app.state != .notRunning { app.terminate() }
        }

        app.launch()
        app.activate()
        let window = app.windows.firstMatch
        if !window.waitForExistence(timeout: 2) {
            app.typeKey("n", modifierFlags: .command)
        }
        verify(window.waitForExistence(timeout: 5), "Expected the demo window", in: app)
        let closePoster = button(labeled: "关闭作品详情", in: window)
        let returnToPoster = button(labeled: "返回作品详情", in: window)
        let selectEpisodes = button(labeled: "选集", in: window)
        verify(await waitForText("海岬列车", in: window, timeout: 15),
               "Expected the long video poster title", in: app)
        verify(await waitForText("剧集 · 3 集", in: window), "Expected the series episode count", in: app)
        let play = button(labeled: "立即播放", in: window)
        verify(play.waitForExistence(timeout: 5) && closePoster.exists, "Expected poster controls", in: app)
        verify(button(labeled: "第 1 集", in: window).exists,
               "Expected the poster card to announce its episode number once", in: app)
        for (ordinal, subtitle) in [("第 2 集", "山间停靠"), ("第 3 集", "海岬终点")] {
            let card = button(containing: subtitle, in: window)
            verify(card.exists && card.label.hasPrefix(ordinal),
                   "Expected \(ordinal) with \(subtitle) on the poster", in: app)
        }
        verify(containsText("第01集", in: window, includingButtons: true) == false,
               "Expected the first episode number only once", in: app)
        verify(!returnToPoster.exists, "Expected the poster before playback", in: app)
        verify(app.windows.count == 1, "Expected exactly one demo window", in: app)
        capture("D1-macOS-poster", in: app)

        play.click()
        let pause = button(labeled: "暂停", in: window)
        verify(pause.waitForExistence(timeout: 5) && pause.isEnabled,
               "Expected the first episode to start playing", in: app)
        verify(returnToPoster.exists && selectEpisodes.exists, "Expected player controls", in: app)
        window.hover()
        settle(0.35)
        capture("D2-macOS-player", in: app)

        if !selectEpisodes.isHittable { window.hover() }
        verify(selectEpisodes.wait(for: \.isHittable, toEqual: true, timeout: 5),
               "Expected the episode selector to be hittable", in: app)
        selectEpisodes.click()
        let firstEpisode = button(containing: "第 1 集", in: window)
        let secondEpisode = button(containing: "山间停靠", in: window)
        let thirdEpisode = button(containing: "海岬终点", in: window)
        verify(secondEpisode.waitForExistence(timeout: 5), "Expected the second episode in the drawer", in: app)
        verify(firstEpisode.exists && thirdEpisode.exists, "Expected all three episodes in the drawer", in: app)
        verify(containsText("第01集", in: window, includingButtons: true) == false,
               "Expected drawer first episode title to be normalized", in: app)
        settle(0.45)
        capture("D2a-macOS-episode-drawer", in: app)

        verify(secondEpisode.wait(for: \.isHittable, toEqual: true, timeout: 5),
               "Expected the second episode to be hittable", in: app)
        secondEpisode.click()
        verify(secondEpisode.waitForNonExistence(timeout: 5), "Expected the episode drawer to close", in: app)
        window.hover()
        verify(await waitForText("第 2 集 · 山间停靠", in: window),
               "Expected the player to select the second episode", in: app)
        verify(pause.waitForExistence(timeout: 5) && pause.isEnabled,
               "Expected the deferred second episode to start playing", in: app)
        verify(!window.buttons["重试"].exists && !app.alerts.firstMatch.exists,
               "Expected playback without an error prompt", in: app)
        settle(0.35)
        capture("D2b-macOS-episode2-playing", in: app)

        window.hover()
        verify(returnToPoster.wait(for: \.isHittable, toEqual: true, timeout: 5),
               "Expected the return control to be hittable", in: app)
        returnToPoster.click()
        verify(closePoster.waitForExistence(timeout: 5), "Expected to return to the poster", in: app)
        verify(await waitForText("海岬列车", in: window), "Expected the poster title after playback", in: app)
        capture("D3-macOS-returned-poster", in: app)
        closePoster.click()
        verify(await waitForText("精选演示", in: window),
               "Expected to return to the demo showcase", in: app)
        verify(!returnToPoster.exists && !closePoster.exists && app.windows.count == 1,
               "Expected one demo window without playback or poster controls", in: app)
        settle(0.45)
        capture("D3-macOS-returned-showcase", in: app)
    }

    private func waitForText(_ snippet: String, in window: XCUIElement, timeout: TimeInterval = 5) async -> Bool {
        let matches = NSPredicate { _, _ in
            self.containsText(snippet, in: window) == true
        }
        if matches.evaluate(with: nil) { return true }
        let expectation = XCTNSPredicateExpectation(predicate: matches, object: nil)
        return await XCTWaiter.fulfillment(of: [expectation], timeout: timeout) == .completed
    }

    private func containsText(_ snippet: String, in window: XCUIElement, includingButtons: Bool = false) -> Bool? {
        // Headings, ordinary text and combined player titles expose different AX attributes on macOS.
        func matches(_ node: any XCUIElementSnapshot) -> Bool {
            if node.elementType == .button && !includingButtons { return false }
            if node.label.contains(snippet) || (node.value as? String)?.contains(snippet) == true { return true }
            return node.children.contains(where: matches)
        }
        return (try? window.snapshot()).map(matches)
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func button(labeled label: String, in window: XCUIElement) -> XCUIElement {
        window.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    private func button(containing title: String, in window: XCUIElement) -> XCUIElement {
        window.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
    }

    private func verify(_ condition: Bool, _ message: String, in app: XCUIApplication,
                        file: StaticString = #filePath, line: UInt = #line) {
        guard !condition else { return }
        // Preserve the failure before XCTest aborts the test.
        capture("Failure: \(message)", in: app)
        if app.state != .notRunning { app.terminate() }
        XCTFail(message, file: file, line: line)
    }

    private func capture(_ name: String, in app: XCUIApplication) {
        let isRunning = app.state != .notRunning
        let window = app.windows.firstMatch
        if isRunning, window.exists {
            let screenshot = XCTAttachment(screenshot: window.screenshot())
            screenshot.name = name
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
        let hierarchy = XCTAttachment(string: isRunning ? app.debugDescription : "Application state: notRunning")
        hierarchy.name = "\(name) accessibility hierarchy"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
    }
}
