//
//  DanmakuView.swift
//  DanmakuKit
//
//  Created by Q YiZhong on 2020/8/16.
//

import Foundation
import QuartzCore
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

public protocol DanmakuViewDelegate: AnyObject {
    
    /// A  danmaku is about to be reused and cellModel is set for you before calling this method.
    /// - Parameters:
    ///   - danmakuView: view of the danmaku
    ///   - danmaku: danmaku
    func danmakuView(_ danmakuView: DanmakuView, dequeueReusable danmaku: DanmakuCell)
    
    ///  This method is called when the danmaku has no space to display.
    /// - Parameters:
    ///   - danmakuView: view of the danmaku
    ///   - danmaku:  cellModel of danmaku
    func danmakuView(_ danmakuView: DanmakuView, noSpaceShoot danmaku: DanmakuCellModel)
    
    ///  This method is called when the danmaku is about to be displayed.
    /// - Parameters:
    ///   - danmakuView: view of the danmaku
    ///   - danmaku:  danmaku
    func danmakuView(_ danmakuView: DanmakuView, willDisplay danmaku: DanmakuCell)
    
    /// This method is called when the danmaku is about to end.
    /// - Parameters:
    ///   - danmakuView: view of the danmaku
    ///   - danmaku: danmaku
    func danmakuView(_ danmakuView: DanmakuView, didEndDisplaying danmaku: DanmakuCell)
    
    /// This method is called when danmaku is tapped.
    /// - Parameters:
    ///   - danmakuView: view of the danmaku
    ///   - danmaku: danmaku
    func danmakuView(_ danmakuView: DanmakuView, didTapped danmaku: DanmakuCell)
    
    ///  This method is called when the danmaku has no space to sync display.
    /// - Parameters:
    ///   - danmakuView: view of the danmaku
    ///   - danmaku:  cellModel of danmaku
    func danmakuView(_ danmakuView: DanmakuView, noSpaceSync danmaku: DanmakuCellModel)
    
}

public extension DanmakuViewDelegate {
    
    func danmakuView(_ danmakuView: DanmakuView, dequeueReusable danmaku: DanmakuCell) {}
    
    func danmakuView(_ danmakuView: DanmakuView, noSpaceShoot danmaku: DanmakuCellModel) {}
    
    func danmakuView(_ danmakuView: DanmakuView, willDisplay danmaku: DanmakuCell) {}
    
    func danmakuView(_ danmakuView: DanmakuView, didEndDisplaying danmaku: DanmakuCell) {}
    
    func danmakuView(_ danmakuView: DanmakuView, didTapped danmaku: DanmakuCell) {}
    
    func danmakuView(_ danmakuView: DanmakuView, noSpaceSync danmaku: DanmakuCellModel) {}
    
}

public enum DanmakuStatus {
    case play
    case pause
    case stop
}

public class DanmakuView: DanmakuBaseView {
    
    public weak var delegate: DanmakuViewDelegate?
    
    /// If this property is false, the danmaku will not be reused and danmakuView(_:dequeueReusable danmaku:) methods will not be called.
    public var enableCellReusable = false

#if os(macOS)
    /// Opt in to rendering each cell at its layer's contentsScale.
    public var usesBitmapRendering = false
#endif

    /// 滚动弹幕的选轨策略。
    public enum FloatingTrackPolicy: Sendable {
        /// 错落感优先:在所有可发轨道里挑弹幕最少的,并在并列者中随机。
        /// 这是旧版行为,会让低密度弹幕在上下轨道之间跳跃。
        case scattered
        /// 从顶部开始逐轨做碰撞检测,复用第一条安全轨道;
        /// 只有上方轨道无法安全容纳新弹幕时才继续向下扩展。
        case topPriority
    }

    /// 默认使用顶部首个安全轨道,避免上一条弹幕快离场时新弹幕仍跳到底部空轨。
    public var floatingTrackPolicy: FloatingTrackPolicy = .topPriority

    /// Zones in local view coordinates. Updates apply only to subsequent launches.
    public var protectedZones: [DanmakuProtectedZone] = [] {
        didSet {
            if oldValue.isEmpty != protectedZones.isEmpty && (paddingTop != 0 || paddingBottom != 0) {
                recalculateTracks()
            }
        }
    }
    
    /// Each danmaku is in one track and the number of tracks in the view depends on the height of the track.
    public var trackHeight: CGFloat = 20 {
        didSet {
            guard oldValue != trackHeight else { return }
            recalculateTracks()
        }
    }
    
    /// Padding of top area, the actual offset of the top danmaku will refer to this property.
    public var paddingTop: CGFloat = 0 {
        didSet {
            guard oldValue != paddingTop else { return }
            recalculateTracks()
        }
    }
    
    /// Padding of bottom area, the actual offset of the bottom danmaku will refer to this property.
    public var paddingBottom: CGFloat = 0 {
        didSet {
            guard oldValue != paddingBottom else { return }
            recalculateTracks()
        }
    }
    
    /// State of play,  The danmaku can only be sent in play status.
    public private(set) var status: DanmakuStatus = .stop
    
    /// The display area of the danmaku is set between 0 and 1. Setting this property will affect the number of danmaku tracks.
    public var displayArea: CGFloat = 1.0 {
        willSet {
            assert(0 <= newValue && newValue <= 1, "Danmaku display area must be between [0, 1].")
        }
        didSet {
            guard oldValue != displayArea else { return }
            recalculateTracks()
        }
    }
    
    /// If this property is true, the danmaku supports overlapping launches. Default is false.
    public var isOverlap: Bool = false {
        didSet {
            for i in 0..<floatingTracks.count {
                floatingTracks[i].isOverlap = isOverlap
            }
            for i in 0..<topTracks.count {
                topTracks[i].isOverlap = isOverlap
            }
            for i in 0..<bottomTracks.count {
                bottomTracks[i].isOverlap = isOverlap
            }
        }
    }
    
    /// All floating danmaku are removed immediately after set false, and it won't be launched again. Default is true.
    public var enableFloatingDanmaku: Bool = true {
        didSet {
            if !enableFloatingDanmaku {
                floatingTracks.forEach {
                    $0.stop()
                }
            }
        }
    }
    
    /// All top danmaku are removed immediately after set false, and it won't be launched again. Default is true.
    public var enableTopDanmaku: Bool = true {
        didSet {
            if !enableTopDanmaku {
                topTracks.forEach {
                    $0.stop()
                }
            }
        }
    }
    
    /// All bottom danmaku are removed immediately after set false, and it won't be launched again. Default is true.
    public var enableBottomDanmaku: Bool = true {
        didSet {
            if !enableBottomDanmaku {
                bottomTracks.forEach {
                    $0.stop()
                }
            }
        }
    }
    
    public var playingSpeed: Float = 1.0 {
        willSet {
            assert(newValue > 0, "Danmaku playing speed must be over 0.")
        }
        didSet {
            guard oldValue != playingSpeed else { return }
            update {
                for track in floatingTracks { track.playingSpeed = playingSpeed }
                for track in topTracks { track.playingSpeed = playingSpeed }
                for track in bottomTracks { track.playingSpeed = playingSpeed }
            }
        }
    }
    
    private var danmakuPool: [String: [DanmakuCell]] = [:]
    
    private var floatingTracks: [DanmakuTrack] = []

    /// 当前实际可见的滚动轨道数。`floatingTracks` 在重算时不会立即移除仍有在飞弹幕的尾部轨道,
    /// 因此它的 count 可能临时大于这个值。仅 `.topPriority` 策略需要。
    private var visibleFloatingTrackCount = 0
    
    private var topTracks: [DanmakuTrack] = []
    
    private var bottomTracks: [DanmakuTrack] = []
    
    private var viewHeight: CGFloat {
        return bounds.height * displayArea
    }

    private var layoutTrackCount: Int {
        guard trackHeight > 0 else { return 0 }
        let count = ((viewHeight - paddingTop - paddingBottom) / trackHeight).rounded(.down)
        return max(0, Int(exactly: count) ?? 0)
    }

    private func verticalSlack(for count: Int) -> CGFloat {
        let insets = protectedZones.isEmpty ? 0 : paddingTop + paddingBottom
        return max(0, (viewHeight - insets - CGFloat(count) * trackHeight) / 2)
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
#if os(macOS)
        wantsLayer = true
#endif
        recalculateTracks()
    }
    
    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }
    
    @MainActor deinit {
        stop()
    }
    
#if os(macOS)
    public override var isFlipped: Bool { true }
    
    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden,
              alphaValue > 0,
              bounds.contains(point) else { return nil }
        return performHitTest(point: point, event: nil)
    }
#else
    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard super.point(inside: point, with: event) else { return nil }
        return performHitTest(point: point, event: event)
    }
#endif
}

public extension DanmakuView {
    
    func shoot(danmaku: DanmakuCellModel) {
        guard status == .play else { return }
        switch danmaku.type {
        case .floating:
            guard enableFloatingDanmaku else { return }
            guard !floatingTracks.isEmpty else { return }
        case .top:
            guard enableTopDanmaku else { return }
            guard !topTracks.isEmpty else { return }
        case .bottom:
            guard enableBottomDanmaku else { return }
            guard !bottomTracks.isEmpty else { return }
        }
        
        guard let cell = obtainCell(with: danmaku) else { return }
        
        let shootTrack: DanmakuTrack
        if !protectedZones.isEmpty {
            guard let track = findTrackAvoidingProtectedZones(for: danmaku) else {
                delegate?.danmakuView(self, noSpaceShoot: danmaku)
                return
            }
            shootTrack = track
        } else if isOverlap {
            shootTrack = findLeastNumberDanmakuTrack(for: danmaku)
        } else {
            guard let t = findSuitableTrack(for: danmaku) else {
                delegate?.danmakuView(self, noSpaceShoot: danmaku)
                return
            }
            shootTrack = t
        }
        
        if cell.superview == nil {
            addSubview(cell)
        }
        
        delegate?.danmakuView(self, willDisplay: cell)
        cell.danmakuLayer?.setNeedsDisplay()
        shootTrack.shoot(danmaku: cell)
    }
    
    func canShoot(danmaku: DanmakuCellModel) -> Bool {
        guard status == .play else { return false }
        switch danmaku.type {
        case .floating:
            guard enableFloatingDanmaku else { return false }
            if !protectedZones.isEmpty { return findTrackAvoidingProtectedZones(for: danmaku) != nil }
            return (floatingTracks.first { (t) -> Bool in
                return t.canShoot(danmaku: danmaku)
            }) != nil
        case .top:
            guard enableTopDanmaku else { return false }
            if !protectedZones.isEmpty { return findTrackAvoidingProtectedZones(for: danmaku) != nil }
            return (topTracks.first { (t) -> Bool in
                return t.canShoot(danmaku: danmaku)
            }) != nil
        case .bottom:
            guard enableBottomDanmaku else { return false }
            if !protectedZones.isEmpty { return findTrackAvoidingProtectedZones(for: danmaku) != nil }
            return (bottomTracks.first { (t) -> Bool in
                return t.canShoot(danmaku: danmaku)
            }) != nil
        }
    }
    
    /// You can call this method when you need to change the size of the danmakuView.
    func recalculateTracks() {
        recalculateFloatingTracks()
        recalculateTopTracks()
        recalculateBottomTracks()
    }
    
    
    func play() {
        guard status != .play else { return }
        floatingTracks.forEach {
            $0.play()
        }
        topTracks.forEach {
            $0.play()
        }
        bottomTracks.forEach {
            $0.play()
        }
        status = .play
    }
    
    func pause() {
        guard status != .pause else { return }
        floatingTracks.forEach {
            $0.pause()
        }
        topTracks.forEach {
            $0.pause()
        }
        bottomTracks.forEach {
            $0.pause()
        }
        status = .pause
    }
    
    func stop() {
        guard status != .stop else { return }
        floatingTracks.forEach {
            $0.stop()
        }
        topTracks.forEach {
            $0.stop()
        }
        bottomTracks.forEach {
            $0.stop()
        }
        status = .stop
    }
    
    @discardableResult
    func play(_ danmaku: DanmakuCellModel) -> Bool {
        var track = floatingTracks.first { (t) -> Bool in
            return t.play(danmaku)
        }
        if track == nil {
            track = topTracks.first(where: { (t) -> Bool in
                return t.play(danmaku)
            })
        }
        if track == nil {
            track = bottomTracks.first(where: { (t) -> Bool in
                return t.play(danmaku)
            })
        }
        return track != nil
    }
    
    @discardableResult
    func pause(_ danmaku: DanmakuCellModel) -> Bool {
        var track = floatingTracks.first { (t) -> Bool in
            return t.pause(danmaku)
        }
        if track == nil {
            track = topTracks.first(where: { (t) -> Bool in
                return t.pause(danmaku)
            })
        }
        if track == nil {
            track = bottomTracks.first(where: { (t) -> Bool in
                return t.pause(danmaku)
            })
        }
        return track != nil
    }
    
    /// Display a danmaku synchronously according to the progress. If the status is stop, it will not work.
    /// - Parameters:
    ///   - danmaku: danmakuCellModel
    ///   - progress: progress of danmaku display
    func sync(danmaku: DanmakuCellModel, at progress: Float) {
        guard status != .stop else { return }
        assert(progress <= 1.0, "Cannot sync danmaku at progress \(progress).")
        switch danmaku.type {
        case .floating:
            guard enableFloatingDanmaku else { return }
            guard !floatingTracks.isEmpty else { return }
        case .top:
            guard enableTopDanmaku else { return }
            guard !topTracks.isEmpty else { return }
        case .bottom:
            guard enableBottomDanmaku else { return }
            guard !bottomTracks.isEmpty else { return }
        }
        guard let cell = obtainCell(with: danmaku) else { return }
        
        let syncTrack: DanmakuTrack
        if !protectedZones.isEmpty {
            guard let track = findTrackAvoidingProtectedZones(for: danmaku, syncProgress: progress) else {
                delegate?.danmakuView(self, noSpaceSync: danmaku)
                return
            }
            syncTrack = track
        } else if isOverlap {
            syncTrack = findLeastNumberDanmakuTrack(for: danmaku)
        } else {
            guard let t = findSuitableSyncTrack(for: danmaku, at: progress) else {
                delegate?.danmakuView(self, noSpaceSync: danmaku)
                return
            }
            syncTrack = t
        }
        
        if cell.superview == nil {
            addSubview(cell)
        }
        
        delegate?.danmakuView(self, willDisplay: cell)
        cell.danmakuLayer?.setNeedsDisplay()
        if status == .play {
            syncTrack.syncAndPlay(cell, at: progress)
        } else {
            syncTrack.sync(cell, at: progress)
        }
    }
    
    /// Clean all the currently displayed danmaku.
    func clean() {
        floatingTracks.forEach { $0.clean() }
        bottomTracks.forEach { $0.clean() }
        topTracks.forEach { $0.clean() }
    }
    
    /// When you change some properties of the danmakuView or cellModel that might affect the danmaku, you must make changes in the closure of this method.
    /// E.g.This method will be used when you change the displayTime property in the cellModel.
    /// - Parameter closure: update closure
    func update(_ closure: () -> Void) {
        pause()
        closure()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) {
            self.play()
        }
    }
    
}

private extension DanmakuView {
    
    private func recalculateFloatingTracks() {
        let trackCount = layoutTrackCount
        visibleFloatingTrackCount = trackCount
        let offsetY = verticalSlack(for: trackCount)
        let diffFloatingTrackCount = trackCount - floatingTracks.count
        if diffFloatingTrackCount > 0 {
            for _ in 0..<diffFloatingTrackCount {
                let track = DanmakuFloatingTrack(view: self)
                track.isOverlap = isOverlap
                track.playingSpeed = playingSpeed
                floatingTracks.append(track)
            }
        } else if diffFloatingTrackCount < 0 {
            // §6.1 切字号:只从尾部移除空轨道,非空轨道(有在飞弹幕)保留待自然飞完后于后续重算淘汰;不再 stop 在飞弹幕
            var removable = -diffFloatingTrackCount
            while removable > 0, let last = floatingTracks.last, last.danmakuCount == 0 {
                floatingTracks.removeLast()
                removable -= 1
            }
        }
        for i in 0..<floatingTracks.count {
            let track = floatingTracks[i]
            track.stopClosure = { [weak self] (cell) in
                guard let strongSelf = self else { return }
                strongSelf.cellPlayingStop(cell)
            }
            track.index = UInt(i)
            // An occupied track retains its launch Y until its last cell drains.
            if i < trackCount && (track.danmakuCount == 0 || !protectedZones.isEmpty) {
                track.setLayoutCenter(CGFloat(i) * trackHeight + trackHeight / 2.0 + paddingTop + offsetY)
            }
        }
    }

    func recalculateTopTracks() {
        let trackCount = layoutTrackCount
        let offsetY = verticalSlack(for: trackCount)
        let diffFloatingTrackCount = trackCount - topTracks.count
        if diffFloatingTrackCount > 0 {
            for _ in 0..<diffFloatingTrackCount {
                let track = DanmakuVerticalTrack(view: self)
                track.isOverlap = isOverlap
                track.playingSpeed = playingSpeed
                topTracks.append(track)
            }
        } else if diffFloatingTrackCount < 0 {
            // §6.1 切字号:只从尾部移除空轨道,非空轨道保留待自然飞完;不再 stop 在飞弹幕
            var removable = -diffFloatingTrackCount
            while removable > 0, let last = topTracks.last, last.danmakuCount == 0 {
                topTracks.removeLast()
                removable -= 1
            }
        }
        for i in 0..<topTracks.count {
            let track = topTracks[i]
            track.stopClosure = { [weak self] (cell) in
                guard let strongSelf = self else { return }
                strongSelf.cellPlayingStop(cell)
            }
            track.index = UInt(i)
            if i < trackCount && (track.danmakuCount == 0 || !protectedZones.isEmpty) {
                track.setLayoutCenter(CGFloat(i) * trackHeight + trackHeight / 2.0 + paddingTop + offsetY)
            }
        }
    }
    
    func recalculateBottomTracks() {
        let trackCount = layoutTrackCount
        let offsetY = verticalSlack(for: trackCount)
        let bottomInset = protectedZones.isEmpty ? paddingTop : paddingBottom
        let diffFloatingTrackCount = trackCount - bottomTracks.count
        if diffFloatingTrackCount > 0 {
            for _ in 0..<diffFloatingTrackCount {
                let track = DanmakuVerticalTrack(view: self)
                track.isOverlap = isOverlap
                track.playingSpeed = playingSpeed
                bottomTracks.insert(track, at: 0)
            }
        } else if diffFloatingTrackCount < 0 {
            // §6.1 切字号:只从头部移除空轨道,非空轨道保留待自然飞完;不再 stop 在飞弹幕
            var removable = -diffFloatingTrackCount
            while removable > 0, let first = bottomTracks.first, first.danmakuCount == 0 {
                bottomTracks.removeFirst()
                removable -= 1
            }
        }
        for i in (0..<bottomTracks.count).reversed() {
            let track = bottomTracks[i]
            track.stopClosure = { [weak self] (cell) in
                guard let strongSelf = self else { return }
                strongSelf.cellPlayingStop(cell)
            }
            let index = bottomTracks.count - i - 1
            track.index = UInt(index)
            if index < trackCount && (track.danmakuCount == 0 || !protectedZones.isEmpty) {
                track.setLayoutCenter(bounds.height - CGFloat(index) * trackHeight - trackHeight / 2.0 - bottomInset - offsetY)
            }
        }
    }
    
    func findLeastNumberDanmakuTrack(for danmaku: DanmakuCellModel) -> DanmakuTrack {
        func findLeastNumberDanmaku(from tracks: [DanmakuTrack]) -> DanmakuTrack {
            //Find a track with the minimum danmaku number
            var index = 0
            var value = Int.max
            for i in 0..<tracks.count {
                let track = tracks[i]
                if track.danmakuCount < value {
                    value = track.danmakuCount
                    index = i
                }
            }
            return tracks[index]
        }
        switch danmaku.type {
        case .floating:
            return findLeastNumberDanmaku(from: floatingTracks)
        case .top:
            return findLeastNumberDanmaku(from: topTracks)
        case .bottom:
            return findLeastNumberDanmaku(from: bottomTracks)
        }
    }
    
    func findSuitableTrack(for danmaku: DanmakuCellModel) -> DanmakuTrack? {
        switch danmaku.type {
        case .floating:
            switch floatingTrackPolicy {
            case .scattered:
                // 兼容旧版错落策略。
                let candidates = floatingTracks.filter { $0.canShoot(danmaku: danmaku) }
                guard !candidates.isEmpty else { return nil }
                let minCount = candidates.map { $0.danmakuCount }.min()!
                return candidates.filter { $0.danmakuCount == minCount }.randomElement()
            case .topPriority:
                // 按 Y 从上往下扫描，复用第一条通过未来碰撞检测的轨道。
                // 上一条是否仍在轨道里并不重要。
                // 限制在 visibleFloatingTrackCount 内——recalculate 时非空轨道不会被立即移除,
                // floatingTracks.count 可能临时大于当前实际可见轨道数。
                let visibleTracks = floatingTracks.prefix(min(visibleFloatingTrackCount, floatingTracks.count))
                return visibleTracks.first { $0.canShoot(danmaku: danmaku) }
            }
        case .top:
            guard let track = topTracks.first(where: { (t) -> Bool in
                return t.canShoot(danmaku: danmaku)
            }) else {
                return nil
            }
            return track
        case .bottom:
            guard let track = bottomTracks.last(where: { (t) -> Bool in
                return t.canShoot(danmaku: danmaku)
            }) else {
                return nil
            }
            return track
        }
    }

    func findTrackAvoidingProtectedZones(for danmaku: DanmakuCellModel, syncProgress: Float? = nil) -> DanmakuTrack? {
        let tracks: [DanmakuTrack]
        switch danmaku.type {
        case .floating: tracks = floatingTracks
        case .top: tracks = topTracks
        case .bottom: tracks = bottomTracks
        }

        let isFloating = danmaku.type == .floating
        let width = isFloating ? bounds.width : min(bounds.width, danmaku.size.width)
        let areaTop = danmaku.type == .bottom ? bounds.height - viewHeight : 0
        let useScatteredPolicy = isFloating && floatingTrackPolicy == .scattered
        var best: DanmakuTrack?
        var bestRank = (collision: 2, overlap: CGFloat.infinity, count: Int.max)
        var tieCount = 0
        for offset in 0..<min(visibleFloatingTrackCount, tracks.count) {
            let track = tracks[danmaku.type == .bottom ? tracks.count - 1 - offset : offset]
            // A retained cell may be finishing outside the newly resized display area.
            guard track.positionY >= areaTop + paddingTop,
                  track.positionY <= areaTop + viewHeight - paddingBottom else { continue }
            let safe = syncProgress.map { track.canSync(danmaku, at: $0) }
                ?? track.canShoot(danmaku: danmaku, requiresCollisionCheck: true)
            guard safe || (isOverlap && bestRank.collision > 0) else { continue }
            let band = CGRect(x: (bounds.width - width) / 2,
                              y: track.positionY - danmaku.size.height / 2,
                              width: width,
                              height: danmaku.size.height)
            let overlap = protectedZones.reduce(CGFloat.zero) { area, zone in
                let intersection = band.intersection(zone.rect)
                return area + (intersection.isEmpty ? 0 : intersection.width * intersection.height * zone.weight)
            }
            if safe, overlap == 0, !useScatteredPolicy { return track }
            let rank = (safe ? 0 : 1, overlap, useScatteredPolicy || !safe ? track.danmakuCount : 0)
            if rank < bestRank {
                bestRank = rank
                best = track
                tieCount = 1
            } else if useScatteredPolicy, rank == bestRank {
                tieCount += 1
                if Int.random(in: 0..<tieCount) == 0 { best = track }
            }
        }
        return best
    }
    
    func findSuitableSyncTrack(for danmaku: DanmakuCellModel, at progress: Float) -> DanmakuTrack? {
        switch danmaku.type {
        case .floating:
            guard let track = floatingTracks.first(where: { (t) -> Bool in
                return t.canSync(danmaku, at: progress)
            }) else {
                return nil
            }
            return track
        case .top:
            guard let track = topTracks.first(where: { (t) -> Bool in
                return t.canSync(danmaku, at: progress)
            }) else {
                return nil
            }
            return track
        case .bottom:
            guard let track = bottomTracks.last(where: { (t) -> Bool in
                return t.canSync(danmaku, at: progress)
            }) else {
                return nil
            }
            return track
        }
    }
    
    func obtainCell(with danmaku: DanmakuCellModel) -> DanmakuCell? {
        var cell: DanmakuCell?
        if enableCellReusable {
            var cells = danmakuPool[NSStringFromClass(danmaku.cellClass)]
            if cells == nil {
                cells = []
            }
            cell = (cells?.count ?? 0) > 0 ? cells?.removeFirst() : nil
            danmakuPool[NSStringFromClass(danmaku.cellClass)] = cells
        }
        
        let frame = CGRect(x: bounds.width, y: 0, width: danmaku.size.width, height: danmaku.size.height)
        if cell == nil {
            guard let cls = NSClassFromString(NSStringFromClass(danmaku.cellClass)) as? DanmakuCell.Type else {
                assert(false, "Launched Danmaku must inherit from DanmakuCell!")
                return nil
            }
            cell = cls.init(frame: frame)
            cell?.model = danmaku
            let tap = DanmakuTapGestureRecognizer(target: self, action: #selector(danmakuDidTap(_:)))
            cell?.addGestureRecognizer(tap)
        } else {
            cell?.frame = frame
            cell?.model = danmaku
            delegate?.danmakuView(self, dequeueReusable: cell!)
        }
        #if os(macOS)
        (cell?.layer as? DanmakuAsyncLayer)?.usesBitmapRendering = usesBitmapRendering
        #endif
        return cell
    }
    
    func cellPlayingStop(_ cell: DanmakuCell) {
        guard let cs = cell.model?.cellClass else { return }
        delegate?.danmakuView(self, didEndDisplaying: cell)
        if enableCellReusable {
            var array = danmakuPool[NSStringFromClass(cs)]
            if array == nil {
                array = []
            }
            array?.append(cell)
            danmakuPool[NSStringFromClass(cs)] = array
        } else {
            cell.removeFromSuperview()
        }
    }
    
    @objc
    func danmakuDidTap(_ tap: DanmakuTapGestureRecognizer) {
        guard let view = tap.view as? DanmakuCell else { return }
        delegate?.danmakuView(self, didTapped: view)
    }
    
}

private extension DanmakuView {
    func performHitTest(point: CGPoint, event: DanmakuEvent?) -> DanmakuBaseView? {
        for subView in subviews.reversed() {
#if os(macOS)
            var newPoint: CGPoint
            if let layer = subView.layer,
               layer.animationKeys() != nil,
               let presentationLayer = layer.presentation() {
                newPoint = self.layer?.convert(point, to: presentationLayer) ?? point
            } else {
                newPoint = convert(point, to: subView)
            }
#else
            var newPoint: CGPoint
            let layer = subView.layer
            let presentationLayer = layer.presentation()
            newPoint = self.layer.convert(point, to: presentationLayer)
#endif
            
#if os(macOS)
            if let found = subView.hitTest(newPoint) {
                return found
            }
#else
            if let found = subView.hitTest(newPoint, with: event) {
                return found
            }
#endif
        }
        return nil
    }
}
