#if DEBUG
import AngelLiveCore
import SwiftUI
import UIKit

/// Prepare the isolated launch before ContentView chooses its initial tab.
struct PortraitLiveChatDemo: View {
    @State private var welcomeManager = WelcomeManager()
    @State private var ready = false
    @State private var failed = false
    private(set) static var sample: URL?

    var body: some View {
        if ready {
            ContentView()
                .environment(welcomeManager)
        } else if failed {
            Text("无法载入本地演示")
        } else {
            ProgressView("正在准备本地演示")
                .task {
                    do {
                        let media = try await VodDemoMedia.shared.prepare()
                        try Task.checkCancellation()
                        Self.sample = media.directory.appendingPathComponent("sample.mp4")
                        UserDefaults.shared.set(HomePagePreference.favorites.rawValue, forKey: HomePagePreference.storageKey)
                        GeneralSettingModel().roomEntryAnimation =
                            ProcessInfo.processInfo.arguments.contains("-AngelLiveChatPush") ? .push : .zoom
                        // Keep the user's first-launch preference untouched.
                        welcomeManager.showWelcome = false
                        ready = true
                    } catch is CancellationError {
                        return
                    } catch {
                        failed = true
                    }
                }
        }
    }

    /// Start only once the list is mounted. Deliver through the same callback and
    /// 120 ms batching path as a live connection, including the flying overlay.
    static func stream(into model: RoomInfoViewModel) async {
        let texts = [
            "风声很轻", "海边的傍晚 🌅", "这里的栈道一直通往远处的灯塔，沿途能看见停在岸边的小船。下次也想在落日之前慢慢走一遍。",
            "听见浪声了", "👋", "从码头走过来大概要多久？", "天空开始变色了", "晚霞真好看 ✨",
            "慢慢走大概一刻钟", "这条路晚上有灯吗？", "有的，沿岸都亮着", "海鸟飞过去了 🕊️",
            "今天的云像棉花", "好安静", "等一等灯塔亮起来吧", "上次来的时候刚好落潮\n还在沙滩上看见了小螃蟹 🦀",
            "🌊", "想听一会儿海风", "刚刚还在下小雨，现在云散了，水面上能看到一整片橘红色的倒影。",
            "好漂亮", "路灯亮啦", "🌙 第一颗星星也出来了", "明天还来吗？", "一起看日落 ✨"
        ]
        let arguments = ProcessInfo.processInfo.arguments
        let count = arguments.contains("-AngelLiveChatSparse") ? 8 : 50
        let continuous = arguments.contains("-AngelLiveChatUpdates")
        let badge = Self.badge
        var index = model.danmuMessages.endIndex
        while index < count || continuous {
            do { try await Task.sleep(for: index < count ? .milliseconds(400) : .seconds(2)) }
            catch { return }
            guard !Task.isCancelled, model.currentRoom == PosterDemoPage.portraitLiveChat.room else { return }
            let text = texts[index % texts.count]
            let segments: [DanmakuDisplaySegment] = if let badge, index.isMultiple(of: 3) {
                [.image(badge), .text(" " + text)]
            } else {
                [.text(text)]
            }
            let name = index == 15 ? "沿着海岸散步的旅行者" : "观众 \(index + 1)"
            model.webSocketDidReceiveMessage(.init(text: text, nickname: name, color: 0xFFFFFF, segments: segments))
            index += 1
        }
    }

    // In-memory fixture only. No external image server or installed plugin is required.
    private static var badge: DanmakuDisplayImage? {
        let size = CGSize(width: 32, height: 32)
        let data = UIGraphicsImageRenderer(size: size).pngData { _ in
            UIImage(systemName: "checkmark.seal.fill")?
                .withTintColor(.systemOrange, renderingMode: .alwaysOriginal)
                .draw(in: CGRect(origin: .zero, size: size))
        }
        guard let url = URL(string: "data:image/png;base64," + data.base64EncodedString()) else { return nil }
        return .init(url: url, pixelSize: size, altText: "🏅")
    }
}
#endif
