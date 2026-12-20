//
//  ConsoleEntryDetailView.swift
//  AngelLiveCore
//
//  控制台日志条目详情。跨端复用,通过 ConsolePasteboard 屏蔽剪贴板差异。
//

import SwiftUI

@available(iOS 17.0, macOS 14.0, tvOS 17.0, *)
struct ConsoleEntryDetailView: View {
    let entry: PluginConsoleEntry
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("基本信息") {
                    row("插件", entry.tag)
                    row("方法", entry.method)
                    row("时间", consoleTimeFormatter.string(from: entry.timestamp))
                    if let duration = entry.duration {
                        row("耗时", String(format: "%.1fms", duration * 1000))
                    }
                    HStack {
                        Text("状态")
                            .foregroundStyle(.secondary)
                        Spacer()
                        statusLabel
                    }
                }

                if let body = entry.requestBody, !body.isEmpty, body != "{}" {
                    Section("调用参数") {
                        ConsoleBodyText(id: entry.id, original: body)
                            .font(.system(.caption, design: .monospaced))
                    }
                }

                if let response = entry.responseBody {
                    Section("返回数据") {
                        ConsoleBodyText(id: entry.id, original: response, lineLimit: 50)
                            .font(.system(.caption, design: .monospaced))
                    }
                }

                if let error = entry.errorMessage {
                    Section("错误信息") {
                        Text(error)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.red)
                            .consoleSelectableText()
                    }
                }

                ForEach(Array(entry.httpRecords.enumerated()), id: \.element.id) { index, record in
                    httpRecordSection(record, index: index)
                }
            }
            .navigationTitle("\(entry.tag).\(entry.method)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private func httpRecordSection(_ record: PluginConsoleHTTPRecord, index: Int) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(record.method)
                        .font(.system(.caption2, design: .monospaced))
                        .fontWeight(.bold)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(.blue.opacity(0.8), in: Capsule())

                    if let code = record.statusCode {
                        Text("\(code)")
                            .font(.system(.caption2, design: .monospaced))
                            .fontWeight(.bold)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(httpStatusColor(code).opacity(0.8), in: Capsule())
                    }

                    if let duration = record.duration {
                        Text(String(format: "%.0fms", duration * 1000))
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                }

                Text(record.url)
                    .font(.system(.caption, design: .monospaced))
                    .consoleSelectableText()
                    .lineLimit(3)
            }

            ConsoleDisclosure("请求头") {
                ForEach(record.headers.sorted(by: { $0.key < $1.key }), id: \.key) { key, value in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(key)
                            .font(.system(.caption2, design: .monospaced))
                            .fontWeight(.semibold)
                            .foregroundStyle(.secondary)
                        Text(value)
                            .font(.system(.caption2, design: .monospaced))
                            .consoleSelectableText()
                            .lineLimit(2)
                    }
                }
            }

            if let body = record.body, !body.isEmpty {
                ConsoleDisclosure("请求体") {
                    ConsoleBodyText(id: record.id, original: body)
                        .font(.system(.caption2, design: .monospaced))
                }
            }

            if let respHeaders = record.responseHeaders, !respHeaders.isEmpty {
                ConsoleDisclosure("响应头") {
                    ForEach(respHeaders.sorted(by: { $0.key < $1.key }), id: \.key) { key, value in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(key)
                                .font(.system(.caption2, design: .monospaced))
                                .fontWeight(.semibold)
                                .foregroundStyle(.secondary)
                            Text(value)
                                .font(.system(.caption2, design: .monospaced))
                                .consoleSelectableText()
                                .lineLimit(2)
                        }
                    }
                }
            }

            if let respBody = record.responseBody {
                ConsoleDisclosure("响应体") {
                    ConsoleBodyText(id: record.id, original: respBody, lineLimit: 30)
                        .font(.system(.caption2, design: .monospaced))
                }
            }

            if let error = record.error {
                Text(error)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.red)
            }

            if ConsolePasteboard.isAvailable {
                ConsoleCurlButton(record: record)
            }
        } header: {
            Text("HTTP 请求 #\(index + 1)")
        }
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch entry.status {
        case .loading:
            Label("加载中", systemImage: "clock")
                .font(.caption)
                .foregroundStyle(.orange)
        case .success:
            Label("成功", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        case .error:
            Label("失败", systemImage: "xmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.red)
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.system(.subheadline, design: .monospaced))
        }
    }

    private func httpStatusColor(_ code: Int) -> Color {
        switch code {
        case 200..<300: .green
        case 300..<400: .orange
        default: .red
        }
    }
}

struct ConsoleBodyPreview: Sendable {
    static let byteLimit = 64 * 1_024
    let text: String
    let isTruncated: Bool

    @concurrent
    static func make(_ raw: String) async -> Self {
        // Don't build an unbounded JSON tree just to show its first few lines.
        let value = raw.utf8.count > byteLimit ? raw : prettyJSON(raw)
        guard value.utf8.count > byteLimit else { return Self(text: value, isTruncated: false) }
        let prefix = SupportDiagnosticSanitizer.characterPrefix(of: value, maxBytes: byteLimit)
        return Self(text: String(prefix), isTruncated: true)
    }

    private static func prettyJSON(_ raw: String) -> String {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: pretty, encoding: .utf8) else {
            return raw
        }
        return str
    }
}

private struct ConsoleBodyText: View {
    // Retention may shorten an already-completed entry without changing its ID.
    private struct PreviewID: Equatable {
        let id: UUID
        let byteCount: Int
    }

    let id: UUID
    let original: String
    var lineLimit: Int?
    @State private var preview: ConsoleBodyPreview?

    var body: some View {
        Group {
            if let preview {
                let text = Text(verbatim: preview.text)
                    .consoleSelectableText()
                    .lineLimit(lineLimit)
                if preview.isTruncated {
                    VStack(alignment: .leading, spacing: 4) {
                        text
                        #if os(tvOS)
                        Text("仅显示部分内容，预览已截断。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        #else
                        Button("预览已截断，复制完整原文") { ConsolePasteboard.copy(original) }
                            .font(.caption2)
                            .buttonStyle(.borderless)
                        #endif
                    }
                } else {
                    text
                        #if !os(tvOS)
                        .contextMenu {
                            Button("复制完整原文") { ConsolePasteboard.copy(original) }
                        }
                        #endif
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: PreviewID(id: id, byteCount: original.utf8.count)) {
            preview = nil
            let result = await ConsoleBodyPreview.make(original)
            guard !Task.isCancelled else { return }
            preview = result
        }
    }
}

private struct ConsoleCurlButton: View {
    let record: PluginConsoleHTTPRecord
    @State private var copyRequest: UUID?
    @State private var isCopied = false

    var body: some View {
        Button {
            copyRequest = UUID()
        } label: {
            HStack {
                Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                Text(isCopied ? "已复制" : "复制 cURL")
            }
            .font(.system(.caption))
            .foregroundStyle(isCopied ? .green : .accentColor)
            .frame(maxWidth: .infinity)
        }
        .task(id: copyRequest) {
            guard copyRequest != nil else { return }
            let command = await ConsoleBodyPreview.buildCurl(for: record)
            guard !Task.isCancelled else { return }
            ConsolePasteboard.copy(command)
            isCopied = true
            try? await Task.sleep(for: .milliseconds(1_500))
            guard !Task.isCancelled else { return }
            isCopied = false
            copyRequest = nil
        }
        .onDisappear {
            copyRequest = nil
            isCopied = false
        }
    }
}

extension ConsoleBodyPreview {
    @concurrent
    static func buildCurl(for record: PluginConsoleHTTPRecord) async -> String {
        let escaped = { (s: String) in s.replacingOccurrences(of: "'", with: "'\\''") }
        var parts = ["curl -X \(record.method) '\(escaped(record.url))'"]

        for (key, value) in record.headers.sorted(by: { $0.key < $1.key }) {
            parts.append("  -H '\(key): \(escaped(value))'")
        }

        if let body = record.body, !body.isEmpty {
            parts.append("  -d '\(escaped(body))'")
        }

        return parts.joined(separator: " \\\n")
    }
}
