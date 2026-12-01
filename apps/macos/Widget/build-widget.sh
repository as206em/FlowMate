#!/bin/bash
# Builds the desktop widget extension (FlowMateWidget.appex) without an Xcode project
# and drops it into an app bundle's Contents/PlugIns. build-app.sh calls it before signing the app.
#
#   Widget/build-widget.sh <app bundle> <app bundle id> <version> <build number> <sign identity> <app group> <url scheme> \
#       <app name> <channel> <build label>
#
# Steps Xcode would do for a widget target: compile (macOS 14+, app-extension safe), extract the
# App Intents metadata the widget's buttons need, write Info.plist, sign sandboxed.
set -e
cd "$(dirname "$0")/.."

APP_BUNDLE="$1"; APP_BUNDLE_ID="$2"; VERSION="$3"; BUILD_NUMBER="$4"; SIGN_IDENTITY="$5"; APP_GROUP="$6"; URL_SCHEME="$7"
APP_NAME="${8:-FlowMate}"; CHANNEL="${9:-production}"; BUILD_LABEL="${10}"
NAME="FlowMateWidget"
APPEX="$APP_BUNDLE/Contents/PlugIns/$NAME.appex"
WORK=".build/widget"
SDK=$(xcrun --show-sdk-path --sdk macosx)
SWIFTC=$(xcrun --find swiftc)
TOOLCHAIN=$(dirname "$(dirname "$(dirname "$SWIFTC")")")
TARGET="$(uname -m)-apple-macos14.0"
# UNIVERSAL=1 (as for the app): arm64 and x86_64 in one binary
if [ -n "$UNIVERSAL" ]; then ARCHS=(arm64 x86_64); else ARCHS=("$(uname -m)"); fi

echo "Building widget extension..."
rm -rf "$WORK" "$APPEX"
mkdir -p "$WORK" "$APPEX/Contents/MacOS" "$APPEX/Contents/Resources"

# The protocols whose conformances App Intents needs as compile-time constant values
cat > "$WORK/protocols.json" << 'EOF'
["AppIntent","EntityQuery","AppEntity","TransientEntity","AppEnum","AppShortcutProviding","AppShortcutsProvider","AnyResolverProviding","AppIntentsPackage","DynamicOptionsProvider","_IntentValueRepresentable","IntentValueQuery","Resolver","WidgetConfigurationIntent","ControlConfigurationIntent"]
EOF

# The snapshot format is shared with the app (Sources/Shared)
SOURCES=("$PWD"/Widget/*.swift "$PWD"/Sources/Shared/*.swift)
# One compile per architecture; the first also writes the constant values App Intents reads
SLICES=()
for ARCH in "${ARCHS[@]}"; do
    CONST_FLAGS=()
    if [ ${#SLICES[@]} -eq 0 ]; then
        TARGET="$ARCH-apple-macos14.0"
        CONST_FLAGS=(-emit-const-values-path "$WORK/$NAME.swiftconstvalues"
                     -Xfrontend -const-gather-protocols-file -Xfrontend "$WORK/protocols.json")
    fi
    xcrun swiftc -O -wmo -target "$ARCH-apple-macos14.0" -sdk "$SDK" -parse-as-library -application-extension \
        -module-name "$NAME" \
        -Xlinker -e -Xlinker _NSExtensionMain \
        "${CONST_FLAGS[@]}" \
        "${SOURCES[@]}" -o "$WORK/$NAME-$ARCH"
    SLICES+=("$WORK/$NAME-$ARCH")
done
lipo -create "${SLICES[@]}" -output "$APPEX/Contents/MacOS/$NAME"

printf '%s\n' "${SOURCES[@]}" > "$WORK/sources.txt"
echo "$PWD/$WORK/$NAME.swiftconstvalues" > "$WORK/constvals.txt"
# The widget's buttons don't work without this metadata, so a failure here fails the build
if ! xcrun appintentsmetadataprocessor --quiet-warnings \
    --output "$APPEX/Contents/Resources" --toolchain-dir "$TOOLCHAIN" --module-name "$NAME" \
    --sdk-root "$SDK" --xcode-version "$(xcodebuild -version | sed -n 's/Build version //p')" \
    --platform-family macOS --deployment-target 14.0 --target-triple "$TARGET" \
    --source-file-list "$WORK/sources.txt" --swift-const-vals-list "$WORK/constvals.txt" \
    --binary-file "$APPEX/Contents/MacOS/$NAME" > "$WORK/appintents.log" 2>&1; then
    cat "$WORK/appintents.log"
    echo "App Intents metadata extraction failed"; exit 1
fi
if [ ! -s "$APPEX/Contents/Resources/Metadata.appintents/extract.actionsdata" ]; then
    cat "$WORK/appintents.log"
    echo "No App Intents metadata: the widget's buttons wouldn't work"; exit 1
fi

cat > "$APPEX/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>$NAME</string>
    <key>CFBundleIdentifier</key>
    <string>$APP_BUNDLE_ID.widget</string>
    <key>CFBundleName</key>
    <string>$NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>
    <string>XPC!</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>FlowMateAppGroup</key>
    <string>$APP_GROUP</string>
    <key>FlowMateURLScheme</key>
    <string>$URL_SCHEME</string>
    <key>FlowMateChannel</key>
    <string>$CHANNEL</string>
    <key>BuildLabel</key>
    <string>$BUILD_LABEL</string>
    <key>NSExtension</key>
    <dict>
        <key>NSExtensionPointIdentifier</key>
        <string>com.apple.widgetkit-extension</string>
    </dict>
</dict>
</plist>
EOF

# Widget extensions must run sandboxed; the App Group is the folder it shares with the app
cat > "$WORK/entitlements.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.app-sandbox</key>
    <true/>
    <key>com.apple.security.application-groups</key>
    <array>
        <string>$APP_GROUP</string>
    </array>
</dict>
</plist>
EOF

SIGN_FLAGS=(--force --sign "$SIGN_IDENTITY")
case "$SIGN_IDENTITY" in "Developer ID"*) SIGN_FLAGS+=(--options runtime --timestamp) ;; esac
codesign "${SIGN_FLAGS[@]}" --entitlements "$WORK/entitlements.plist" "$APPEX"
echo "Widget extension: $APPEX"
