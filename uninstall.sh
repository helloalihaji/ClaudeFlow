#!/bin/zsh
set -euo pipefail

APP_NAME="ClaudeFlow"
BUNDLE_ID="${CLAUDEFLOW_BUNDLE_ID:-dev.claudeflow.app}"
INSTALL_APP="$HOME/Applications/$APP_NAME.app"
LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"
USER_UID="$(id -u)"

launchctl bootout "gui/$USER_UID/$BUNDLE_ID" 2>/dev/null || true
pkill -x "$APP_NAME" 2>/dev/null || true

rm -f "$LAUNCH_AGENTS_DIR/$BUNDLE_ID.plist"
rm -rf "$INSTALL_APP"
rm -f "$HOME/Library/Logs/ClaudeFlow.log" "$HOME/Library/Logs/ClaudeFlow.log.1"
defaults delete "$BUNDLE_ID" 2>/dev/null || true

if [[ "${1:-}" == "--reset-permissions" ]]; then
    tccutil reset Accessibility "$BUNDLE_ID" 2>/dev/null || true
fi

echo "✓ Uninstalled $APP_NAME ($BUNDLE_ID)"
echo "Note: The local 'ClaudeFlow Local Dev' signing certificate (if created) remains in your Login Keychain."
echo "      Remove it anytime with: security delete-certificate -c \"ClaudeFlow Local Dev\" ~/Library/Keychains/login.keychain-db"
