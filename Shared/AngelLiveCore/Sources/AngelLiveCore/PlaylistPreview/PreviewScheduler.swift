import Foundation
import Network

/// 宿主共用一个调度器。先 start 注入适配器，之后只提交可见性和实际播放状态。
public actor PreviewScheduler {
    public static let shared = PreviewScheduler()
    private struct Demand {
        let lease: PreviewDemandLease
        let ready: ContinuousClock.Instant
    }
    private struct Job {
        let identity: PreviewIdentity
        let programme: DateInterval?
        let task: Task<Void, Never>
    }
    typealias Input = @Sendable (ChannelKey) async throws -> PlaylistPreviewInput?
    private let store: PreviewSnapshotStore
    private let budget: PreviewBudget
    private let input: Input
    private let immediate: Bool
    private let tv: Bool
    private var provider: (any PreviewFrameProviding)?
    private var monitor: NWPathMonitor?
    private var observation: [Task<Void, Never>] = []
    private var network = PreviewNetwork(.unknown)
    private var foreground = true
    private var powerRestricted = false
    private var playbacks: [String: PreviewPlayback] = [:]
    private var demands: [UUID: Demand] = [:]
    private var jobs: [ChannelKey: Job] = [:]
    private var backoffs: [PreviewIdentity: PreviewBackoff] = [:]
    private var pending: Task<Void, Never>?
    private var knownGeneration: UInt64?
    private var mode = LiveStreamPreviewMode.off
    private var epoch: UInt64 = 0

    init(store: PreviewSnapshotStore = .shared, budget: PreviewBudget = .shared,
         immediate: Bool = false, input: @escaping Input = { try await PlaylistPlatformService.shared.cachedPreviewInput(for: $0) }) {
        self.store = store
        self.budget = budget
        self.input = input
        self.immediate = immediate
        #if os(tvOS)
        tv = true
        #else
        tv = false
        #endif
    }

    deinit {
        pending?.cancel()
        for job in jobs.values { job.task.cancel() }
        for task in observation { task.cancel() }
        monitor?.cancel()
    }

    public func start(provider: any PreviewFrameProviding) async {
        await connect(provider, observeSystem: true)
    }

    func connect(_ provider: any PreviewFrameProviding, observeSystem: Bool) async {
        guard self.provider == nil else { return }
        self.provider = provider
        let stream = await store.changes()
        let initial = await store.state
        mode = initial.settings.liveStreamPreviewMode
        knownGeneration = initial.purgeGeneration
        observation.append(Task { [weak self] in
            for await change in stream { await self?.changed(change) }
        })
        guard observeSystem else { return }
        let monitor = NWPathMonitor()
        self.monitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            let new = PreviewNetwork(path)
            Task { await self?.updateNetwork(new) }
        }
        monitor.start(queue: .global(qos: .utility))
        updatePower()
        let catalog = await PlaylistPlatformService.shared.catalogChanges()
        observation.append(Task { [weak self] in
            for await event in catalog {
                switch event {
                case .removed(let id): await self?.invalidate(instanceID: id)
                case .published(let value): await self?.cancelDemands(instanceID: value.instanceID)
                }
            }
        })
        let names: [Notification.Name] = [
            .playlistInstancesDidChange, .playlistGuideSettingsDidChange, ProcessInfo.thermalStateDidChangeNotification,
            .NSProcessInfoPowerStateDidChange, .init("UIApplicationDidEnterBackgroundNotification"),
            .init("UIApplicationDidBecomeActiveNotification"), .init("NSApplicationDidResignActiveNotification"),
            .init("NSApplicationDidBecomeActiveNotification")
        ]
        for name in names {
            let events = NotificationCenter.default.notifications(named: name).map { _ in () }
            observation.append(Task { [weak self] in
                for await _ in events { await self?.received(name) }
            })
        }
    }

    private func received(_ name: Notification.Name) async {
        if name == .playlistGuideSettingsDidChange || name == .playlistInstancesDidChange {
            await invalidate()
        } else if name.rawValue.contains("Background") || name.rawValue.contains("ResignActive") {
            setForeground(false)
        } else if name.rawValue.contains("BecomeActive") {
            updatePower()
            setForeground(true)
        } else { updatePower() }
    }

    private func updatePower() {
        let process = ProcessInfo.processInfo
        setPower(lowPower: process.isLowPowerModeEnabled, thermal: process.thermalState)
    }

    private func changed(_ event: PreviewChange) {
        switch event {
        case .settings(let state):
            mode = state.settings.liveStreamPreviewMode
            if state.paused || knownGeneration != state.purgeGeneration {
                knownGeneration = state.purgeGeneration
                demands.removeAll()
            }
        case .captured(let identity, .watchSnapshot):
            jobs[identity.key]?.task.cancel()
        case .captured, .removed: break
        }
        reschedule()
    }

    public func updateNetwork(_ value: PreviewNetwork) {
        for job in jobs.values { job.task.cancel() }
        network = value
        reschedule()
    }

    public func setForeground(_ value: Bool) {
        foreground = value
        reschedule()
    }

    public func setPower(lowPower: Bool, thermal: ProcessInfo.ThermalState) {
        powerRestricted = lowPower || thermal == .serious || thermal == .critical
        reschedule()
    }

    public func setPlayback(_ state: PreviewPlayback, session: String = "main") {
        playbacks[session] = state == .idle ? nil : state
        reschedule()
    }

    public func update(_ lease: PreviewDemandLease) {
        guard let wait = lease.delay(tv: tv) else { release(lease.id); return }
        let previous = demands[lease.id]
        let keep = previous?.lease.identity == lease.identity && previous?.lease.priority == lease.priority
        let ready = ContinuousClock.now.advanced(by: immediate ? .zero : wait)
        demands[lease.id] = Demand(lease: lease, ready: keep ? previous?.ready ?? ready : ready)
        reschedule()
    }

    public func release(_ id: UUID) {
        demands[id] = nil
        reschedule()
    }

    public func invalidate(instanceID: UUID? = nil) async {
        if let instanceID { backoffs = backoffs.filter { $0.key.key.instanceID != instanceID } }
        await cancelDemands(instanceID: instanceID)
    }

    private func cancelDemands(instanceID: UUID?) async {
        demands = demands.filter { instanceID != nil && $0.value.lease.identity.key.instanceID != instanceID }
        reschedule()
        await store.cancelCaptures(instanceID: instanceID)
    }

    private func allowed(_ key: ChannelKey) -> Bool {
        guard foreground, !powerRestricted, network.permits(mode) else { return false }
        for state in playbacks.values {
            switch state {
            case .starting, .buffering: return false
            case .playing(let id) where id == key.instanceID: return false
            default: break
            }
        }
        return true
    }

    private func reschedule() {
        epoch &+= 1
        pending?.cancel()
        pending = nil
        for (key, job) in jobs {
            if !allowed(key) || !demands.values.contains(where: {
                $0.lease.identity == job.identity && $0.lease.programme == job.programme
            }) {
                job.task.cancel()
            }
        }
        let ordered = demands.values.filter { allowed($0.lease.identity.key) }.sorted {
            if $0.lease.priority != $1.lease.priority { return $0.lease.priority > $1.lease.priority }
            return $0.ready < $1.ready
        }
        guard !ordered.isEmpty, provider != nil else { return }
        let stamp = epoch
        pending = Task(priority: .utility) { [weak self] in
            await self?.schedule(ordered, stamp: stamp)
        }
    }

    private func schedule(_ ordered: [Demand], stamp: UInt64) async {
        let now = ContinuousClock.now
        var next = ordered.map(\.ready).filter { $0 > now }.min()
        func wake(after seconds: TimeInterval) {
            let deadline = now.advanced(by: .seconds(max(0, seconds)))
            next = min(next ?? deadline, deadline)
        }
        guard let provider else { return }
        let state = await store.state
        guard stamp == epoch, !state.paused, state.purgeGeneration == knownGeneration,
              network.permits(state.settings.liveStreamPreviewMode) else { return }
        var seen = Set<ChannelKey>()
        for demand in ordered where demand.ready <= now {
            let lease = demand.lease
            let identity = lease.identity
            let key = identity.key
            guard stamp == epoch, jobs.count < (tv ? 1 : 2) else { break }
            guard jobs[key] == nil, seen.insert(key).inserted else { continue }
            if let until = backoffs[identity]?.until, until > Date.now {
                wake(after: until.timeIntervalSinceNow)
                continue
            }
            do {
                var cached = false
                for kind in PreviewSnapshotKind.allCases {
                    if let hit = try await store.snapshot(for: identity, kind: kind, programme: lease.programme) {
                        wake(after: hit.metadata.expiresAt.timeIntervalSinceNow)
                        cached = true
                        break
                    }
                }
                guard !cached, stamp == epoch, let line = try await input(key), identity == line.identity,
                      let host = line.url.host, stamp == epoch,
                      let slot = await budget.reserve(instanceID: key.instanceID, host: host) else { continue }
                guard stamp == epoch else { await budget.settle(slot, received: 0); return }
                let task = Task(priority: .utility) {
                    await self.run(line, lease: lease, provider: provider, slot: slot, generation: state.purgeGeneration)
                }
                jobs[key] = Job(identity: identity, programme: lease.programme, task: task)
            } catch { continue }
        }
        guard stamp == epoch, let next else { return }
        do { try await Task.sleep(until: next, clock: .continuous) } catch { return }
        if stamp == epoch { reschedule() }
    }

    private func run(_ line: PlaylistPreviewInput, lease: PreviewDemandLease, provider: any PreviewFrameProviding,
                     slot: PreviewBudget.Reservation, generation: UInt64) async {
        let key = line.identity.key
        let budget = self.budget
        var failure: PreviewFrameFailure?
        do {
            let captured = try await store.capture(line.identity, kind: .liveStreamFrame, programme: lease.programme,
                                                   generation: generation) {
                let limits = PreviewFrameLimits(byteLimit: slot.limit, claimHost: { await budget.claim(host: $0, for: slot) })
                let result = await provider.frame(for: line, limits: limits)
                await budget.settle(slot, received: result.received)
                return try result.outcome.get()
            }
            if !captured { failure = .cancelled }
        } catch let reason as PreviewFrameFailure { failure = reason }
        catch { failure = .cancelled }
        // 生产者未启动时回收预留。已结算的令牌不会重复扣费。
        await budget.settle(slot, received: 0)
        jobs[key] = nil
        if !Task.isCancelled {
            backoffs[line.identity, default: PreviewBackoff()].record(failure, at: .now)
        }
        if !Task.isCancelled, failure == .offline || failure == .budget || failure == .cancelled {
            // 无失败记账。下次网络、可见性或预算事件再评估，禁止立即空转。
            demands = demands.filter { $0.value.lease.identity != line.identity }
        }
        reschedule()
    }

    func drain() async {
        for job in jobs.values { await job.task.value }
    }
}
