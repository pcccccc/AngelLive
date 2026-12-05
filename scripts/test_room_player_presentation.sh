#!/bin/sh
set -eu
repo_root=$(git rev-parse --show-toplevel)
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/room-player-tests.XXXXXX")
trap 'rm -rf "$test_dir"' EXIT
xcrun swiftc -j 4 -swift-version 6 -default-isolation MainActor \
    "$repo_root/iOS/AngelLive/AngelLive/FullUI/Components/RoomPlayerPresentation.swift" \
    "$repo_root/scripts/tests/RoomPlayerPresentationTests.swift" \
    -o "$test_dir/room-player-tests"
"$test_dir/room-player-tests"
