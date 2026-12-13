#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
APP_NAME="ClaudeFlow"
BUNDLE_ID="${CLAUDEFLOW_BUNDLE_ID:-dev.claudeflow.app}"
SIGN_IDENTITY="${CLAUDEFLOW_SIGN_IDENTITY:-ClaudeFlow Local Dev}"
LOGIN_KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

BUILD_APP="$SCRIPT_DIR/build/$APP_NAME.app"
INSTALL_DIR="$HOME/Applications"
INSTALL_APP="$INSTALL_DIR/$APP_NAME.app"
LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"
PLIST_PATH="$LAUNCH_AGENTS_DIR/$BUNDLE_ID.plist"
USER_UID="$(id -u)"

USE_ADHOC=false
RESET_PERMISSIONS=false
for arg in "$@"; do
    case "$arg" in
        --adhoc) USE_ADHOC=true ;;
        --reset-permissions) RESET_PERMISSIONS=true ;;
        -h|--help)
            echo "Usage: ./install.sh [--adhoc] [--reset-permissions]"
            exit 0
            ;;
    esac
done

ensure_local_signing_cert() {
    if security find-identity -p codesigning "$LOGIN_KEYCHAIN" 2>/dev/null | grep -Fq "\"$SIGN_IDENTITY\""; then
        return 0
    fi
    if [[ ! -x /usr/bin/openssl ]]; then
        return 1
    fi

    echo "Creating local code-signing certificate ($SIGN_IDENTITY) so Accessibility persists across updates..."
    local tmpdir
    tmpdir="$(mktemp -d)"
    trap 'rm -rf "$tmpdir"' RETURN

    cat > "$tmpdir/cert.cnf" <<EOF
[ req ]
default_bits       = 2048
distinguished_name = req_dn
x509_extensions    = v3_codesign
prompt             = no

[ req_dn ]
CN = $SIGN_IDENTITY

[ v3_codesign ]
keyUsage         = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
basicConstraints = critical, CA:false
EOF

    local pass
    pass="$(/usr/bin/openssl rand -hex 16)"

    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes \
        -keyout "$tmpdir/key.pem" \
        -out "$tmpdir/cert.pem" \
        -days 3650 \
        -config "$tmpdir/cert.cnf" >/dev/null 2>&1 || return 1

    /usr/bin/openssl pkcs12 -export \
        -out "$tmpdir/cert.p12" \
        -inkey "$tmpdir/key.pem" \
        -in "$tmpdir/cert.pem" \
        -passout "pass:$pass" >/dev/null 2>&1 || return 1

    security import "$tmpdir/cert.p12" \
        -k "$LOGIN_KEYCHAIN" \
        -P "$pass" \
        -T /usr/bin/codesign \
        -T /usr/bin/security >/dev/null 2>&1 || return 1

    return 0
}

rm -rf "$BUILD_APP"
mkdir -p "$BUILD_APP/Contents/MacOS" "$BUILD_APP/Contents/Resources"

ARCH="$(uname -m)"
echo "Building $APP_NAME ($ARCH, Swift 6)..."
swiftc \
    -O \
    -swift-version 6 \
    -parse-as-library \
    -target "${ARCH}-apple-macos14.0" \
    -framework AppKit \
    -framework SwiftUI \
    -framework ApplicationServices \
    -framework Carbon \
    -framework CoreGraphics \
    -framework IOKit \
    -framework QuartzCore \
    "$SCRIPT_DIR/Sources/"*.swift \
    -o "$BUILD_APP/Contents/MacOS/$APP_NAME"

cp "$SCRIPT_DIR/Resources/Info.plist" "$BUILD_APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$BUILD_APP/Contents/Info.plist"

if [[ "$USE_ADHOC" == false ]] && ensure_local_signing_cert; then
    echo "Signing with local certificate ($SIGN_IDENTITY)..."
    codesign --force --deep --identifier "$BUNDLE_ID" --sign "$SIGN_IDENTITY" "$BUILD_APP"
else
    echo "Signing ad-hoc (macOS may ask to re-enable Accessibility after rebuilds)..."
    codesign --force --deep --identifier "$BUNDLE_ID" --sign - "$BUILD_APP"
fi

mkdir -p "$INSTALL_DIR" "$LAUNCH_AGENTS_DIR"

# Cleanly stop any previous instance
launchctl bootout "gui/$USER_UID/$BUNDLE_ID" 2>/dev/null || true
pkill -x "$APP_NAME" 2>/dev/null || true

rm -rf "$INSTALL_APP"
cp -R "$BUILD_APP" "$INSTALL_APP"

if [[ "$RESET_PERMISSIONS" == true ]]; then
    tccutil reset Accessibility "$BUNDLE_ID" 2>/dev/null || true
fi

cat > "$PLIST_PATH" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$BUNDLE_ID</string>
    <key>ProgramArguments</key>
    <array>
        <string>$INSTALL_APP/Contents/MacOS/$APP_NAME</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ProcessType</key>
    <string>Interactive</string>
</dict>
</plist>
PLIST

launchctl bootstrap "gui/$USER_UID" "$PLIST_PATH"

echo "✓ Installed and started $APP_NAME ($BUNDLE_ID) at $INSTALL_APP"
