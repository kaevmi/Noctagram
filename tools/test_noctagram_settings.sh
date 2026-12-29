#!/bin/bash
set -euo pipefail

# Leave bazel-bin pointing at the iOS app. Run the host XCTest executable
# directly so macOS does not strip the selected Xcode's library paths.
bazel=./build-input/bazel-9.2.0-darwin-arm64
package=submodules/TelegramUI/Components/Settings/SettingsModel
developer="$(xcode-select -p)/Platforms/MacOSX.platform/Developer"
"$bazel" build --symlink_prefix=/ "//$package:SettingsModelTests"
bin="$("$bazel" info bazel-bin)"
DYLD_LIBRARY_PATH="$developer/usr/lib" \
DYLD_FRAMEWORK_PATH="$developer/Library/Frameworks:$developer/Library/PrivateFrameworks" \
  "$bin/$package/SettingsModelTests.xctest/Contents/MacOS/SettingsModelTests"
