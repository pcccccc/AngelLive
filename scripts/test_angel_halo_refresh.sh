#!/bin/sh
set -eu
cd "$(git rev-parse --show-toplevel)"
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/angel-halo-tests.XXXXXX")
trap 'rm -rf "$test_dir"' EXIT

# UIRefreshControl 需要真正的窗口才能进入刷新态。只连接离屏场景，不显示窗口。
app="$test_dir/HaloTests.app/Contents"
mkdir -p "$app/MacOS"
plist="$app/Info.plist"
plutil -create xml1 "$plist"
plutil -insert CFBundleIdentifier -string invalid.example.HaloTests "$plist"
plutil -insert CFBundleName -string HaloTests "$plist"
plutil -insert CFBundleExecutable -string HaloTests "$plist"
plutil -insert CFBundlePackageType -string APPL "$plist"
plutil -insert LSUIElement -bool true "$plist"
plutil -insert UIApplicationSceneManifest -json '{"UIApplicationSupportsMultipleScenes":false,"UISceneConfigurations":{}}' "$plist"

sdk=$(xcrun --sdk macosx --show-sdk-path)
support="$sdk/System/iOSSupport"
assets=Shared/SharedAssets/Sources/SharedAssets
set -- -swift-version 6 -parse-as-library -target "$(uname -m)-apple-ios17.0-macabi" -sdk "$sdk" \
    -F "$support/System/Library/Frameworks" -I "$support/usr/include" -L "$support/usr/lib"
xcrun swiftc "$@" -module-name AngelLiveCore -emit-module -emit-object \
    -emit-module-path "$test_dir/AngelLiveCore.swiftmodule" -o "$test_dir/theme.o" \
    scripts/tests/AngelHaloAppearanceFixture.swift
xcrun swiftc "$@" -module-name SharedAssets -emit-module -emit-object -whole-module-optimization \
    -emit-module-path "$test_dir/SharedAssets.swiftmodule" -o "$test_dir/halo.o" \
    "$assets/AngelHaloRefreshPhysics.swift" "$assets/AngelHaloRefreshView.swift" \
    "$assets/AngelHaloRefreshControlDecoration.swift"
# 与探针同一文件作用域，按 updateUIView 的顺序绑定 fileprivate 引用。
cat iOS/AngelLive/AngelLive/Components/AngelHaloRefreshIndicator.swift \
    scripts/tests/AngelHaloRefreshTests.swift > "$test_dir/Runner.swift"
xcrun swiftc "$@" -default-isolation MainActor -I "$test_dir" "$test_dir/theme.o" "$test_dir/halo.o" \
    "$test_dir/Runner.swift" -o "$app/MacOS/HaloTests"
"$app/MacOS/HaloTests"
