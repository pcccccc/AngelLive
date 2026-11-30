import Foundation

extension RoomPlaybackResolver {
    /// 首次进房使用；续播和恢复继续使用 automaticSelection 保持当前档位。
    public static func initialSelection(
        in playArgs: [LiveQualityModel],
        preferredCdnIndex: Int,
        preference: DefaultPlaybackQuality
    ) -> (cdnIndex: Int, qualityIndex: Int) {
        let fallback = automaticSelection(
            in: playArgs,
            preferredCdnIndex: preferredCdnIndex,
            preferredQualityIndex: 0
        )
        guard !playArgs.isEmpty else { return fallback }

        let preferred = min(max(0, preferredCdnIndex), playArgs.count - 1)
        let cdnIndices = [preferred] + playArgs.indices.filter { $0 != preferred }
        for cdnIndex in cdnIndices {
            let qualities = playArgs[cdnIndex].qualitys
            let available = qualities.indices.filter { !isLocked(qualities[$0]) && isInitialQualityAvailable(qualities[$0]) }
            guard let first = available.first else { continue }

            if preference == .highest {
                var bestIndex = first
                var bestPixelCount = 0
                for index in available {
                    // 未知尺寸可能比后续任何一档都高。只比较它之前的连续可比前缀。
                    guard let size = trustedResolution(for: qualities[index]) else { break }
                    if size.pixelCount > bestPixelCount {
                        bestIndex = index
                        bestPixelCount = size.pixelCount
                    }
                }
                return (cdnIndex, bestIndex)
            }

            var seenTitles = Set<String>()
            var candidates = available.filter { index in
                let quality = qualities[index]
                let title = normalizedQualityTitle(quality.title)
                // 无名称的条目没有足够信息判断是否属于同档，不能因 qn=0 合并。
                return title.isEmpty || seenTitles.insert(title).inserted
            }
            let resolutions = candidates.map { standardResolution(in: qualities[$0].title)?.height }
            let levels = candidates.map { namedQualityRank(qualities[$0].title) }
            let ranks: [Int]?
            if resolutions.allSatisfy({ $0 != nil }) {
                ranks = resolutions.compactMap { $0 }
            } else if levels.allSatisfy({ $0 != nil }) {
                ranks = levels.compactMap { $0 }
            } else {
                ranks = nil
            }
            // 整条线路有同类信号才排序；未知或混合信号保持插件顺序。
            if let ranks {
                candidates = zip(candidates, ranks).sorted {
                    $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1
                }.map { $0.0 }
            }
            let position = preference == .balanced ? candidates.count / 2 : candidates.count - 1
            return (cdnIndex, candidates[position])
        }
        return fallback
    }

    private static func isInitialQualityAvailable(_ quality: LiveQualityDetail) -> Bool {
        if requiresRefreshOnSelect(quality) { return true }
        guard let url = playableURL(for: quality), let scheme = url.scheme, !scheme.isEmpty else { return false }
        if scheme.lowercased() == "http" || scheme.lowercased() == "https" {
            return url.host?.isEmpty == false
        }
        return true
    }

    private static func normalizedQualityTitle(_ title: String) -> String {
        title.lowercased()
            .replacingOccurrences(of: "(?<![a-z0-9])(hls|flv|dash)(?![a-z0-9])", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\(\\s*\\)|\\[\\s*\\]|（\\s*）", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "-_/|")))
    }

    private static func trustedResolution(for quality: LiveQualityDetail) -> LiveVideoResolution? {
        if let size = LiveVideoResolution.declared(width: quality.width, height: quality.height, resolution: quality.resolution) {
            return size
        }
        if let hints = quality.playbackHints,
           let size = LiveVideoResolution.declared(width: hints.width, height: hints.height, resolution: hints.resolution) {
            return size
        }
        if let context = quality.requestContext,
           let size = LiveVideoResolution.declared(
               width: context["width"].flatMap(Int.init), height: context["height"].flatMap(Int.init),
               resolution: context["resolution"]
           ) {
            return size
        }
        let title = quality.title
        if let range = title.range(
            of: #"(?<![a-zA-Z0-9×.])(?<!\B[+-])[0-9]+\s*[xX×]\s*[0-9]+(?![a-zA-Z0-9×]|\.[0-9])"#,
            options: .regularExpression
        ), let size = LiveVideoResolution(String(title[range])) {
            return size
        }
        return standardResolution(in: title)
    }

    private static func standardResolution(in title: String) -> LiveVideoResolution? {
        let normalized = title.lowercased()
        let sizes = [
            ("360p", 640, 360), ("480p", 854, 480), ("540p", 960, 540), ("720p", 1280, 720),
            ("1080p", 1920, 1080), ("1440p", 2560, 1440), ("2160p", 3840, 2160),
            ("2k", 2560, 1440), ("4k", 3840, 2160)
        ]
        for (label, width, height) in sizes {
            if normalized.range(of: "(?<![a-z0-9])\(label)(?![a-z0-9])", options: .regularExpression) != nil {
                return LiveVideoResolution(width: width, height: height)
            }
        }
        return nil
    }

    private static func namedQualityRank(_ title: String) -> Int? {
        for (label, rank) in [("原画", 5), ("蓝光", 4), ("超清", 3), ("高清", 2), ("标清", 1), ("流畅", 0)] {
            if title.contains(label) { return rank }
        }
        return nil
    }
}
