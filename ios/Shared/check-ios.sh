#!/bin/bash
# Type-checks the shared code for the iPhone.
cd "$(dirname "$0")"
xcrun --sdk iphoneos swiftc -typecheck -swift-version 5 -target arm64-apple-ios27.0 -module-name DiveKit $(find DiveKit iOS -name '*.swift') 2>&1 | grep -E ': error:' | sort -u | cut -c1-230 | head -${1:-30}
