#!/bin/sh
set -eu
cd "$(git rev-parse --show-toplevel)"
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/room-grid-tests.XXXXXX")
trap 'rm -rf "$test_dir"' EXIT

# 在本机用 Mac Catalyst 的 UIKit 排版，直接编译宿主使用的度量和布局，无需启动应用或模拟器。
sdk=$(xcrun --sdk macosx --show-sdk-path)
support="$sdk/System/iOSSupport"
set -- -swift-version 6 -parse-as-library -target "$(uname -m)-apple-ios17.0-macabi" -sdk "$sdk" \
    -F "$support/System/Library/Frameworks" -I "$support/usr/include" -L "$support/usr/lib"
xcrun swiftc "$@" -module-name AngelLiveCore -emit-module -emit-object \
    -emit-module-path "$test_dir/AngelLiveCore.swiftmodule" -o "$test_dir/metrics.o" \
    Shared/AngelLiveCore/Sources/AngelLiveCore/PlatformAppearance/PosterGridMetrics.swift
xcrun swiftc "$@" -default-isolation MainActor -I "$test_dir" "$test_dir/metrics.o" \
    iOS/AngelLive/AngelLive/Common/Constants.swift \
    iOS/AngelLive/AngelLive/Views/UIKit/RoomGridLayout.swift \
    scripts/tests/RoomGridLayoutTests.swift -o "$test_dir/room-grid-tests"
"$test_dir/room-grid-tests"
