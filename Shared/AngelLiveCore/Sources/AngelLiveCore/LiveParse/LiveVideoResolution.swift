import Foundation

/// Pixel dimensions of a single video rendition, in its declared orientation.
public struct LiveVideoResolution: Equatable, Sendable {
    public let width: Int
    public let height: Int

    var pixelCount: Int { width * height }

    static func validDimension(_ value: Int?) -> Int? {
        // Exclude placeholder sizes. The upper bound includes 16K video and keeps area arithmetic exact.
        guard let value, (16...16_384).contains(value) else { return nil }
        return value
    }

    init?(width: Int?, height: Int?) {
        guard let width = Self.validDimension(width), let height = Self.validDimension(height) else { return nil }
        self.width = width
        self.height = height
    }

    init?(_ text: String) {
        guard let match = text.wholeMatch(of: /\s*([0-9]+)\s*[xX×]\s*([0-9]+)\s*/) else { return nil }
        self.init(width: Int(match.1), height: Int(match.2))
    }

    static func declared(width: Int?, height: Int?, resolution: String?) -> Self? {
        Self(width: width, height: height) ?? resolution.flatMap(Self.init)
    }
}
