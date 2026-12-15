//
//  SemverCompare.swift
//  AngelLiveCore
//
//  语义化版本比较工具，统一各处重复实现。
//

import Foundation

/// 比较两个语义化版本号字符串（如 "1.2.3"、"2.0.7-beta.1"）。
/// - Returns: 负数表示 lhs < rhs，0 表示相等，正数表示 lhs > rhs。
public func semverCompare(_ lhs: String, _ rhs: String) -> Int {
    func parse(_ text: String) -> (core: [Int], prerelease: [Substring]) {
        let withoutBuild = text.prefix { $0 != "+" }
        guard !withoutBuild.isEmpty else { return ([], []) }
        let components = withoutBuild.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let core = (components.first ?? "").split(separator: ".").map { Int($0) ?? 0 }
        let prerelease: [Substring]
        if components.count > 1, !components[1].isEmpty {
            prerelease = components[1].split(separator: ".", omittingEmptySubsequences: false)
        } else {
            prerelease = []
        }
        return (core, prerelease)
    }

    let left = parse(lhs)
    let right = parse(rhs)
    let coreCount = max(3, left.core.count, right.core.count)
    for index in 0..<coreCount {
        let a = left.core.indices.contains(index) ? left.core[index] : 0
        let b = right.core.indices.contains(index) ? right.core[index] : 0
        if a != b {
            return a < b ? -1 : 1
        }
    }

    if left.prerelease.isEmpty != right.prerelease.isEmpty {
        return left.prerelease.isEmpty ? 1 : -1
    }
    for (a, b) in zip(left.prerelease, right.prerelease) where a != b {
        let aIsNumeric = !a.isEmpty && a.allSatisfy(\.isASCIIWholeNumber)
        let bIsNumeric = !b.isEmpty && b.allSatisfy(\.isASCIIWholeNumber)
        if aIsNumeric != bIsNumeric {
            return aIsNumeric ? -1 : 1
        }
        if aIsNumeric {
            let aTrimmed = a.drop { $0 == "0" }
            let bTrimmed = b.drop { $0 == "0" }
            if aTrimmed.count != bTrimmed.count {
                return aTrimmed.count < bTrimmed.count ? -1 : 1
            }
            if aTrimmed != bTrimmed {
                return aTrimmed < bTrimmed ? -1 : 1
            }
        } else {
            return a < b ? -1 : 1
        }
    }
    if left.prerelease.count != right.prerelease.count {
        return left.prerelease.count < right.prerelease.count ? -1 : 1
    }
    return 0
}

private extension Character {
    var isASCIIWholeNumber: Bool {
        isASCII && isWholeNumber
    }
}
