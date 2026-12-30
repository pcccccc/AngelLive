import SwiftUI
import UIKit

@main @MainActor
private final class ChatTests: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = ChatTestScene.self
        return configuration
    }
}

@Observable private final class Feed {
    var history = LiveChatHistory()
    var showJump = false
    var jump = false
}

private struct TestList: View {
    @Bindable var feed: Feed
    let safeBottom: CGFloat

    var body: some View {
        ChatTableView(messages: feed.history, safeBottom: safeBottom, showJumpToLatest: $feed.showJump,
                      scrollToBottomRequest: $feed.jump)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private extension UIView {
    var chatTable: ChatListTableView? {
        if let table = self as? ChatListTableView { return table }
        for view in subviews {
            if let table = view.chatTable { return table }
        }
        return nil
    }
}

@MainActor
private final class ChatTestScene: UIResponder, UIWindowSceneDelegate {
    private var failures = 0
    private var scenarios = 0

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        Task { @MainActor in
            let window = UIWindow(windowScene: scene as! UIWindowScene)
            // Inputs to the bridge, measured in points from the window origin.
            for (width, height, top, safe) in [(430, 932, 455, 34), (440, 956, 464, 34), (820, 1180, 640, 20)] {
                window.frame = CGRect(x: 0, y: 0, width: width, height: height)
                await exercise(window, top: CGFloat(top), safe: CGFloat(safe))
            }
            print("Portrait chat: \(scenarios) scenarios, \(failures) failures")
            exit(failures == 0 ? 0 : 1)
        }
    }

    private func check(_ passed: Bool, _ name: String) {
        scenarios += 1
        if !passed { failures += 1 }
        print("\(name) \(passed ? "PASS" : "FAIL")")
    }

    private func settle(_ view: UIView, until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(1)
        repeat {
            view.layoutIfNeeded()
            if condition() { return true }
            try! await Task.sleep(for: .milliseconds(10))
        } while ContinuousClock.now < deadline
        return false
    }

    private func exercise(_ window: UIWindow, top: CGFloat, safe: CGFloat) async {
        let feed = Feed()
        let host = UIHostingController(rootView: TestList(feed: feed, safeBottom: safe))
        host.safeAreaRegions = []
        let viewport = window.bounds.divided(atDistance: top, from: .minYEdge).remainder
        host.view.frame = viewport
        window.addSubview(host.view)
        defer { host.view.removeFromSuperview() }
        host.view.layoutIfNeeded()
        guard await settle(host.view, until: { host.view.chatTable != nil }),
              let table = host.view.chatTable, let coordinator = table.delegate as? ChatTableView.Coordinator else {
            check(false, "mount")
            return
        }
        print("Viewport \(viewport), safe bottom \(safe)")
        let data = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).pngData { context in
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        let badge = DanmakuDisplayImage(url: URL(string: "data:image/png;base64," + data.base64EncodedString())!,
                                        pixelSize: nil, altText: "☆")
        func message(_ n: Int) -> ChatMessage {
            let text = n.isMultiple(of: 3) ? "海边的傍晚\n灯塔亮了" : "消息"
            let segments: [DanmakuDisplaySegment] = n.isMultiple(of: 2) ? [.text(text)] : [.image(badge), .text(text)]
            return ChatMessage(userName: "观众 \(n)", message: text, segments: segments)
        }
        func lastBubble(_ count: Int) -> CGRect? {
            guard table.numberOfRows(inSection: 0) == count,
                  let cell = table.cellForRow(at: .init(row: count - 1, section: 0)) as? ChatBubbleCell else { return nil }
            return cell.bubbleView.convert(cell.bubbleView.bounds, to: window)
        }
        let restingBottom = window.bounds.maxY - safe - 8
        check(table.numberOfRows(inSection: 0) == 0 && table.convert(table.bounds, to: window).maxY == window.bounds.maxY,
              "empty, extends to window edge")
        var grows = true
        var full = false
        var previous: CGFloat = 0
        var padded = true
        var resolvedImages = 0
        func hasAttachment(_ label: UILabel) -> Bool {
            guard let text = label.attributedText else { return false }
            var found = false
            text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
                if value != nil { found = true }
            }
            return found
        }
        for n in 1...50 {
            feed.history.append([message(n)])
            let arrived = await settle(host.view) {
                guard let rect = lastBubble(n) else { return false }
                if !n.isMultiple(of: 2) {
                    guard let cell = table.visibleCells.last as? ChatBubbleCell, hasAttachment(cell.messageLabel) else { return false }
                }
                return rect.maxY <= restingBottom + 1 && (!full || abs(rect.maxY - restingBottom) <= 1)
            }
            guard arrived, let rect = lastBubble(n), let cell = table.visibleCells.last as? ChatBubbleCell else {
                print("missing or misplaced row \(n), \(String(describing: lastBubble(n)))")
                grows = false
                break
            }
            if rect.maxY < previous - 1 { grows = false }
            previous = rect.maxY
            full = abs(rect.maxY - restingBottom) <= 1
            let label = cell.messageLabel.convert(cell.messageLabel.bounds, to: cell.bubbleView)
            padded = padded && label.minY >= 7.5 && cell.bubbleView.bounds.height - label.maxY >= 7.5
            if hasAttachment(cell.messageLabel) { resolvedImages += 1 }
            if n == 8 {
                print("8 rows, last bubble y=\(rect.maxY), gap=\(window.bounds.maxY - rect.maxY)")
                let first = table.cellForRow(at: .init(row: 0, section: 0)) as? ChatBubbleCell
                grows = grows && first.map { $0.bubbleView.convert($0.bubbleView.bounds, to: window).minY == top + 16 } == true
            }
        }
        check(grows && full, "1...50, top growth and latest follows safe edge")
        check(padded && resolvedImages == 25, "paragraph and attachment inside padding")

        coordinator.scrollViewWillBeginDragging(table)
        table.contentOffset.y = -table.contentInset.top
        coordinator.scrollViewDidEndDragging(table, willDecelerate: false)
        feed.history.append((51...55).map(message))
        check(await settle(host.view) {
            guard feed.showJump, table.numberOfRows(inSection: 0) == 50, let last = table.visibleCells.last else { return false }
            return last.convert(last.bounds, to: window).maxY >= window.bounds.maxY
        }, "history reaches the window edge without consuming arrivals")
        feed.jump = true
        check(await settle(host.view) { !feed.showJump && abs((lastBubble(55)?.maxY ?? 0) - restingBottom) <= 1 },
              "jump applies buffered rows")

        feed.history.removeAll()
        check(await settle(host.view) { table.numberOfRows(inSection: 0) == 0 }, "clear")
        host.view.frame.size.height = 160
        host.view.layoutIfNeeded()
        feed.history.append((1...8).map(message))
        guard await settle(host.view, until: { table.bounds.height == 160 && lastBubble(8) != nil }) else {
            check(false, "short viewport")
            return
        }
        coordinator.scrollViewWillBeginDragging(table)
        table.contentOffset.y = -table.contentInset.top
        coordinator.scrollViewDidEndDragging(table, willDecelerate: false)
        feed.history.append((9...30).map(message))
        // Deliver the snapshot before resizing, even if SwiftUI coalesces both updates.
        coordinator.update(messages: feed.history, safeBottom: safe, tableView: table)
        check(await settle(host.view) { feed.showJump && table.numberOfRows(inSection: 0) == 8 }, "paused at eight")
        host.view.frame = viewport
        check(await settle(host.view) { !feed.showJump && abs((lastBubble(30)?.maxY ?? 0) - restingBottom) <= 1 },
              "resize restores pending messages without another drag")
    }
}
