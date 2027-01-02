import AngelLiveCore
import SwiftUI

/// 所有窗口共用一份设置。只在主线程投影，持久化和取消均由快照库负责。
@MainActor @Observable
public final class PlaylistPreviewSettingsStore {
    public static let shared = PlaylistPreviewSettingsStore(store: .shared)
    public private(set) var settings = PlaylistPreviewSettings()
    public private(set) var error: String?
    private(set) var state: PreviewSettingsState?
    private(set) var epoch = UUID()
    private(set) var cacheChange = UUID()
    @ObservationIgnored private var serial: Task<Void, Never>?
    @ObservationIgnored private var version = 0
    @ObservationIgnored private var pending = 0
    @ObservationIgnored private var monitors: [Task<Void, Never>] = []
    private let store: PreviewSnapshotStore?

    init(store: PreviewSnapshotStore?) {
        self.store = store
        guard let store else { return }
        monitors.append(Task { [weak self] in
            for await event in await store.changes() {
                guard let self else { break }
                cacheChange = UUID()
                switch event {
                case .settings(let value):
                    if pending == 0 { settings = value.settings }
                    if state?.purgeGeneration != value.purgeGeneration || !value.settings.saveWatchSnapshots {
                        PlaylistCoverController.flush()
                    }
                    state = value
                case .removed:
                    invalidate()
                case .captured:
                    break
                }
            }
        })
        for name in [Notification.Name.playlistInstancesDidChange, .playlistGuideSettingsDidChange] {
            let changes = NotificationCenter.default.notifications(named: name).map { _ in () }
            monitors.append(Task { [weak self] in
                for await _ in changes { self?.invalidate() }
            })
        }
        monitors.append(Task { [weak self] in
            for await _ in await PlaylistPlatformService.shared.catalogChanges() { self?.invalidate() }
        })
    }

    deinit {
        for monitor in monitors { monitor.cancel() }
    }

    private func invalidate() {
        PlaylistCoverController.flush()
        epoch = UUID()
    }

    public func binding<Value>(_ field: WritableKeyPath<PlaylistPreviewSettings, Value>) -> Binding<Value> {
        Binding(get: { self.settings[keyPath: field] }, set: { value in
            var updated = self.settings
            updated[keyPath: field] = value
            self.apply(updated)
        })
    }

    func apply(_ updated: PlaylistPreviewSettings) {
        guard updated != settings else { return }
        settings = updated
        error = nil
        guard let store else { return }
        version += 1
        pending = version
        serial = Task { [weak self, prior = serial, stamp = version] in
            await prior?.value
            do {
                try await store.updateSettings(updated)
            } catch {
                self?.error = "未能完成预览设置更新，请重试。"
            }
            let current = await store.state
            guard let self, pending == stamp else { return }
            pending = 0
            state = current
            settings = current.settings
        }
    }
}
