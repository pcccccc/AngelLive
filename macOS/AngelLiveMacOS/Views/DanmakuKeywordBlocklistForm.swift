import SwiftUI
import AngelLiveCore

struct DanmakuKeywordBlocklistForm: View {
    @Bindable var settings: DanmuSettingModel
    @Environment(\.usesFullUI) private var usesFullUI
    @State private var draft = ""

    var body: some View {
        if usesFullUI {
            let keywords = settings.blockedKeywords
            form { keywords }
        } else {
            form { settings.blockedKeywords }
        }
    }

    private func form(keywords: @escaping () -> [String]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                TextField("输入要屏蔽的关键词", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addKeyword)

                Button(action: addKeyword) {
                    Label("添加", systemImage: "plus")
                }
                .buttonStyle(.bordered)
                .disabled(!canAddKeyword(in: keywords()))
            }

            if keywords().isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "text.magnifyingglass")
                        .foregroundStyle(.tertiary)
                    Text("尚未添加关键词")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            } else {
                VStack(spacing: 0) {
                    ForEach(keywords().indices, id: \.self) { index in
                        let keyword = keywords()[index]
                        HStack(spacing: 10) {
                            Image(systemName: "nosign")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.red)

                            Text(keyword)
                                .lineLimit(1)

                            Spacer()

                            Button {
                                settings.removeBlockedKeyword(keyword)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("删除关键词 \(keyword)")
                            .accessibilityLabel("删除关键词 \(keyword)")
                        }
                        .padding(.horizontal, 10)
                        .frame(minHeight: 34)

                        if index < keywords().count - 1 {
                            Divider()
                                .padding(.leading, 30)
                        }
                    }
                }
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(.vertical, 4)
    }

    private var normalizedDraft: String? {
        DanmuSettingModel.normalizedBlockedKeywords([draft]).first
    }

    private func canAddKeyword(in keywords: [String]) -> Bool {
        guard let normalizedDraft else { return false }
        return !keywords.contains {
            $0.compare(normalizedDraft, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame
        }
    }

    private func addKeyword() {
        guard let normalizedDraft, canAddKeyword(in: settings.blockedKeywords) else { return }
        settings.addBlockedKeyword(normalizedDraft)
        draft = ""
    }
}
