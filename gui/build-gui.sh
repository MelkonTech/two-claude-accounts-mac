#!/usr/bin/env bash
#
# build-gui.sh — compile installer.applescript into "Claude Cloner.app" and
# bundle claude-clone.sh inside it, producing a self-contained, double-clickable
# installer for non-technical users.
#
# Usage:
#   ./gui/build-gui.sh                 # builds into the repo root
#   ./gui/build-gui.sh ~/Desktop       # builds into a chosen folder
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
OUT_DIR="${1:-$REPO}"
APP="$OUT_DIR/Claude Cloner.app"

SRC="$HERE/installer.applescript"
SCRIPT="$REPO/claude-clone.sh"

[[ -f "$SRC" ]]    || { echo "error: $SRC not found" >&2; exit 1; }
[[ -f "$SCRIPT" ]] || { echo "error: $SCRIPT not found" >&2; exit 1; }

echo "  → Compiling $APP"
rm -rf "$APP"
osacompile -o "$APP" "$SRC"

echo "  → Bundling claude-clone.sh into Resources"
cp "$SCRIPT" "$APP/Contents/Resources/claude-clone.sh"
chmod +x "$APP/Contents/Resources/claude-clone.sh"

# Friendlier identity in the Dock / About box.
PLIST="$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleName 'Claude Cloner'" "$PLIST" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :CFBundleDisplayName string 'Claude Cloner'" "$PLIST" 2>/dev/null || true

# Reuse Claude's own icon so the installer looks trustworthy, if available.
CLAUDE_ICNS=$(ls /Applications/Claude.app/Contents/Resources/*.icns 2>/dev/null | head -1 || true)
if [[ -n "$CLAUDE_ICNS" ]]; then
  cp "$CLAUDE_ICNS" "$APP/Contents/Resources/applet.icns" 2>/dev/null || true
fi

# Ad-hoc sign so Gatekeeper treats it as a stable identity locally.
codesign --force --sign - "$APP" 2>/dev/null || true

echo "  ✓ Built: $APP"
echo ""
echo "  Double-click it in Finder to run. (First open on a downloaded copy:"
echo "  right-click → Open, since it isn't notarized.)"
