//
//  OpenSourceListView.swift
//  SimpleLiveTVOS
//
//  Created by pc on 2024/3/6.
//

import SwiftUI
import AngelLiveCore
import AngelLiveDependencies
import SharedAssets

struct OpenSourceListView: View {
    var usesFullUI = false

    var body: some View {
        if usesFullUI {
            TVFullUILicenseList()
        } else {
            LegacyLicenseList()
        }
    }
}

private struct TVFullUILicenseList: View {
    @State private var path: [Int] = []
    @State private var packages: AcknowList?
    @State private var loadFailed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack(path: $path) {
            listContent
                .navigationTitle("开源许可")
        }
        .task {
            guard packages == nil else { return }
            do {
                packages = try await OpenSourceAcknowledgementsLoader.load(bundle: .main)
            } catch {
                guard !Task.isCancelled else { return }
                loadFailed = true
            }
        }
        .tvFullUIBackCommand {
            if path.isEmpty {
                dismiss()
            } else {
                path.removeLast()
            }
        }
    }

    @ViewBuilder
    private var listContent: some View {
        if let packages {
            if packages.acknowledgements.isEmpty {
                FullUIEmptyStateView(icon: .fileText, tone: .neutral, surface: .page, title: "暂无开源许可") {
                    Button("返回") { dismiss() }
                }
            } else {
                // 许可清单在本次展示期间不变。按条目路由，避免同名组件共用焦点。
                List(packages.acknowledgements.indices, id: \.self) { index in
                    NavigationLink(value: index) {
                        Text(verbatim: packages.acknowledgements[index].title)
                    }
                }
                .navigationDestination(for: Int.self) { index in
                    TVLicenseDetail(acknowledgement: packages.acknowledgements[index])
                }
            }
        } else if loadFailed {
            FullUIEmptyStateView(icon: .fileText, tone: .warning, surface: .page, title: "无法读取开源许可") {
                Button("返回") { dismiss() }
            }
        } else {
            ProgressView("正在读取开源许可…")
        }
    }
}

private struct LegacyLicenseList: View {
    @State var acknowList: AcknowList = {
        let url = Bundle.main.url(forResource: "Package", withExtension: "resolved")
        let data = try? Data(contentsOf: url!)
        let acknowList = try? AcknowPackageDecoder().decode(from: data!)
        return acknowList!
    }()

    var body: some View {
        VStack {
            AcknowListSwiftUIView(acknowList: acknowList)
        }
    }
}

private struct TVLicenseDetail: View {
    let acknowledgement: Acknow
    @Environment(\.dismiss) private var dismiss
    @State private var licenseText: String?
    @State private var loadFailed = false
    @State private var request: URLSessionDataTask?
    @State private var generation = UUID()

    private var repository: URL? {
        acknowledgement.repository.flatMap { GitHubAPI.isGitHubRepository($0) ? $0 : nil }
    }

    var body: some View {
        Group {
            if let text = acknowledgement.text ?? licenseText {
                TVLicenseTextView(text: text)
            } else if repository == nil {
                FullUIEmptyStateView(icon: .fileText, tone: .neutral, surface: .page, title: "此组件未提供许可正文。") {
                    Button("返回") { dismiss() }
                }
            } else if loadFailed {
                FullUIEmptyStateView(icon: .fileText, tone: .warning, surface: .page, title: "许可正文加载失败") {
                    Button("重试", action: loadLicense)
                }
            } else {
                ProgressView("正在加载许可正文…")
            }
        }
        .navigationTitle(acknowledgement.title)
        .onAppear(perform: loadLicense)
        .onDisappear {
            generation = UUID()
            request?.cancel()
            request = nil
        }
    }

    private func loadLicense() {
        guard acknowledgement.text == nil, licenseText == nil, request == nil, let repository else { return }
        loadFailed = false
        let currentGeneration = generation
        request = GitHubAPI.getLicense(for: repository) { result in
            // AcknowList delivers this completion on the main queue.
            MainActor.assumeIsolated {
                guard generation == currentGeneration else { return }
                request = nil
                switch result {
                case .success(let text): licenseText = text
                case .failure: loadFailed = true
                }
            }
        }
    }
}

private struct TVLicenseTextView: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.backgroundColor = .clear
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.isSelectable = true
        view.isUserInteractionEnabled = true
        view.panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.text != text { view.text = text }
    }
}

#Preview {
    OpenSourceListView()
}
