#!/bin/bash

# Build the FlowMate app with icon
set -e
# Always run from apps/macos (paths below are relative to it), wherever the script is called from
cd "$(dirname "$0")"

# Settings (environment variables; the defaults are what a local build uses):
#   CHANNEL            "dev" (default) or "production". A dev build is "FlowMate Dev.app"
#                      (com.asem-mkl.FlowMate.dev): its own data folder (Application Support/
#                      FlowMate Dev), settings, Keychain entry and permissions, no auto-updates, and
#                      it runs next to the released FlowMate without touching it. Only release.yml
#                      builds "production" (FlowMate.app, com.asem-mkl.FlowMate).
#   VERSION            marketing version (default 1.1.0; the release workflow passes the tag)
#   BUILD_NUMBER       CFBundleVersion, must grow with every release (default: timestamp)
#   SIGN_IDENTITY      codesign identity (default: the Developer ID in the keychain, else "FlowMate Dev Certificate")
#   FEED_URL           Sparkle appcast URL
#   SPARKLE_PUBLIC_KEY Sparkle EdDSA public key (default: Resources/SparklePublicKey.txt)
#   UNIVERSAL=1        build for arm64 and x86_64
#   NO_LAUNCH=1        don't quit or open the app (CI)
#   NO_WIDGET=1        leave out the desktop widget (and its App Group and link scheme)
#   BUILD_LABEL        dev builds: the name shown under "FlowMate Dev" (default: the git branch)
# Signing identity: the Developer ID in the keychain when there is one (stable across builds, so
# macOS keeps the Accessibility permission), else the local dev certificate.
if [ -z "$SIGN_IDENTITY" ]; then
    SIGN_IDENTITY=$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -1)
    SIGN_IDENTITY="${SIGN_IDENTITY:-FlowMate Dev Certificate}"
fi
CHANNEL="${CHANNEL:-dev}"
case "$CHANNEL" in
    production)
        APP_NAME="FlowMate"
        BUNDLE_ID="com.asem-mkl.FlowMate"
        FEED_URL="${FEED_URL:-https://as206em.github.io/FlowMate/appcast.xml}"
        SPARKLE_PUBLIC_KEY="${SPARKLE_PUBLIC_KEY:-$(cat Resources/SparklePublicKey.txt 2>/dev/null || true)}"
        ;;
    dev)
        APP_NAME="FlowMate Dev"
        BUNDLE_ID="com.asem-mkl.FlowMate.dev"
        # No update feed: an update from the release feed would replace this build with the
        # production app (the app checks the bundle ID too, see AppChannel)
        FEED_URL=""
        SPARKLE_PUBLIC_KEY=""
        ;;
    *) echo "CHANNEL must be 'dev' or 'production' (got '$CHANNEL')"; exit 1 ;;
esac
APP_BUNDLE="$APP_NAME.app"
# Desktop widget (skip with NO_WIDGET=1). It needs a team ID: the widget and the app share a folder
# through the App Group "<team>.<bundle id>", which only a team-signed build may use, so the release
# and dev builds each get their own. The link scheme opens tasks from the widget; each channel has
# its own so the dev widget never opens the released app.
APP_GROUP=""
URL_SCHEME=""
if [ -z "$NO_WIDGET" ]; then
    # The team is the certificate's OU (not the name's parentheses: an "Apple Development"
    # name carries a personal ID there). A self-signed certificate has none.
    TEAM_ID=$(security find-certificate -c "$SIGN_IDENTITY" -p 2>/dev/null \
        | openssl x509 -noout -subject -nameopt multiline 2>/dev/null \
        | sed -n 's/^ *organizationalUnitName *= *\([A-Z0-9]\{10\}\)$/\1/p' | head -1)
    if [ -n "$TEAM_ID" ]; then
        APP_GROUP="$TEAM_ID.$BUNDLE_ID"
        if [ "$CHANNEL" = production ]; then URL_SCHEME="flowmate"; else URL_SCHEME="flowmate-dev"; fi
    elif [ "$CHANNEL" = production ]; then
        # A release without the widget would quietly drop it for everyone: stop instead
        echo "No team ID in '$SIGN_IDENTITY': a release build needs a Developer ID (or NO_WIDGET=1)"; exit 1
    else
        echo "No team ID in '$SIGN_IDENTITY': building without the desktop widget"
    fi
fi
# The process name too, so quitting one copy never quits the other
EXECUTABLE="$APP_NAME"

if [ -z "$NO_LAUNCH" ]; then
    # Quit this channel's copy only (exact process name: "FlowMate Dev" never matches "FlowMate")
    echo "Stopping any running $APP_NAME..."
    pkill -x "$EXECUTABLE" 2>/dev/null || true
fi

# Get version information
VERSION="${VERSION:-1.1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-$(date +"%Y%m%d%H%M")}"
GIT_HASH=$(git rev-parse --short HEAD 2>/dev/null || echo "unknown")
BUILD_DATE=$(date -u +"%Y-%m-%d %H:%M:%S UTC")
# Dev builds show which session/branch they came from under the app name (BUILD_LABEL overrides):
# "claude/priority-column-lists-bc4525" -> "priority-column-lists"
BUILD_LABEL_PLIST=""
if [ "$CHANNEL" = dev ]; then
    if [ -z "$BUILD_LABEL" ]; then
        BRANCH=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "")
        BUILD_LABEL=$(echo "$BRANCH" | sed -E 's#^claude/##; s#-[0-9a-f]{6}$##')
    fi
    if [ -n "$BUILD_LABEL" ] && [ "$BUILD_LABEL" != HEAD ]; then
        BUILD_LABEL_PLIST="    <key>BuildLabel</key>
    <string>$BUILD_LABEL</string>"
    fi
fi

echo "Building $APP_NAME v$VERSION (Build $BUILD_NUMBER, $BUNDLE_ID)"
echo "Git: $GIT_HASH | Date: $BUILD_DATE"

# Build the release binary
echo "Building release binary..."
BUILD_FLAGS=(-c release)
if [ -n "$UNIVERSAL" ]; then BUILD_FLAGS+=(--arch arm64 --arch x86_64); fi
swift build "${BUILD_FLAGS[@]}"
BIN_DIR=$(swift build "${BUILD_FLAGS[@]}" --show-bin-path)

# Create app bundle structure
echo "Creating app bundle..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"
mkdir -p "$APP_BUNDLE/Contents/Frameworks"

# Copy binary
cp "$BIN_DIR/FlowMate" "$APP_BUNDLE/Contents/MacOS/$EXECUTABLE"

# Embed Sparkle (ditto keeps the framework's symlinks) and let the binary find it
SPARKLE_FRAMEWORK=$(find .build/artifacts -type d -name Sparkle.framework -path "*macos*" | head -1)
if [ -z "$SPARKLE_FRAMEWORK" ]; then echo "Sparkle.framework not found - run 'swift package resolve'"; exit 1; fi
ditto "$SPARKLE_FRAMEWORK" "$APP_BUNDLE/Contents/Frameworks/Sparkle.framework"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP_BUNDLE/Contents/MacOS/$EXECUTABLE" 2>/dev/null || true

# Copy icon
cp "Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/" 2>/dev/null || echo "Icon not found, continuing without icon"

# Sparkle keys: the release only
SPARKLE_PLIST=""
if [ "$CHANNEL" = production ]; then
    SPARKLE_PLIST="    <key>SUFeedURL</key>
    <string>$FEED_URL</string>
    <key>SUPublicEDKey</key>
    <string>$SPARKLE_PUBLIC_KEY</string>
    <key>SUEnableAutomaticChecks</key>
    <true/>"
fi

# The widget's shared folder and the link scheme it opens tasks with
WIDGET_PLIST=""
if [ -n "$APP_GROUP" ]; then
    WIDGET_PLIST="    <key>FlowMateAppGroup</key>
    <string>$APP_GROUP</string>
    <key>FlowMateURLScheme</key>
    <string>$URL_SCHEME</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>$BUNDLE_ID</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>$URL_SCHEME</string>
            </array>
        </dict>
    </array>"
fi

# Create Info.plist
cat > "$APP_BUNDLE/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>$EXECUTABLE</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2025 asem-mkl. All rights reserved.</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon.icns</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>FlowMate uses the microphone when you click a mic button to dictate a task's title or description.</string>
$SPARKLE_PLIST
$BUILD_LABEL_PLIST
$WIDGET_PLIST
    <key>GitCommitHash</key>
    <string>$GIT_HASH</string>
    <key>BuildDate</key>
    <string>$BUILD_DATE</string>
</dict>
</plist>
EOF

echo "App bundle created: $APP_BUNDLE"

# Create entitlements file for codesigning
echo "Creating entitlements file..."
cat > entitlements.plist << 'ENT_EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.automation.apple-events</key>
    <true/>
    <key>com.apple.security.device.input-monitoring</key>
    <true/>
    <key>com.apple.security.device.audio-input</key>
    <true/>
</dict>
</plist>
ENT_EOF

if [ "$CHANNEL" = production ] && [ -z "$SPARKLE_PUBLIC_KEY" ]; then
    echo "Warning: no Sparkle public key (Resources/SparklePublicKey.txt) - this build can't update itself"
fi

# Codesign inside-out (no --deep): Sparkle's helpers, then the framework, then the app.
# Developer ID builds also get the hardened runtime and a secure timestamp, as notarization needs.
SIGN_FLAGS=(--force --sign "$SIGN_IDENTITY")
case "$SIGN_IDENTITY" in "Developer ID"*) SIGN_FLAGS+=(--options runtime --timestamp) ;; esac
SPARKLE_DEST="$APP_BUNDLE/Contents/Frameworks/Sparkle.framework/Versions/B"
echo "Codesigning with: $SIGN_IDENTITY"
for item in "$SPARKLE_DEST"/XPCServices/*.xpc "$SPARKLE_DEST/Autoupdate" "$SPARKLE_DEST/Updater.app" "$APP_BUNDLE/Contents/Frameworks/Sparkle.framework"; do
    [ -e "$item" ] && codesign "${SIGN_FLAGS[@]}" "$item"
done
# Desktop widget, and the App Group entitlement the app needs to share its folder
APP_ENTITLEMENTS=entitlements.plist
if [ -n "$APP_GROUP" ]; then
    # Dev widgets say so (and which branch) so they can't be mistaken for the release's
    WIDGET_LABEL=""
    if [ "$CHANNEL" = dev ] && [ "$BUILD_LABEL" != HEAD ]; then WIDGET_LABEL="$BUILD_LABEL"; fi
    bash Widget/build-widget.sh "$APP_BUNDLE" "$BUNDLE_ID" "$VERSION" "$BUILD_NUMBER" "$SIGN_IDENTITY" "$APP_GROUP" "$URL_SCHEME" \
        "$APP_NAME" "$CHANNEL" "$WIDGET_LABEL"
    APP_ENTITLEMENTS=.build/app-entitlements.plist
    cp entitlements.plist "$APP_ENTITLEMENTS"
    /usr/libexec/PlistBuddy -c "Add :com.apple.security.application-groups array" \
        -c "Add :com.apple.security.application-groups:0 string $APP_GROUP" "$APP_ENTITLEMENTS"
fi
codesign "${SIGN_FLAGS[@]}" --entitlements "$APP_ENTITLEMENTS" "$APP_BUNDLE"
codesign --verify --strict --verbose=2 "$APP_BUNDLE"

# Verify the entitlements
echo "Verifying entitlements..."
codesign -dv --entitlements :- "$APP_BUNDLE"

# Open the app after successful build
if [ -z "$NO_LAUNCH" ]; then
    echo "Starting $APP_NAME..."
    open "$APP_BUNDLE"
fi

echo "Build completed successfully!"
