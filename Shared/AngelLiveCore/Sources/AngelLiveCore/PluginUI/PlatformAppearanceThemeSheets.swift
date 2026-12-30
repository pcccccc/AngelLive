#if !os(tvOS)
import Foundation
import Observation
import SwiftUI
import SharedAssets
import UniformTypeIdentifiers

// MARK: - Presentation

@MainActor
@Observable
public final class PlatformAppearanceThemeFlow {
    fileprivate enum Sheet: Identifiable {
        case export
        case preview(PlatformAppearanceThemePackage)

        var id: String {
            switch self {
            case .export: "export"
            case .preview: "preview"
            }
        }
    }

    fileprivate var sheet: Sheet?
    fileprivate var isPickingFile = false
    fileprivate var pendingFile: URL?
    fileprivate var errorMessage: String?
    fileprivate private(set) var isRestoring = false
    fileprivate private(set) var importSuccessCount = 0
    private var undo: ThemeChange?
    @ObservationIgnored private var undoTimer: Task<Void, Never>?

    public init() {}

    private var canPresent: Bool { sheet == nil && !isPickingFile && !isRestoring }

    public func presentExport() {
        guard canPresent else { return }
        pendingFile = nil
        sheet = .export
    }

    public func chooseImport() {
        guard canPresent else { return }
        pendingFile = nil
        isPickingFile = true
    }

    public func open(_ url: URL) {
        guard canPresent else { return }
        pendingFile = url
    }

    fileprivate func load(_ url: URL) async {
        do {
            let package = try await Self.readPackage(from: url)
            guard !Task.isCancelled, pendingFile == url else { return }
            pendingFile = nil
            sheet = .preview(package)
        } catch {
            guard !Task.isCancelled, pendingFile == url else { return }
            pendingFile = nil
            errorMessage = themeErrorMessage(error)
        }
    }

    @concurrent
    nonisolated private static func readPackage(from url: URL) async throws -> PlatformAppearanceThemePackage {
        try Task.checkCancellation()
        // The installed catalog can still change between opening a file and displaying its preview.
        return try PlatformAppearanceThemeArchive.readPackage(from: url)
    }

    fileprivate func didApply(using store: PlatformAppearanceStore) {
        sheet = nil
        undo = ThemeChange(store)
        importSuccessCount += 1
        undoTimer?.cancel()
        undoTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.undo = nil
        }
    }

    fileprivate func clearPresentation() {
        pendingFile = nil
        isPickingFile = false
        sheet = nil
        errorMessage = nil
        undoTimer?.cancel()
        undo = nil
    }

    fileprivate func canUndo(using store: PlatformAppearanceStore) -> Bool {
        undo != nil && store.hasPreImportBackup && undo == ThemeChange(store)
    }

    public func restore(using store: PlatformAppearanceStore) {
        guard canPresent else { return }
        pendingFile = nil
        undoTimer?.cancel()
        undo = nil
        isRestoring = true
        let change = ThemeChange(store)
        Task {
            defer { isRestoring = false }
            do {
                guard change == ThemeChange(store) else { throw PlatformAppearanceStorageError.unresolvedConflict }
                let restored = try await store.restorePreImportBackup()
                if !restored {
                    errorMessage = "没有可恢复的导入前外观。"
                }
            } catch {
                errorMessage = themeErrorMessage(error)
            }
        }
    }

    // Every import advances globalUpdatedAt, including one from a different window.
    private struct ThemeChange: Equatable {
        let storeID: ObjectIdentifier
        let profileRevision: Int
        let updatedAt: Date

        @MainActor init(_ store: PlatformAppearanceStore) {
            storeID = ObjectIdentifier(store)
            profileRevision = store.profileRevision
            updatedAt = store.snapshot.globalUpdatedAt
        }
    }
}

public extension View {
    @MainActor
    func platformAppearanceThemes(
        _ flow: PlatformAppearanceThemeFlow,
        platforms: [Platformdescription],
        idiom: PlatformDeviceIdiom,
        defaultBackground: Image,
        catalogRevision: UInt,
        referenceGridWidth: CGFloat,
        gridSpacing: CGFloat,
        gridPadding: CGFloat,
        bottomOverlayPadding: CGFloat = 8,
        isEnabled: Bool = true
    ) -> some View {
        modifier(ThemePresentation(flow: flow, grid: ThemeGrid(
            platforms: platforms, idiom: idiom, defaultBackground: defaultBackground,
            catalogRevision: catalogRevision, referenceGridWidth: referenceGridWidth,
            gridSpacing: gridSpacing, gridPadding: gridPadding
        ), bottomOverlayPadding: bottomOverlayPadding, isEnabled: isEnabled))
    }
}

private struct ThemePresentation: ViewModifier {
    @Bindable var flow: PlatformAppearanceThemeFlow
    let grid: ThemeGrid
    let bottomOverlayPadding: CGFloat
    let isEnabled: Bool
    @Environment(\.platformAppearanceLibrary) private var library
    @Environment(\.displayScale) private var displayScale
    private var store: PlatformAppearanceStore { library?.store ?? .shared }

    func body(content: Content) -> some View {
        presentation(content)
            .onChange(of: isEnabled) { _, enabled in
                if !enabled { flow.clearPresentation() }
            }
    }

    @ViewBuilder
    private func presentation(_ content: Content) -> some View {
        if isEnabled {
            content
                .onDisappear { flow.pendingFile = nil }
                .fileImporter(
                    isPresented: $flow.isPickingFile,
                    allowedContentTypes: [PlatformAppearanceThemeArchive.contentType]
                ) { result in
                    flow.isPickingFile = false
                    switch result {
                    case .success(let url): flow.open(url)
                    case .failure(let error): flow.errorMessage = themeErrorMessage(error)
                    }
                }
                .task(id: flow.pendingFile) {
                    if let url = flow.pendingFile { await flow.load(url) }
                }
                .sheet(item: $flow.sheet) { sheet in
                    switch sheet {
                    case .export:
                        PlatformAppearanceThemeExportSheet(grid: grid)
                    case .preview(let package):
                        PlatformAppearanceThemeImportSheet(package: package, grid: grid) {
                            flow.didApply(using: store)
                        }
                    }
                }
                .themeAlert("外观主题", message: $flow.errorMessage)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if flow.pendingFile != nil || flow.isRestoring {
                        let capsule = Capsule(style: .continuous)
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text(flow.isRestoring ? "正在恢复外观…" : "正在读取主题…")
                                .font(.subheadline)
                        }
                        .accessibilityElement(children: .combine)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.regularMaterial, in: capsule)
                        .overlay { capsule.strokeBorder(.primary.opacity(0.10), lineWidth: 1 / max(displayScale, 1)) }
                        .padding(.bottom, bottomOverlayPadding)
                    } else if flow.importSuccessCount > 0, flow.canUndo(using: store) {
                        PlatformAppearanceUndoBanner {
                            if flow.canUndo(using: store) { flow.restore(using: store) }
                        }
                        .padding(.bottom, bottomOverlayPadding)
                    }
                }
                #if os(iOS)
                .sensoryFeedback(.success, trigger: flow.importSuccessCount)
                #endif
        } else {
            content
        }
    }
}

private struct ThemeGrid {
    let platforms: [Platformdescription]
    let idiom: PlatformDeviceIdiom
    let defaultBackground: Image
    let catalogRevision: UInt
    let referenceGridWidth: CGFloat
    let gridSpacing: CGFloat
    let gridPadding: CGFloat

    @MainActor
    func preview(snapshotOverride: PlatformAppearanceSnapshot? = nil) -> some View {
        PlatformAppearanceGridPreviewStage(
            platforms: platforms, snapshotOverride: snapshotOverride, idiom: idiom,
            defaultBackground: defaultBackground, catalogRevision: catalogRevision,
            referenceGridWidth: referenceGridWidth, gridSpacing: gridSpacing, gridPadding: gridPadding
        )
        #if os(iOS)
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        #endif
        .listRowBackground(Color.clear)
    }
}

private struct ThemeSheetForm<Rows: View, Actions: View>: View {
    let title: LocalizedStringKey
    let closeTitle: LocalizedStringKey
    var isBusy = false
    @ViewBuilder var rows: Rows
    @ViewBuilder var actions: Actions
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            form
                .disabled(isBusy)
                .navigationTitle(title)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(closeTitle) { dismiss() }
                            .disabled(isBusy)
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    actions
                        .controlSize(.large)
                        .padding()
                        .background(.bar)
                }
        }
        .tint(.accentColor)
        .interactiveDismissDisabled(isBusy)
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 580, minHeight: 460, idealHeight: 580)
        #endif
    }

    private var form: some View {
        #if os(iOS)
        List { rows }
            .listStyle(.insetGrouped)
            .environment(\.defaultMinListRowHeight, 44)
            .scrollDismissesKeyboard(.interactively)
        #else
        Form { rows }
            .formStyle(.grouped)
            .toggleStyle(.switch)
        #endif
    }
}

private func themeErrorMessage(_ error: Error) -> String {
    switch error {
    case PlatformAppearanceStorageError.accountChanged: "账号已切换，请重新确认当前外观。"
    case PlatformAppearanceStorageError.unresolvedConflict: "外观设置已发生变化，请重试。"
    default: error.localizedDescription
    }
}

private func isPresented<Value: Sendable>(_ item: Binding<Value?>) -> Binding<Bool> {
    Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
}

private extension View {
    func themeAlert(_ title: LocalizedStringKey, message: Binding<String?>) -> some View {
        alert(title, isPresented: isPresented(message)) {
            Button("好", role: .cancel) {}
        } message: {
            Text(verbatim: message.wrappedValue ?? "")
        }
    }
}

// MARK: - Export

private struct ThemeDocument: FileDocument {
    static var readableContentTypes: [UTType] { [PlatformAppearanceThemeArchive.contentType] }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private struct ThemeExportRequest: Equatable, Sendable {
    static let defaultName = "配置页外观主题"
    let name: String
    let author: String
    let snapshot: PlatformAppearanceSnapshot
    let profileRevision: Int
    let assetsRevision: Int
    let retry: Int

    var effectiveName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? Self.defaultName : String(trimmed.prefix(60))
    }

    private var filename: String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        let cleaned = effectiveName.components(separatedBy: forbidden).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var stem = ""
        for character in cleaned {
            guard stem.utf8.count + character.utf8.count <= 200 else { break }
            stem.append(character)
        }
        return stem.isEmpty ? Self.defaultName : stem
    }

    @concurrent
    func prepare(assets: PlatformAppearanceAssetCache) async throws -> PreparedTheme {
        let data = try await PlatformAppearanceThemeArchive.exportData(
            from: snapshot, name: effectiveName, author: author, assets: assets
        )
        try Task.checkCancellation()
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "AngelLiveThemeExport", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let url = directory.appending(component: filename)
            .appendingPathExtension(PlatformAppearanceThemeArchive.fileExtension)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            try data.write(to: url, options: .atomic)
            return PreparedTheme(request: self, url: url, document: ThemeDocument(data: data))
        } catch {
            removeTemporaryThemeDirectory(directory)
            throw error
        }
    }
}

private func removeTemporaryThemeDirectory(_ directory: URL) {
    Task.detached(priority: .utility) {
        try? FileManager.default.removeItem(at: directory)
    }
}

private struct PreparedTheme: Sendable {
    let request: ThemeExportRequest
    let url: URL
    let document: ThemeDocument

    func remove() {
        removeTemporaryThemeDirectory(url.deletingLastPathComponent())
    }
}

private struct PlatformAppearanceThemeExportSheet: View {
    let grid: ThemeGrid
    @Environment(\.platformAppearanceLibrary) private var library
    @State private var name = ThemeExportRequest.defaultName
    @State private var author = ""
    @State private var prepared: PreparedTheme?
    @State private var fileToSave: PreparedTheme?
    @State private var errorMessage: String?
    @State private var preparationFailed = false
    @State private var retry = 0
    private var store: PlatformAppearanceStore { library?.store ?? .shared }

    private var request: ThemeExportRequest {
        ThemeExportRequest(name: name, author: author, snapshot: store.snapshot,
                           profileRevision: store.profileRevision, assetsRevision: store.assetsRevision, retry: retry)
    }

    var body: some View {
        let input = request
        let file = prepared?.request == input ? prepared : nil
        ThemeSheetForm(title: "导出外观主题", closeTitle: "关闭") {
            Section { grid.preview() }
            Section {
                TextField("主题名称", text: $name)
                TextField("作者署名（可留空）", text: $author)
            } header: {
                Text("主题信息（可选）")
            } footer: {
                Text("导出文件将自动隐藏个人自定义播放列表与账号信息，仅包含配置页卡片外观与布局。")
            }
        } actions: {
            VStack {
                Group {
                    if let file {
                        ShareLink(item: file.url, preview: SharePreview(input.effectiveName)) {
                            Label("分享主题", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                    } else if preparationFailed {
                        Button { retry += 1 } label: {
                            Label("重新生成主题", systemImage: "arrow.clockwise")
                                .frame(maxWidth: .infinity)
                        }
                    } else {
                        ProgressView("正在生成主题…").frame(maxWidth: .infinity)
                    }
                }
                #if os(iOS)
                .buttonStyle(AppCTAButtonStyle(.sheetConfirm, hasIcon: true))
                #else
                .buttonStyle(.borderedProminent)
                #endif
                Button("保存到文件…") { fileToSave = file }
                    #if os(iOS)
                    .buttonStyle(AppCTAButtonStyle(.secondaryNeutral))
                    #endif
                    .disabled(file == nil)
            }
        }
        .fileExporter(
            isPresented: isPresented($fileToSave), document: fileToSave?.document,
            contentType: PlatformAppearanceThemeArchive.contentType,
            defaultFilename: fileToSave?.url.deletingPathExtension().lastPathComponent
        ) { result in
            if case .failure(let error) = result { errorMessage = themeErrorMessage(error) }
        }
        .themeAlert("无法导出外观主题", message: $errorMessage)
        .task(id: input) { await prepare(input) }
        .onDisappear {
            prepared?.remove()
            prepared = nil
        }
    }

    private func prepare(_ input: ThemeExportRequest) async {
        preparationFailed = false
        prepared?.remove()
        prepared = nil
        do {
            try await Task.sleep(for: .milliseconds(250))
            await store.ready()
            guard store.isReady else { throw CocoaError(.fileReadCorruptFile) }
            try Task.checkCancellation()
            let result = try await input.prepare(assets: library?.assets ?? .shared)
            guard !Task.isCancelled, input == request else { result.remove(); return }
            prepared = result
        } catch {
            guard !Task.isCancelled, input == request else { return }
            preparationFailed = true
            errorMessage = themeErrorMessage(error)
        }
    }
}

// MARK: - Import

private struct PlatformAppearanceThemeImportSheet: View {
    let package: PlatformAppearanceThemePackage
    let grid: ThemeGrid
    let onApplied: () -> Void
    @Environment(\.platformAppearanceLibrary) private var library
    @State private var keepCurrentOrder = true
    @State private var applyCardOverrides = true
    @State private var previewLibrary: PlatformAppearanceLibrary?
    @State private var displayedOptions: PreviewOptions?
    @State private var application: PreviewOptions?
    @State private var errorMessage: String?
    @State private var previewFailed = false
    @State private var retry = 0
    @State private var directory = FileManager.default.temporaryDirectory
        .appending(path: "AngelLiveThemePreview", directoryHint: .isDirectory)
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    private var store: PlatformAppearanceStore { library?.store ?? .shared }

    private struct PreviewOptions: Equatable {
        let keepCurrentOrder: Bool
        let applyCardOverrides: Bool
        let installedPluginIds: [String]
        let base: PlatformAppearanceSnapshot
        let profileRevision: Int
        let assetsRevision: Int
        let retry: Int
    }

    private var options: PreviewOptions {
        PreviewOptions(
            keepCurrentOrder: keepCurrentOrder, applyCardOverrides: applyCardOverrides,
            installedPluginIds: grid.platforms.map(\.pluginId), base: store.snapshot,
            profileRevision: store.profileRevision, assetsRevision: store.assetsRevision, retry: retry
        )
    }

    var body: some View {
        let input = options
        ThemeSheetForm(title: "导入配置页外观", closeTitle: "取消", isBusy: application != nil) {
            Section {
                if let previewLibrary, displayedOptions?.profileRevision == input.profileRevision {
                    grid.preview(snapshotOverride: previewLibrary.store.snapshot)
                        .environment(\.platformAppearanceLibrary, previewLibrary)
                        .id(displayedOptions?.assetsRevision)
                } else if previewFailed {
                    Button("重新载入预览", systemImage: "arrow.clockwise") { retry += 1 }
                        #if os(iOS)
                        .buttonStyle(AppCTAButtonStyle(.secondaryTinted, size: .compact, hasIcon: true))
                        #endif
                } else {
                    ProgressView("正在载入预览…").frame(maxWidth: .infinity)
                }
            }
            Section("主题概览") {
                LabeledContent("主题名称", value: package.manifest.name)
                if let author = package.manifest.author { LabeledContent("作者", value: author) }
                LabeledContent("全局背景") { Text(package.manifest.snapshot.globalBackground.appearanceTitle) }
                LabeledContent("平台样式匹配") {
                    Text(matchSummaryText)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Section("导入选项") {
                Toggle("保留我当前的平台排列顺序", isOn: $keepCurrentOrder)
                if !package.manifest.snapshot.cardOverrides.isEmpty {
                    Toggle("应用单卡专属样式", isOn: $applyCardOverrides)
                }
            }
        } actions: {
            #if os(iOS)
            Button("应用此外观") { application = input }
                .buttonStyle(AppCTAButtonStyle(.sheetConfirm, isLoading: application != nil))
                .accessibilityLabel(application == nil ? "应用此外观" : "正在应用外观")
                .disabled(application != nil || displayedOptions != input)
            #else
            Button { application = input } label: {
                Group {
                    if application == nil {
                        Text("应用此外观")
                    } else {
                        ProgressView().accessibilityLabel("正在应用外观")
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            #if os(macOS)
            .keyboardShortcut(.defaultAction)
            #endif
            .disabled(application != nil || displayedOptions != input)
            #endif
        }
        .task(id: input) { await loadPreview(input) }
        .task(id: application) {
            if let application { await apply(application) }
        }
        .themeAlert("无法导入外观主题", message: $errorMessage)
        .onDisappear { removeTemporaryThemeDirectory(directory) }
    }

    private var matchSummaryText: LocalizedStringKey {
        let summary = package.previewSummary(installedPluginIds: Set(grid.platforms.map(\.pluginId)))
        if summary.dormantOverrideCount == 0 {
            return "已匹配 \(summary.matchedOverrideCount) 个平台"
        }
        return "已匹配 \(summary.matchedOverrideCount) / 暂存 \(summary.dormantOverrideCount)"
    }

    private func loadPreview(_ input: PreviewOptions) async {
        previewFailed = false
        do {
            await store.ready()
            guard store.isReady else { throw CocoaError(.fileReadCorruptFile) }
            try Task.checkCancellation()
            let source = try await previewSource(for: input)
            let preview = try await source.makePreviewLibrary(
                baseSnapshot: input.base, installedPluginIds: input.installedPluginIds,
                keepCurrentOrder: input.keepCurrentOrder, applyCardOverrides: input.applyCardOverrides,
                baseDirectory: directory
            )
            guard !Task.isCancelled, input == options else { return }
            previewLibrary = PlatformAppearanceLibrary(
                store: preview.store, artwork: library?.artwork ?? preview.artwork, assets: preview.assets
            )
            displayedOptions = input
        } catch {
            guard !Task.isCancelled, input == options else { return }
            previewLibrary = nil
            displayedOptions = nil
            previewFailed = true
            errorMessage = themeErrorMessage(error)
        }
    }

    // An injected library can hold local card images outside the shared asset cache.
    // Only the preview receives those bytes. Applying always uses the original package.
    private func previewSource(for input: PreviewOptions) async throws -> PlatformAppearanceThemePackage {
        guard let library else { return package }
        let merged = package.manifest.snapshot.applying(
            to: input.base, installedPluginIds: input.installedPluginIds,
            keepCurrentOrder: input.keepCurrentOrder, applyCardOverrides: input.applyCardOverrides
        )
        var images = package.assets
        for id in merged.referencedAssetIDs where images[id] == nil {
            try Task.checkCancellation()
            images[id] = try await library.assets.data(for: id)
        }
        return PlatformAppearanceThemePackage(manifest: package.manifest, assets: images)
    }

    private func apply(_ input: PreviewOptions) async {
        defer { application = nil }
        do {
            guard input == options, input == displayedOptions else { throw PlatformAppearanceStorageError.unresolvedConflict }
            try await store.applyImportedTheme(
                package, installedPluginIds: input.installedPluginIds, keepCurrentOrder: input.keepCurrentOrder,
                applyCardOverrides: input.applyCardOverrides, assets: library?.assets
            )
            try Task.checkCancellation()
            guard input.profileRevision == store.profileRevision else { throw PlatformAppearanceStorageError.accountChanged }
            onApplied()
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = themeErrorMessage(error)
        }
    }
}

private struct PlatformAppearanceUndoBanner: View {
    let onUndo: () -> Void
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let capsule = Capsule(style: .continuous)
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .accessibilityHidden(true)
            Text("已应用导入的外观")
                .font(.subheadline.weight(.medium))
            Spacer(minLength: 8)
            Button(action: onUndo) {
                Text("撤销")
                    .font(.subheadline.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 20)
                    .contentShape(Rectangle().inset(by: -12))
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: capsule)
        .overlay { capsule.strokeBorder(.primary.opacity(0.10), lineWidth: 1 / max(displayScale, 1)) }
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        .padding(.horizontal, 20)
    }
}
#endif
