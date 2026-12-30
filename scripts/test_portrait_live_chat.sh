#!/bin/sh
set -eu
cd "$(git rev-parse --show-toplevel)"
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/portrait-chat-tests.XXXXXX")
trap 'rm -rf "$test_dir"' EXIT

# Like the refresh regression, connect a hidden Catalyst window without starting a simulator.
app="$test_dir/ChatTests.app/Contents"
mkdir -p "$app/MacOS"
plist="$app/Info.plist"
plutil -create xml1 "$plist"
plutil -insert CFBundleIdentifier -string invalid.example.ChatTests "$plist"
plutil -insert CFBundleName -string ChatTests "$plist"
plutil -insert CFBundleExecutable -string ChatTests "$plist"
plutil -insert CFBundlePackageType -string APPL "$plist"
plutil -insert LSUIElement -bool true "$plist"
plutil -insert UIApplicationSceneManifest -json '{"UIApplicationSupportsMultipleScenes":false,"UISceneConfigurations":{}}' "$plist"

sdk=$(xcrun --sdk macosx --show-sdk-path)
support="$sdk/System/iOSSupport"
set -- -swift-version 6 -parse-as-library -target "$(uname -m)-apple-ios17.0-macabi" -sdk "$sdk" \
    -F "$support/System/Library/Frameworks" -I "$support/usr/include" -L "$support/usr/lib"
core=Shared/AngelLiveCore/Sources/AngelLiveCore
ios=iOS/AngelLive/AngelLive
sed -n '/^public enum HostContentOrientation:/,/^}/p' "$core/LiveParse/Plugin/LiveParsePluginManifest.swift" > "$test_dir/Orientation.swift"
xcrun swiftc "$@" -module-name AngelLiveCore -emit-module -emit-object -whole-module-optimization \
    -emit-module-path "$test_dir/AngelLiveCore.swiftmodule" -o "$test_dir/core.o" \
    "$test_dir/Orientation.swift" "$core/Playback/PlayerChromeLayoutGeometry.swift" \
    "$core/LiveParse/Danmu/LiveParseDanmakuPlan.swift" "$core/LiveParse/Danmu/DanmakuDisplayMessage.swift" \
    "$core/DanmakuKit/Core/DanmakuContentResolver.swift" "$core/DanmakuKit/Core/DanmakuImageLoader.swift"

# Compile the host's actual history and cell in the probe's file scope, without the video engine.
{
    cat "$ios/Views/Player/ChatTableView.swift"
    echo 'enum AppConstants {'
    sed -n '/^    enum Spacing {/,/^    }/p; /^    enum PlayerUI {/,/^    }/p' "$ios/Common/Constants.swift"
    echo '}'
    sed -n '/^private enum PlayerConstants {/,/^}/p; /^struct LiveChatHistory {/,/^}/p' "$ios/ViewModels/RoomInfoViewModel.swift"
    cat scripts/tests/PortraitLiveChatTests.swift
} > "$test_dir/Runner.swift"
xcrun swiftc "$@" -D DEBUG -default-isolation MainActor -I "$test_dir" "$test_dir/core.o" \
    "$ios/Models/ChatMessage.swift" "$test_dir/Runner.swift" -o "$app/MacOS/ChatTests"
"$app/MacOS/ChatTests"
