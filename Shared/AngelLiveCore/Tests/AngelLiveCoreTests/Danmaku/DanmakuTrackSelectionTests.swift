import CoreGraphics
import Foundation
import Testing
@testable import AngelLiveCore

@Suite("Danmaku track selection")
@MainActor
struct DanmakuTrackSelectionTests {
    @Test("recycling detaches cells, releases old bitmaps and retains at most 64 per class")
    func boundedCellReuse() throws {
        let view = DanmakuView(frame: CGRect(x: 0, y: 0, width: 600, height: 120))
        view.enableCellReusable = true
        let bitmap = try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
                                            bytesPerRow: 8, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        let cells = try (0..<70).map { index in
            try #require(view.obtainCell(with: makeModel("old", identifier: "old-\(index)")))
        }
        for cell in cells {
            view.addSubview(cell)
            cell.animationTime = 1
            cell.animationBeginTime = 2
            cell.danmakuLayer?.contents = bitmap
            cell.danmakuLayer?.opacity = 0
            view.cellPlayingStop(cell)
        }
        #expect(view.subviews.isEmpty)
        #expect(cells.filter { $0.model == nil }.count == 64)
        let originals = Set(cells.map(ObjectIdentifier.init))
        var dequeued: [DanmakuCell] = []
        for index in 0..<70 {
            let next = makeModel("new message", identifier: "new-\(index)")
            let cell = try #require(view.obtainCell(with: next))
            #expect(cell.model?.identifier == next.identifier)
            #expect(cell.animationTime == 0)
            #expect(cell.animationBeginTime == 0)
            #expect(cell.danmakuLayer?.contents == nil)
            #expect(cell.danmakuLayer?.opacity == 1)
            dequeued.append(cell)
        }
        #expect(dequeued.filter { originals.contains(ObjectIdentifier($0)) }.count == 64)
    }

    @Test("uses top-first collision-safe tracks by default")
    func defaultsToTopPriority() {
        let view = DanmakuView(frame: CGRect(x: 0, y: 0, width: 600, height: 120))

        switch view.floatingTrackPolicy {
        case .topPriority:
            break
        case .scattered:
            Issue.record("DanmakuView must prefer the first collision-safe track")
        }
    }

    @Test("moves down only while the first track is not yet safe")
    func usesNextTrackWhenFirstTrackIsOccupied() {
        let view = DanmakuView(frame: CGRect(x: 0, y: 0, width: 600, height: 120))
        view.trackHeight = 40
        view.play()

        let first = makeModel("first", identifier: "first")
        let second = makeModel("second", identifier: "second")

        view.shoot(danmaku: first)
        view.shoot(danmaku: second)

        #expect(first.track == 0)
        #expect(second.track == 1)
    }

    @Test("reuses the first track after its previous danmaku is nearly gone")
    func reusesFirstTrackWhenPreviousDanmakuIsNearlyGone() {
        let view = DanmakuView(frame: CGRect(x: 0, y: 0, width: 600, height: 120))
        view.trackHeight = 40
        view.play()

        let nearlyGone = makeModel("old", identifier: "old")
        view.sync(danmaku: nearlyGone, at: 0.9)

        let next = makeModel("new", identifier: "new")
        view.shoot(danmaku: next)

        #expect(nearlyGone.track == 0)
        #expect(next.track == 0)
    }

    private func makeModel(_ text: String, identifier: String) -> DanmakuTextCellModel {
        let model = DanmakuTextCellModel(str: text, strFont: .systemFont(ofSize: 16))
        model.identifier = identifier
        model.displayTime = 10
        return model
    }
}
