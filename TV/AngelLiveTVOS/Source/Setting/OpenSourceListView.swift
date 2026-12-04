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
                .navigationTitle("开源许可")
        } else {
            LegacyLicenseList()
        }
    }
}

private struct TVFullUILicenseList: View {
    @State private var packages = AcknowParser.defaultPackages()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let packages {
            if packages.acknowledgements.isEmpty {
                FullUIEmptyStateView(icon: .fileText, tone: .neutral, surface: .page, title: "暂无开源许可") {
                    Button("返回") { dismiss() }
                }
            } else {
                List(packages.acknowledgements) { acknowledgement in
                    NavigationLink {
                        TVLicenseDetail(acknowledgement: acknowledgement)
                    } label: {
                        Text(verbatim: acknowledgement.title)
                    }
                }
            }
        } else {
            FullUIEmptyStateView(icon: .fileText, tone: .warning, surface: .page, title: "无法读取开源许可") {
                Button("返回") { dismiss() }
            }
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
        .tvFullUIBackCommand { dismiss() }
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
