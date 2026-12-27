import Foundation
import Observation

public extension Notification.Name {
    static let platformAppearanceDidChange = Notification.Name("PlatformAppearanceDidChange")
}

@MainActor
@Observable
public final class PlatformAppearanceStore {
    public enum ChangeSource: String, Sendable { case local, sync }

    public static let shared: PlatformAppearanceStore = {
        #if DEBUG
        // 每次海报演示从标准密度开始，避免读写用户的外观与分栏设置。
        if let configuration = UITestLaunchConfiguration.process, configuration.posterPage != nil {
            return PlatformAppearanceStore(directory: configuration.directory.appendingPathComponent("Appearance"))
        }
        #endif
        return PlatformAppearanceStore(directory: defaultDirectory, useHostDefaults: true)
    }()
    nonisolated static let changeSourceKey = "source"
    nonisolated static var defaultDirectory: URL {
        #if os(tvOS)
        let root = URL.cachesDirectory
        #else
        let root = URL.applicationSupportDirectory
        #endif
        return root.appendingPathComponent("AngelLive", isDirectory: true)
    }

    public private(set) var snapshot = PlatformAppearanceSnapshot()
    public private(set) var orderedPluginIds: [String] = []
    public private(set) var logoModesByPluginId: [String: PlatformLogoMode] = [:]
    public private(set) var liveRoomDensities: [PlatformDeviceIdiom: PlatformGridDensity] = [:]
    public private(set) var isReady = false
    public private(set) var assetsRevision = 0
    public private(set) var profileRevision = 0
    public private(set) var persistenceFailed = false
    public private(set) var hasPreImportBackup = false

    @ObservationIgnored private let disk: PlatformAppearanceDisk
    @ObservationIgnored private let useHostDefaults: Bool
    @ObservationIgnored private var pendingDensities: [PlatformDeviceIdiom: PlatformGridDensity] = [:]
    @ObservationIgnored private var changingTheme = false
    @ObservationIgnored private var scope: String?
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private(set) var saveTask: Task<Void, Never>?

    public convenience init(directory: URL) {
        self.init(directory: directory, useHostDefaults: false)
    }

    init(directory: URL, useHostDefaults: Bool, initialSnapshot: PlatformAppearanceSnapshot = .init()) {
        self.useHostDefaults = useHostDefaults
        disk = PlatformAppearanceDisk(directory: directory, useHostDefaults: useHostDefaults)
        loadTask = Task { [weak self, disk] in
            do {
                let (scope, snapshot, hasBackup) = try await disk.loadActive(fallback: initialSnapshot)
                guard let self else { return }
                self.scope = scope
                self.hasPreImportBackup = hasBackup
                var loaded = snapshot
                for (idiom, density) in pendingDensities {
                    setDensity(density, for: idiom, in: &loaded)
                }
                pendingDensities.removeAll()
                self.isReady = true
                if loaded != snapshot {
                    commit(loaded, source: .local)
                } else {
                    publish(loaded)
                    mirrorDensities()
                }
            } catch {
                self?.persistenceFailed = true
            }
        }
    }

    public func ready() async { await loadTask?.value }

    private func densityKey(_ idiom: PlatformDeviceIdiom) -> String {
        "SimpleLive.Setting.LiveRoomCardDensity.\(idiom.rawValue)"
    }

    public func liveRoomDensity(for idiom: PlatformDeviceIdiom) -> PlatformGridDensity {
        if !isReady, useHostDefaults {
            return UserDefaults.shared.string(forKey: densityKey(idiom)).flatMap(PlatformGridDensity.init(rawValue:))
                ?? .standard
        }
        return liveRoomDensities[idiom] ?? .standard
    }

    public func updateLiveRoomDensity(_ density: PlatformGridDensity, for idiom: PlatformDeviceIdiom) {
        guard isReady else {
            pendingDensities[idiom] = density
            if useHostDefaults { UserDefaults.shared.set(density.rawValue, forKey: densityKey(idiom)) }
            return
        }
        var next = snapshot
        setDensity(density, for: idiom, in: &next)
        if next != snapshot { commit(next, source: .local) }
    }

    private func setDensity(
        _ density: PlatformGridDensity, for idiom: PlatformDeviceIdiom, in value: inout PlatformAppearanceSnapshot
    ) {
        guard value.liveRoomDensity(for: idiom) != density else { return }
        value.liveRoomDensities[idiom] = density
        value.liveRoomDensityUpdatedAt[idiom] = timestamp(after: value.liveRoomDensityUpdatedAt[idiom] ?? .distantPast)
    }

    private func mirrorDensities() {
        guard useHostDefaults else { return }
        let defaults = UserDefaults.shared
        for idiom in PlatformDeviceIdiom.allCases {
            let key = densityKey(idiom)
            let rawValue = snapshot.liveRoomDensity(for: idiom).rawValue
            if defaults.string(forKey: key) != rawValue { defaults.set(rawValue, forKey: key) }
        }
    }

    public func orderedPlatforms(_ platforms: [Platformdescription]) -> [Platformdescription] {
        PlatformAppearanceSnapshot.ordered(platforms, id: \.pluginId, order: orderedPluginIds)
    }

    public func logoMode(for pluginID: String) -> PlatformLogoMode {
        logoModesByPluginId[pluginID] ?? .auto
    }

    public func updateGlobal<Value>(
        _ keyPath: WritableKeyPath<PlatformAppearanceSnapshot, Value>, to value: Value
    ) {
        guard isReady else { return }
        let supported = keyPath == \PlatformAppearanceSnapshot.globalBackground
            || keyPath == \PlatformAppearanceSnapshot.backgroundBlurRadius
            || keyPath == \PlatformAppearanceSnapshot.contrastScrimEnabled
            || keyPath == \PlatformAppearanceSnapshot.gridDensity
            || keyPath == \PlatformAppearanceSnapshot.cardAspect
        guard supported else { return }
        var next = snapshot
        next[keyPath: keyPath] = value
        next = next.normalized
        guard next != snapshot else { return }
        next.globalUpdatedAt = timestamp(after: snapshot.globalUpdatedAt)
        commit(next, source: .local)
    }

    public func updateMetrics(_ metrics: PlatformIdiomCustomMetrics, for idiom: PlatformDeviceIdiom) {
        guard isReady else { return }
        let metrics = metrics.clamped(for: idiom)
        guard snapshot.metrics(for: idiom) != metrics else { return }
        var next = snapshot
        next.idiomMetrics[idiom] = metrics
        next.idiomUpdatedAt[idiom] = timestamp(after: snapshot.idiomUpdatedAt[idiom] ?? .distantPast)
        commit(next, source: .local)
    }

    public func setOrder(_ installedIDs: [String]) {
        guard isReady else { return }
        let order = (installedIDs + snapshot.orderedPluginIds).preservingFirstOccurrence
        guard order != snapshot.orderedPluginIds else { return }
        var next = snapshot
        next.orderedPluginIds = order
        next.orderUpdatedAt = timestamp(after: snapshot.orderUpdatedAt)
        commit(next, source: .local)
    }

    public func move(_ pluginID: String, by offset: Int, among orderedIDs: [String]) {
        guard let index = orderedIDs.firstIndex(of: pluginID),
              (-1...1).contains(offset), orderedIDs.indices.contains(index + offset), offset != 0 else { return }
        var ids = orderedIDs
        ids.swapAt(index, index + offset)
        setOrder(ids)
    }

    public func updateCard(_ pluginID: String, change: (inout PlatformCardAppearanceOverride) -> Void) {
        guard isReady, !pluginID.isEmpty else { return }
        let previous = snapshot.appearance(for: pluginID)
        var card = previous
        change(&card)
        card.pluginId = pluginID
        card.updatedAt = previous.updatedAt
        card = card.normalized
        guard card != previous else { return }
        var next = snapshot
        card.updatedAt = timestamp(after: max(previous.updatedAt, next.latestReset(for: pluginID) ?? .distantPast))
        next.cardOverrides[pluginID] = card
        next.resetTombstones.removeValue(forKey: pluginID)
        commit(next, source: .local)
    }

    public func resetCard(_ pluginID: String) {
        guard isReady, !pluginID.isEmpty else { return }
        var next = snapshot
        let removed = next.cardOverrides.removeValue(forKey: pluginID)
        next.resetTombstones[pluginID] = timestamp(after: max(removed?.updatedAt ?? .distantPast,
                                                               next.latestReset(for: pluginID) ?? .distantPast))
        commit(next, source: .local)
    }

    public func resetAll(defaultOrder: [String]) {
        guard isReady else { return }
        var next = PlatformAppearanceSnapshot()
        next.orderedPluginIds = (defaultOrder + snapshot.orderedPluginIds).preservingFirstOccurrence
        next.orderResetAt = snapshot.orderResetAt
        commit(replacingConfiguration(with: next), source: .local)
    }

    public func applyImportedTheme(
        _ package: PlatformAppearanceThemePackage, installedPluginIds: [String],
        keepCurrentOrder: Bool = true, applyCardOverrides: Bool = true,
        assets: PlatformAppearanceAssetCache? = nil
    ) async throws {
        await ready()
        guard isReady else { throw CocoaError(.fileReadCorruptFile) }
        guard !changingTheme else { throw PlatformAppearanceStorageError.unresolvedConflict }
        changingTheme = true
        defer { changingTheme = false }

        let account = scope
        let priorBackup = hasPreImportBackup ? try await disk.preImportBackup(scope: account) : nil
        try Task.checkCancellation()
        guard scope == account else { throw PlatformAppearanceStorageError.accountChanged }
        let original = snapshot
        try await disk.savePreImportBackup(original, scope: account)
        do {
            guard scope == account else { throw PlatformAppearanceStorageError.accountChanged }
            hasPreImportBackup = true
            try await package.storeAssets(in: assets ?? .shared, installedPluginIds: Set(installedPluginIds))
            try Task.checkCancellation()
            guard scope == account else { throw PlatformAppearanceStorageError.accountChanged }
            guard snapshot == original else { throw PlatformAppearanceStorageError.unresolvedConflict }
        } catch {
            // A failed second import must not consume the first import's undo point.
            if let priorBackup {
                try await disk.savePreImportBackup(priorBackup, scope: account)
            } else {
                try await disk.clearPreImportBackup(scope: account)
            }
            if scope == account { hasPreImportBackup = priorBackup != nil }
            throw error
        }
        let next = package.manifest.snapshot.applying(
            to: snapshot, installedPluginIds: installedPluginIds,
            keepCurrentOrder: keepCurrentOrder, applyCardOverrides: applyCardOverrides, now: .now
        )
        assetsRevision += 1
        commit(next, source: .local)
        try await flush()
    }

    @discardableResult
    public func restorePreImportBackup() async throws -> Bool {
        await ready()
        guard isReady else { return false }
        guard !changingTheme else { throw PlatformAppearanceStorageError.unresolvedConflict }
        changingTheme = true
        defer { changingTheme = false }

        let account = scope
        let backup = try await disk.preImportBackup(scope: account)
        try Task.checkCancellation()
        guard scope == account else { throw PlatformAppearanceStorageError.accountChanged }
        guard let backup else {
            hasPreImportBackup = false
            return false
        }
        var restored = replacingConfiguration(with: backup)
        restored.orderResetAt = restored.orderUpdatedAt
        assetsRevision += 1
        commit(restored, source: .local)
        // Keep undo available if the restored profile could not be persisted.
        try await flush()
        guard scope == account else { throw PlatformAppearanceStorageError.accountChanged }
        try await disk.clearPreImportBackup(scope: account)
        if scope == account { hasPreImportBackup = false }
        return true
    }

    private func replacingConfiguration(with value: PlatformAppearanceSnapshot) -> PlatformAppearanceSnapshot {
        var next = value
        next.liveRoomDensities = snapshot.liveRoomDensities
        next.liveRoomDensityUpdatedAt = snapshot.liveRoomDensityUpdatedAt
        next.globalUpdatedAt = timestamp(after: max(snapshot.globalUpdatedAt, value.globalUpdatedAt))
        next.orderUpdatedAt = timestamp(after: max(snapshot.orderUpdatedAt, value.orderUpdatedAt))
        for idiom in PlatformDeviceIdiom.allCases {
            next.idiomUpdatedAt[idiom] = timestamp(after: max(snapshot.idiomUpdatedAt[idiom] ?? .distantPast,
                                                            value.idiomUpdatedAt[idiom] ?? .distantPast))
        }
        // Remove imported-only cards on other devices, then recreate the backed-up cards after that reset.
        func lastCardChange(_ profile: PlatformAppearanceSnapshot) -> Date {
            max(profile.allCardsResetAt ?? .distantPast,
                profile.cardOverrides.values.map(\.updatedAt).max() ?? .distantPast,
                profile.resetTombstones.values.max() ?? .distantPast)
        }
        let reset = timestamp(after: max(lastCardChange(snapshot), lastCardChange(value)))
        next.allCardsResetAt = reset
        next.resetTombstones.removeAll()
        let restoredAt = timestamp(after: reset)
        for id in next.cardOverrides.keys { next.cardOverrides[id]?.updatedAt = restoredAt }
        return next
    }

    func bind(to newScope: String) async throws {
        await ready()
        guard isReady else { throw CocoaError(.fileReadCorruptFile) }
        guard PlatformAppearanceDisk.isScope(newScope) else { throw PlatformAppearanceStorageError.accountChanged }
        if scope == newScope {
            try await disk.setActiveScope(newScope)
            return
        }
        let (stored, hasBackup) = try await disk.loadProfile(scope: newScope)
        try Task.checkCancellation()
        // A commit in the new scope must never cancel an old account's last edit.
        // Another edit can arrive while the disk actor writes the previous one.
        while saveTask != nil || persistenceFailed {
            try await flush()
            try Task.checkCancellation()
        }
        let previousScope = scope
        let next = stored ?? (previousScope == nil ? snapshot : PlatformAppearanceSnapshot())
        // Keep edits made while loading under the previous account's disk path.
        scope = newScope
        hasPreImportBackup = hasBackup
        if previousScope != nil || stored != nil { profileRevision += 1 }
        commit(next, source: .sync)
        try await flush()
        try await disk.setActiveScope(newScope)
    }

    func applySynced(_ value: PlatformAppearanceSnapshot, expected: PlatformAppearanceSnapshot, scope: String) -> Bool {
        guard self.scope == scope, snapshot == expected else { return false }
        if value != snapshot { commit(value, source: .sync) }
        return true
    }

    func notifyDownloadedAsset() {
        assetsRevision += 1
        postChange(.sync)
    }

    public func flush() async throws {
        if !isReady { await ready() }
        guard isReady else { throw CocoaError(.fileReadCorruptFile) }
        saveTask?.cancel()
        saveTask = nil
        let value = snapshot
        let account = scope
        let revision = revision
        do {
            try await disk.save(value, scope: account, revision: revision)
            if revision == self.revision { persistenceFailed = false }
        } catch {
            if revision == self.revision { persistenceFailed = true }
            throw error
        }
    }

    func retainedAssetIDs() async throws -> Set<String> {
        let stored = try await disk.referencedAssetIDs()
        return stored.union(snapshot.referencedAssetIDs)
    }

    private func publish(_ value: PlatformAppearanceSnapshot) {
        if orderedPluginIds != value.orderedPluginIds { orderedPluginIds = value.orderedPluginIds }
        if liveRoomDensities != value.liveRoomDensities { liveRoomDensities = value.liveRoomDensities }
        if snapshot.cardOverrides != value.cardOverrides {
            // A background-only override has exactly the same logo as an absent card.
            let modes = value.cardOverrides.compactMapValues { $0.logoMode == .auto ? nil : $0.logoMode }
            if logoModesByPluginId != modes { logoModesByPluginId = modes }
        }
        snapshot = value
    }

    private func commit(_ value: PlatformAppearanceSnapshot, source: ChangeSource) {
        let densitiesChanged = liveRoomDensities != value.liveRoomDensities
        publish(value)
        if densitiesChanged { mirrorDensities() }
        revision += 1
        let revision = revision
        let scope = scope
        saveTask?.cancel()
        saveTask = Task { [weak self, disk] in
            do {
                try await Task.sleep(for: .milliseconds(250))
                try Task.checkCancellation()
            } catch { return }
            do {
                try await disk.save(value, scope: scope, revision: revision)
                if !Task.isCancelled, self?.revision == revision {
                    self?.saveTask = nil
                    self?.persistenceFailed = false
                }
            } catch {
                if !Task.isCancelled, self?.revision == revision {
                    self?.saveTask = nil
                    self?.persistenceFailed = true
                }
            }
        }
        postChange(source)
    }

    private func postChange(_ source: ChangeSource) {
        NotificationCenter.default.post(name: .platformAppearanceDidChange, object: self,
                                        userInfo: [Self.changeSourceKey: source.rawValue])
    }

    private func timestamp(after previous: Date) -> Date {
        max(.now, previous.addingTimeInterval(0.001))
    }
}

private actor PlatformAppearanceDisk {
    private let directory: URL
    private let useHostDefaults: Bool
    private var writtenRevisions: [String: Int] = [:]
    private var activeScope: String?
    private static let name = "platform-appearance-v1"
    private static let preImportName = "platform-appearance-preimport-v1"
    private static let scopeKey = "SimpleLive.Setting.PlatformAppearanceAccountScope"
    private static let backupKey = "SimpleLive.Setting.PlatformAppearanceBackups"

    init(directory: URL, useHostDefaults: Bool) {
        self.directory = directory
        self.useHostDefaults = useHostDefaults
    }

    func loadActive(fallback: PlatformAppearanceSnapshot) throws -> (String?, PlatformAppearanceSnapshot, Bool) {
        #if os(tvOS)
        if useHostDefaults {
            activeScope = UserDefaults.standard.string(forKey: Self.scopeKey)
        } else {
            activeScope = try readScopeMarker()
        }
        #else
        activeScope = try readScopeMarker()
        #endif
        if let activeScope, !Self.isScope(activeScope) { throw CocoaError(.fileReadCorruptFile) }
        let (snapshot, hasBackup) = try loadProfile(scope: activeScope)
        return (activeScope, snapshot ?? fallback, hasBackup)
    }

    func loadProfile(scope: String?) throws -> (PlatformAppearanceSnapshot?, Bool) {
        let url = fileURL(scope: scope)
        let hasBackup = FileManager.default.fileExists(atPath: fileURL(scope: scope, name: Self.preImportName).path)
        #if os(tvOS)
        if useHostDefaults,
           let data = UserDefaults.standard.dictionary(forKey: Self.backupKey)?[url.lastPathComponent] as? Data {
            return (try PlatformAppearanceSnapshot.decode(data).normalized, hasBackup)
        }
        #endif
        return (try load(url), hasBackup)
    }

    func savePreImportBackup(_ snapshot: PlatformAppearanceSnapshot, scope: String?) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(to: fileURL(scope: scope, name: Self.preImportName), options: .atomic)
    }

    func preImportBackup(scope: String?) throws -> PlatformAppearanceSnapshot? {
        try load(fileURL(scope: scope, name: Self.preImportName))
    }

    func clearPreImportBackup(scope: String?) throws {
        try FileManager.default.removeItem(at: fileURL(scope: scope, name: Self.preImportName))
    }

    private func load(_ url: URL) throws -> PlatformAppearanceSnapshot? {
        do {
            return try PlatformAppearanceSnapshot.decode(Data(contentsOf: url)).normalized
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    func setActiveScope(_ scope: String) throws {
        guard scope != activeScope else { return }
        #if os(tvOS)
        if useHostDefaults {
            UserDefaults.standard.set(scope, forKey: Self.scopeKey)
        } else {
            try Data(scope.utf8).write(to: scopeMarkerURL, options: .atomic)
        }
        #else
        try Data(scope.utf8).write(to: scopeMarkerURL, options: .atomic)
        #endif
        activeScope = scope
    }

    func save(_ snapshot: PlatformAppearanceSnapshot, scope: String?, revision: Int) throws {
        let url = fileURL(scope: scope)
        let key = url.lastPathComponent
        guard revision > writtenRevisions[key, default: -1] else { return }
        let data = try JSONEncoder().encode(snapshot)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        #if os(tvOS)
        if useHostDefaults {
            var backups = UserDefaults.standard.dictionary(forKey: Self.backupKey) ?? [:]
            backups[key] = data
            UserDefaults.standard.set(backups, forKey: Self.backupKey)
        }
        #endif
        writtenRevisions[key] = revision
    }

    func referencedAssetIDs() throws -> Set<String> {
        var result = Set<String>()
        #if os(tvOS)
        if useHostDefaults {
            for data in (UserDefaults.standard.dictionary(forKey: Self.backupKey) ?? [:]).values.compactMap({ $0 as? Data }) {
                result.formUnion(try PlatformAppearanceSnapshot.decode(data).referencedAssetIDs)
            }
        }
        #endif
        guard FileManager.default.fileExists(atPath: directory.path) else { return result }
        for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        where url.pathExtension == "json" &&
            (url.lastPathComponent.hasPrefix(Self.name) || url.lastPathComponent.hasPrefix(Self.preImportName)) {
            result.formUnion(try PlatformAppearanceSnapshot.decode(Data(contentsOf: url)).referencedAssetIDs)
        }
        return result
    }

    private func fileURL(scope: String?, name: String = PlatformAppearanceDisk.name) -> URL {
        let base = scope.map { "\(name)-\($0)" } ?? name
        return directory.appendingPathComponent(base).appendingPathExtension("json")
    }

    nonisolated static func isScope(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private var scopeMarkerURL: URL {
        directory.appendingPathComponent("platform-appearance-account-v1", isDirectory: false)
    }

    private func readScopeMarker() throws -> String? {
        do {
            return try String(contentsOf: scopeMarkerURL, encoding: .utf8)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }
}
