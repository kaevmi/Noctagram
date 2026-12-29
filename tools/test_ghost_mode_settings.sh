#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d /private/tmp/noctagram-ghost-settings.XXXXXX)"
trap 'rm -rf "$out"' EXIT
developer="$(xcode-select -p)/Platforms/MacOSX.platform/Developer"
# Compile the production Foundation-only settings directly, without changing bazel-bin's app link.
xcrun swiftc -module-cache-path "$out/cache" -swift-version 5 -emit-library -emit-module -module-name SGAppGroupIdentifier \
  Swiftgram/SGAppGroupIdentifier/Sources/SGAppGroupIdentifier.swift -o "$out/libSGAppGroupIdentifier.dylib" -emit-module-path "$out/SGAppGroupIdentifier.swiftmodule"
xcrun swiftc -module-cache-path "$out/cache" -swift-version 5 -warnings-as-errors -emit-library -emit-module -module-name SGSimpleSettings \
  -I "$out" -L "$out" -lSGAppGroupIdentifier -Xlinker -rpath -Xlinker "$out" \
  Swiftgram/SGSimpleSettings/Sources/GhostModeSettings.swift -o "$out/libSGSimpleSettings.dylib" -emit-module-path "$out/SGSimpleSettings.swiftmodule"
xcrun swiftc -module-cache-path "$out/cache" -swift-version 5 \
  -I "$developer/usr/lib" -F "$developer/Library/Frameworks" -L "$developer/usr/lib" \
  -I "$out" -L "$out" -lSGSimpleSettings -lSGAppGroupIdentifier \
  -Xlinker -rpath -Xlinker "$out" Tests/GhostModeSettings/main.swift -o "$out/GhostModeSettingsTests"
DYLD_LIBRARY_PATH="$developer/usr/lib" \
DYLD_FRAMEWORK_PATH="$developer/Library/Frameworks:$developer/Library/PrivateFrameworks" \
  "$out/GhostModeSettingsTests"
