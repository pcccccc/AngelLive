import Foundation
import SwiftUI
import Testing
@testable import AngelLiveCore

@Suite struct PlatformAppearanceTests {
    let older = Date(timeIntervalSince1970: 10)
    let newer = Date(timeIntervalSince1970: 20)

    @Test func defaultsAndCustomizedValuesRoundTrip() throws {
        let defaults = PlatformAppearanceSnapshot()
        #expect(defaults.gridDensity == .standard)
        #expect(defaults.cardAspect == .classic)
        #expect(defaults.globalBackground == .systemSurface)
        #expect(defaults.metrics(for: .tv).columns == 4)
        #expect(try PlatformAppearanceSnapshot.decode(JSONEncoder().encode(defaults)) == defaults)

        var customized = defaults
        customized.globalBackground = .defaultAsset
        customized.cardOverrides["fixture.alpha"] = .init(
            pluginId: "fixture.alpha", logoMode: .monogramBadge(text: "甲乙", tintHex: "#347B9E"),
            titleVisibility: .always, backgroundOverride: .preset(.ocean), spansTwoColumns: true, updatedAt: newer
        )
        customized.idiomMetrics[.mac] = .init(useCustomMetrics: true, columns: 5, cardHeight: 140, cornerRadius: 19)
        customized.idiomUpdatedAt[.mac] = newer
        customized.resetTombstones["fixture.beta"] = older
        #expect(try PlatformAppearanceSnapshot.decode(JSONEncoder().encode(customized)) == customized)

        let shortHex = try #require(PlatformRGBAColor(hex: "#3aF"))
        #expect(shortHex.red == Double(0x33) / 255)
        #expect(shortHex.blue == 1)
        #expect(PlatformRGBAColor(hex: "347B9E80")?.alpha == Double(0x80) / 255)
        #expect(PlatformRGBAColor(hex: "12ZZ34") == nil)
    }

    @Test(arguments: PlatformDeviceIdiom.allCases)
    func customMetricsClampPerIdiom(_ idiom: PlatformDeviceIdiom) {
        let large = PlatformIdiomCustomMetrics(useCustomMetrics: true, columns: 50, cardHeight: 1_000, cornerRadius: 100)
            .clamped(for: idiom)
        let small = PlatformIdiomCustomMetrics(columns: -4, cardHeight: 0, cornerRadius: -1)
            .clamped(for: idiom)
        #expect(large == .init(useCustomMetrics: true, columns: idiom.columnRange.upperBound,
                              cardHeight: idiom.cardHeightRange.upperBound, cornerRadius: idiom.cornerRadiusRange.upperBound))
        #expect(small == .init(columns: idiom.columnRange.lowerBound, cardHeight: idiom.cardHeightRange.lowerBound,
                              cornerRadius: idiom.cornerRadiusRange.lowerBound))
        let nonFinite = PlatformIdiomCustomMetrics(columns: idiom.defaultMetrics.columns, cardHeight: .nan, cornerRadius: .infinity)
        #expect(nonFinite.clamped(for: idiom) == idiom.defaultMetrics)
    }

    @Test func initialSyncPreservesLegacyBackgroundStoredLocallyOrInCloud() {
        let defaults = PlatformAppearanceSnapshot()
        var legacy = defaults
        legacy.globalBackground = .defaultAsset

        let missing = PlatformAppearanceCloudPayload(snapshot: defaults, systemFields: nil)
        let existing = PlatformAppearanceCloudPayload(snapshot: legacy, systemFields: Data([1]))
        #expect(missing.merged(with: legacy).globalBackground == .defaultAsset)
        #expect(existing.merged(with: defaults).globalBackground == .defaultAsset)
    }

    @Test func mergesGlobalAndPerIdiomUpdatesIndependently() {
        var local = PlatformAppearanceSnapshot()
        local.globalUpdatedAt = newer
        local.gridDensity = .compact
        local.globalBackground = .systemSurface
        let phone = PlatformIdiomCustomMetrics(useCustomMetrics: true, columns: 3, cardHeight: 86, cornerRadius: 22)
        local.idiomMetrics[.phone] = phone
        local.idiomUpdatedAt[.phone] = newer
        local.idiomUpdatedAt[.mac] = newer

        var remote = PlatformAppearanceSnapshot()
        remote.globalUpdatedAt = older
        remote.globalBackground = .defaultAsset
        remote.idiomMetrics[.phone] = .init(columns: 1, cardHeight: 130, cornerRadius: 12)
        remote.idiomUpdatedAt[.phone] = older
        let pad = PlatformIdiomCustomMetrics(useCustomMetrics: true, columns: 4, cardHeight: 122, cornerRadius: 23)
        remote.idiomMetrics[.pad] = pad
        remote.idiomUpdatedAt[.pad] = older
        remote.idiomMetrics[.mac] = .init(useCustomMetrics: true, columns: 2, cardHeight: 160, cornerRadius: 12)
        remote.idiomUpdatedAt[.mac] = older

        let result = PlatformAppearanceSyncMerge.merge(local: local, remote: remote)
        #expect(result.metrics(for: .phone) == phone)
        #expect(result.metrics(for: .pad) == pad)
        #expect(result.metrics(for: .mac) == PlatformDeviceIdiom.mac.defaultMetrics)
        #expect(result.idiomUpdatedAt[.mac] == newer)
        #expect(result.gridDensity == .compact)
        #expect(result.globalBackground == .systemSurface)
    }

    @Test func winningTombstoneRemovesCardAtEqualTimeAndNewerCardCanBeRecreated() {
        var local = PlatformAppearanceSnapshot()
        local.cardOverrides["fixture.alpha"] = .init(pluginId: "fixture.alpha", spansTwoColumns: true, updatedAt: newer)
        local.resetTombstones["fixture.beta"] = older
        var remote = PlatformAppearanceSnapshot()
        remote.resetTombstones["fixture.alpha"] = newer
        remote.cardOverrides["fixture.beta"] = .init(pluginId: "fixture.beta", titleVisibility: .hidden, updatedAt: newer)

        let merged = PlatformAppearanceSyncMerge.merge(local: local, remote: remote)
        #expect(merged.cardOverrides["fixture.alpha"] == nil)
        #expect(merged.resetTombstones["fixture.alpha"] == newer)
        #expect(merged.cardOverrides["fixture.beta"]?.titleVisibility == .hidden)
        #expect(merged.resetTombstones["fixture.beta"] == nil)
        #expect(PlatformAppearanceSyncMerge.merge(local: merged, remote: local) == merged)
    }

    @Test @MainActor func globalResetAlsoCoversOlderCardsThatWereOnlyInTheCloud() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PlatformAppearanceStore(directory: directory)
        await store.ready()
        store.updateGlobal(\.gridDensity, to: .compact)
        #expect(store.snapshot.gridDensity == .compact)
        store.updateMetrics(.init(useCustomMetrics: true, columns: 3, cardHeight: 100, cornerRadius: 28), for: .phone)
        #expect(store.snapshot.cardCornerRadius(for: .phone) == 28)
        store.resetAll(defaultOrder: ["fixture.beta", "fixture.alpha"])
        var remote = PlatformAppearanceSnapshot()
        remote.cardOverrides["fixture.gamma"] = .init(pluginId: "fixture.gamma", spansTwoColumns: true, updatedAt: older)
        remote.orderedPluginIds = ["fixture.alpha", "fixture.gamma"]
        remote.orderUpdatedAt = older
        let merged = PlatformAppearanceSyncMerge.merge(local: store.snapshot, remote: remote)
        #expect(merged.cardOverrides.isEmpty)
        #expect(merged.gridDensity == .standard)
        #expect(merged.cardCornerRadius(for: .phone) == PlatformDeviceIdiom.phone.defaultMetrics.cornerRadius)
        #expect(merged.orderedPluginIds == ["fixture.beta", "fixture.alpha", "fixture.gamma"])
        try await store.flush()
    }

    @Test func newerOrderWinsAndUnlistedPlatformsAppendInOriginalOrder() {
        var local = PlatformAppearanceSnapshot()
        local.orderedPluginIds = ["fixture.beta", "fixture.alpha", "fixture.beta"]
        local.orderUpdatedAt = newer
        var remote = PlatformAppearanceSnapshot()
        remote.orderedPluginIds = ["fixture.alpha", "fixture.gamma"]
        remote.orderUpdatedAt = older

        struct Platform { let id: String }
        let installed = ["fixture.new-b", "fixture.alpha", "fixture.new-a", "fixture.beta"].map(Platform.init)
        let merged = PlatformAppearanceSyncMerge.merge(local: local, remote: remote)
        #expect(merged.orderedPluginIds == ["fixture.beta", "fixture.alpha", "fixture.gamma"])
        #expect(merged.ordered(installed, id: \.id).map(\.id) == ["fixture.beta", "fixture.alpha", "fixture.new-b", "fixture.new-a"])
    }

    @Test func phoneDensityRetainsItsColumnCounts() {
        for (density, expected) in zip([PlatformGridDensity.comfortable, .standard, .compact], [1, 2, 3]) {
            #expect(density.columns(for: .phone, availableWidth: 350, spacing: 16) == expected)
        }
    }

    @Test func regularWidthDensityAdaptsToAvailableSpace() {
        for width in [540.0, 629, 794] {
            let columns = PlatformGridDensity.standard.columns(for: .pad, availableWidth: width, spacing: 16)
            #expect(columns == (width == 540 ? 2 : 3))
            #expect((width - Double(columns - 1) * 16) / Double(columns) >= 188)
        }
        for containerWidth in [867.0, 951, 874, 1194, 1366] {
            let availableWidth = containerWidth - 40
            #expect(PlatformGridDensity.comfortable.columns(for: .pad, availableWidth: availableWidth, spacing: 16) == 3)
            #expect(PlatformGridDensity.standard.columns(for: .pad, availableWidth: availableWidth, spacing: 16) == 4)
            #expect(PlatformGridDensity.compact.columns(for: .pad, availableWidth: availableWidth, spacing: 16) == 5)
        }
        let planner = PlatformGridLayoutPlanner(containerWidth: 867, columnsCount: 4, spacing: 16, horizontalPadding: 20)
        #expect(planner.unitWidth == 194.75)
        #expect(abs(planner.unitWidth * PlatformCardAspectPreset.classic.heightToWidth - 116.85) < 0.000_001)
    }

    @Test func regularDensityOrderingHoldsAcrossWidthsAndInvalidInputs() {
        for width in [Double.nan, .infinity, -.infinity, -1, 0, 143, 188, 300, 540, 629, 794, 827, 911, 1326, 10_000] {
            let counts = [PlatformGridDensity.comfortable, .standard, .compact].map {
                $0.columns(for: .pad, availableWidth: width, spacing: 16)
            }
            #expect(1 <= counts[0] && counts[0] <= counts[1] && counts[1] <= counts[2])
            #expect(counts[2] <= PlatformDeviceIdiom.pad.columnRange.upperBound)
        }
    }

    @Test func fourColumnSpansAlignAndPreserveOrderAcrossRows() throws {
        let planner = PlatformGridLayoutPlanner(containerWidth: 867, columnsCount: 4, spacing: 16, horizontalPadding: 20)
        let slots = planner.placements(spansTwoColumns: [false, false, false, true, false, false, false])
        #expect(slots.map(\.row) == [0, 0, 0, 1, 1, 1, 2])
        #expect(slots.map(\.column) == [0, 1, 2, 0, 2, 3, 0])
        #expect(slots[3].width == 2 * planner.unitWidth + 16)
        #expect(slots[3].x == slots[0].x)
        #expect(abs(slots[3].x + slots[3].width - slots[1].x - slots[1].width) < 0.000_001)
        #expect(abs(slots[3].x + slots[3].width + 16 - slots[4].x) < 0.000_001)
    }

    #if !os(tvOS)
    @Test @MainActor func unspecifiedGridProposalUsesEachIdiomDefaultWidth() throws {
        for idiom in [PlatformDeviceIdiom.phone, .pad, .mac] {
            let layout = PlatformAppearanceGridLayout(idiom: idiom, density: .standard, aspect: .classic,
                                                      metrics: idiom.defaultMetrics, spacing: 16, horizontalPadding: 20)
            let renderer = ImageRenderer(content: layout { Color.red })
            renderer.scale = 1
            renderer.proposedSize = .unspecified
            let image = try #require(renderer.cgImage)
            let unitWidth = idiom == .mac ? 220 : 188
            let columns = idiom.defaultMetrics.columns
            #expect(image.width == 40 + (columns - 1) * 16 + columns * unitWidth)
        }
    }
    #endif

    @Test func twoColumnSlotsAlignWithTwoAdjacentSinglesAndWrapWithoutReordering() throws {
        let planner = PlatformGridLayoutPlanner(containerWidth: 1_010, columnsCount: 3, spacing: 16, horizontalPadding: 20)
        let placements = planner.placements(spansTwoColumns: [false, false, true, false, false])
        #expect(placements.map(\.row) == [0, 0, 1, 1, 2])
        #expect(placements.map(\.column) == [0, 1, 0, 2, 0])
        #expect(placements.map(\.span) == [1, 1, 2, 1, 1])
        let left = try #require(placements.first)
        let right = placements[1]
        let wide = placements[2]
        #expect(wide.x == left.x)
        #expect(abs(wide.x + wide.width - (right.x + right.width)) < 0.000_001)
        #expect(wide.width == 2 * planner.unitWidth + 16)
        #expect(abs(placements[3].x + placements[3].width - 990) < 0.000_001)

        let single = PlatformGridLayoutPlanner(containerWidth: 320, columnsCount: 1, spacing: 16, horizontalPadding: 16)
        #expect(single.placements(spansTwoColumns: [true, false]).map(\.width) == [288, 288])
    }
}
