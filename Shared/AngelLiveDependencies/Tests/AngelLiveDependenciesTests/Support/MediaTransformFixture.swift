#if canImport(KSPlayer)
import AngelLiveCore
import Foundation
import Testing

enum MediaTransformFixture {
    static func transform(seed: UInt32 = 0x12345678) throws -> LiveMediaTransform {
        try LiveMediaTransform(
            scope: LiveTransformScope(offsetInPeriod: 0, lengthPerPeriod: 16, periodBytes: 188, periodCount: 0),
            keygen: LiveKeygenSpec(seed: seed, saltBias: 1, saltMultiplier: 0x9E3779B9,
                shiftLeftA: 13, shiftRight: 17, shiftLeftB: 5,
                zeroState: 0x6D2B79F5, zeroKeyByte: 0xA5, resetPerPeriod: true)
        )
    }

    static func url(_ name: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: nil))
    }
}
#endif
