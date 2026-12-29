#if DEBUG
import AngelLiveCore
import SwiftUI
import UIKit

/// Uses the real room layout, media surface, message batching, and attachment renderer.
struct PortraitLiveChatDemo: View {
    let room: LiveModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: RoomInfoViewModel?
    @State private var failed = false

    var body: some View {
        if let model {
            DetailPlayerView(viewModel: model)
                .task(id: scenePhase) {
                    guard scenePhase == .active, ProcessInfo.processInfo.arguments.contains("-AngelLiveChatUpdates") else { return }
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                        let number = model.danmuMessages.endIndex + 1
                        model.addDanmuMessage(text: "🌊 第 \(number) 次浪花", userName: "观众")
                    }
                }
        } else if failed {
            Text("无法载入本地演示")
        } else {
            ProgressView("正在准备本地演示")
                .task {
                    do {
                        let media = try await VodDemoMedia.shared.prepare()
                        try Task.checkCancellation()
                        let sample = media.directory.appendingPathComponent("sample.mp4")
                        let roomModel = RoomInfoViewModel(chatDemoRoom: room, sample: sample)
                        seed(roomModel)
                        model = roomModel
                    } catch is CancellationError {
                        return
                    } catch {
                        failed = true
                    }
                }
        }
    }

    private func seed(_ model: RoomInfoViewModel) {
        let texts = [
            "风声很轻", "海边的傍晚 🌅", "这里的栈道一直通往远处的灯塔，沿途能看见停在岸边的小船。下次也想在落日之前慢慢走一遍。",
            "听见浪声了", "👋", "从码头走过来大概要多久？", "天空开始变色了", "晚霞真好看 ✨",
            "慢慢走大概一刻钟", "这条路晚上有灯吗？", "有的，沿岸都亮着", "海鸟飞过去了 🕊️",
            "今天的云像棉花", "好安静", "等一等灯塔亮起来吧", "上次来的时候刚好落潮\n还在沙滩上看见了小螃蟹 🦀",
            "🌊", "想听一会儿海风", "刚刚还在下小雨，现在云散了，水面上能看到一整片橘红色的倒影。",
            "好漂亮", "路灯亮啦", "🌙 第一颗星星也出来了", "明天还来吗？", "一起看日落 ✨"
        ]
        let count = ProcessInfo.processInfo.arguments.contains("-AngelLiveChatSparse") ? 8 : texts.count
        let badge = Self.badge
        for (index, text) in texts.prefix(count).enumerated() {
            let segments: [DanmakuDisplaySegment] = if let badge, index.isMultiple(of: 3) {
                [.image(badge), .text(" " + text)]
            } else {
                [.text(text)]
            }
            let name = index == 15 ? "沿着海岸散步的旅行者" : "观众 \(index + 1)"
            model.addDanmuMessage(text: text, userName: name, segments: segments)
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
