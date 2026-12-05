#!/bin/sh
set -eu
repo_root=$(git rev-parse --show-toplevel)
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/category-paging-tests.XXXXXX")
trap 'rm -rf "$test_dir"' EXIT
xcrun swiftc -j 4 -swift-version 6 -default-isolation MainActor \
    "$repo_root/iOS/AngelLive/AngelLive/FullUI/Views/UIKit/CategoryPagingPosition.swift" \
    "$repo_root/scripts/tests/CategoryPagingTests.swift" \
    -o "$test_dir/category-paging-tests"
"$test_dir/category-paging-tests"
