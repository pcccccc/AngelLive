#if DEBUG
import AngelLiveCore
import SwiftUI

/// The test bootstrap owns the stores. No screen starts loading before its plugins, artwork and favorites are ready.
public struct PosterDemoRoot<Content: View>: View {
    private let context: UITestHistoryContext
    private let content: (PosterDemoPage) -> Content
    @State private var ready = false
    @State private var failure: String?

    public init(context: UITestHistoryContext, @ViewBuilder content: @escaping (PosterDemoPage) -> Content) {
        self.context = context
        self.content = content
    }

    public var body: some View {
        Group {
            if let failure {
                Text(failure)
            } else if ready, let page = PosterDemoPage.current {
                content(page)
            } else {
                ProgressView("正在准备本地演示")
                    .task {
                        do {
                            try await context.preparePosters()
                            ready = true
                        } catch {
                            failure = "无法载入本地演示 · \(error.localizedDescription)"
                        }
                    }
            }
        }
        .environment(context.pluginAvailability)
        .environment(context.history)
        .environment(context.favorite)
    }
}
#endif
