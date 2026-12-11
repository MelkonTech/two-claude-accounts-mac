#!/usr/bin/env bash
#
# claude-clone.sh — turn Claude Desktop into two (or more) fully independent
# apps on macOS, each with its own name, Dock icon, notifications, and isolated
# config directory. Run a personal and a work account side by side, no logout.
#
# Full write-up: https://melkon.tech/blog/two-claude-accounts-mac
#
# Usage:
#   ./claude-clone.sh --name "Claude Work"
#   ./claude-clone.sh --name "Claude Work" --icon ~/Pictures/work.icns
#   ./claude-clone.sh --name "Claude Work" --tint red
#   ./claude-clone.sh --name "Claude Work" --update
#   ./claude-clone.sh --name "Claude Work" --tint red --auto-update
#   ./claude-clone.sh --stop-auto-update "Claude Work"
#   ./claude-clone.sh --cli claude-work
#   ./claude-clone.sh --list
#   ./claude-clone.sh --remove "Claude Work"
#
# Options:
#   --name NAME       Name of the new app, e.g. "Claude Work"  [required]
#   --icon PATH       Custom .icns icon for the new app
#   --tint COLOR      Recolor the original Claude icon: red, orange, yellow,
#                     green, teal, cyan, blue, indigo, purple, magenta, pink,
#                     gray, a hex color (#c0392b) or a hue in degrees (0-360).
#                     Darker shades: burgundy, maroon, wine, crimson, brown,
#                     gold, coral, olive, forest, navy, slate, charcoal.
#                     "--tint none" or "--icon none" goes back to the stock icon.
#   --data-dir PATH   Config dir (default: ~/Library/Application Support/<Name>)
#   --source PATH     Source app (default: /Applications/Claude.app)
#   --update          Re-clone after a Claude update (replaces the existing copy;
#                     keeps the copy's data dir, tint and icon unless you pass new ones)
#   --no-wrap         Skip wrapper executable; print open command instead
#   --auto-update     Rebuild this copy by itself whenever Claude updates
#   --stop-auto-update NAME  Turn auto-update off for a copy (keeps the app)
#   --cli ALIAS       Add a CLAUDE_CONFIG_DIR shell alias (no app cloning)
#   --list            List all cloned Claude apps in /Applications
#   --remove NAME     Remove a cloned app by name (and its auto-update)
#   -h, --help        Show this help
#
# It edits a COPY of your own Claude install. It does not modify the original
# app and does not redistribute any Anthropic software.
set -euo pipefail

SOURCE_APP="/Applications/Claude.app"
NAME=""
ICON=""
TINT=""
DATA_DIR=""
UPDATE=0
NO_WRAP=0
CLI_ALIAS=""
LIST_MODE=0
REMOVE_NAME=""
AUTO_UPDATE=0
STOP_AUTO_NAME=""
IF_CHANGED=0   # internal: used by the auto-update job

# ── helpers ───────────────────────────────────────────────────────────────────
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }
info() { printf '  → %s\n' "$*"; }
ok()   { printf '  ✓ %s\n' "$*"; }
hr()   { printf '%s\n' "────────────────────────────────────────────────"; }

LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
AGENT_DIR="$HOME/Library/LaunchAgents"
SUPPORT_DIR="$HOME/Library/Application Support/claude-clone"

# "Claude Work" -> "claude-work"
slugify() { echo "$1" | tr '[:upper:] ' '[:lower:]-' | tr -cd 'a-z0-9-'; }
agent_label() { echo "local.claude-clone.$(slugify "$1")"; }
agent_plist() { echo "$AGENT_DIR/$(agent_label "$1").plist"; }

# Unload and delete the auto-update job for a copy, if there is one.
remove_agent() {
  local plist; plist=$(agent_plist "$1")
  [[ -f "$plist" ]] || return 1
  launchctl bootout "gui/$(id -u)" "$plist" 2>/dev/null || true
  rm -f "$plist"
}

# Escape text for an XML plist.
xml() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }

# True if the copy's main process is running.
app_running() { pgrep -f "$1/Contents/MacOS/" >/dev/null 2>&1; }

# Each copy's options are remembered here, so --update and the auto-update job
# rebuild it the same way: ~/Library/Application Support/claude-clone/<name>.plist
settings_file() { echo "$SUPPORT_DIR/$(slugify "$1").plist"; }
get_setting() { plutil -extract "$2" raw -o - "$1" 2>/dev/null || true; }
put_setting() {   # file key value (an empty value removes the key)
  plutil -remove "$2" "$1" >/dev/null 2>&1 || true
  [[ -z "$3" ]] || plutil -insert "$2" -string "$3" "$1"
}

bundle_version() {
  /usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$1/Contents/Info.plist" 2>/dev/null \
    || /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$1/Contents/Info.plist" 2>/dev/null \
    || true
}

# ── arg parsing ───────────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
  case "$1" in
    --name)      NAME="${2:-}";       shift 2 ;;
    --icon)      ICON="${2:-}";       shift 2 ;;
    --tint)      TINT="${2:-}";       shift 2 ;;
    --data-dir)  DATA_DIR="${2:-}";   shift 2 ;;
    --source)    SOURCE_APP="${2:-}"; shift 2 ;;
    --update)    UPDATE=1;            shift   ;;
    --no-wrap)   NO_WRAP=1;           shift   ;;
    --auto-update) AUTO_UPDATE=1;     shift   ;;
    --stop-auto-update) STOP_AUTO_NAME="${2:-}"; shift 2 ;;
    --if-changed) IF_CHANGED=1;       shift   ;;
    --cli)       CLI_ALIAS="${2:-}";  shift 2 ;;
    --list)      LIST_MODE=1;         shift   ;;
    --remove)    REMOVE_NAME="${2:-}";shift 2 ;;
    -h|--help)
      grep '^#' "$0" | sed -n '/^# Usage/,/^# It edits/{ /^#/p; }' | sed 's/^# \{0,2\}//'
      exit 0 ;;
    *) die "unknown option: $1 (run with --help)" ;;
  esac
done

# ── --list: show all cloned Claude apps ───────────────────────────────────────
if [[ $LIST_MODE -eq 1 ]]; then
  found=0
  for app in /Applications/*.app; do
    [[ -f "$app/Contents/Info.plist" ]] || continue
    bid=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' \
           "$app/Contents/Info.plist" 2>/dev/null || true)
    [[ "$bid" == com.anthropic.claude.* && "$bid" != "com.anthropic.claude" ]] || continue
    disp=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' \
           "$app/Contents/Info.plist" 2>/dev/null || basename "$app" .app)
    auto=""
    [[ -f "$(agent_plist "$disp")" ]] && auto="  (auto-update on)"
    printf '  %s  [%s]%s\n' "$disp" "$app" "$auto"
    found=1
  done
  [[ $found -eq 1 ]] || echo "No cloned Claude apps found in /Applications."
  exit 0
fi

# ── --remove: delete a cloned app by name ────────────────────────────────────
if [[ -n "$REMOVE_NAME" ]]; then
  target="/Applications/${REMOVE_NAME}.app"
  [[ -d "$target" ]] || die "app not found: $target"
  bid=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' \
         "$target/Contents/Info.plist" 2>/dev/null || true)
  # Only delete copies this script made: their app ID is com.anthropic.claude.<name>.
  # The original Claude (com.anthropic.claudefordesktop) and anything else is refused.
  [[ "$bid" == com.anthropic.claude.* ]] \
    || die "$target was not made by this script (app ID: ${bid:-unknown}) — not removing it"
  printf 'Remove "%s" (%s)? [y/N] ' "$REMOVE_NAME" "$target"
  read -r ans
  [[ "$ans" =~ ^[Yy] ]] || { echo "Cancelled."; exit 0; }
  remove_agent "$REMOVE_NAME" && ok "Auto-update turned off"
  rm -f "$(settings_file "$REMOVE_NAME")"
  rm -rf "$target"
  "$LSREGISTER" -u "$target" 2>/dev/null || true
  killall Dock Finder 2>/dev/null || true
  ok "Removed $target"
  exit 0
fi

# ── --stop-auto-update: remove the background job, keep the app ──────────────
if [[ -n "$STOP_AUTO_NAME" ]]; then
  if remove_agent "$STOP_AUTO_NAME"; then
    ok "Auto-update turned off for \"$STOP_AUTO_NAME\""
  else
    echo "Auto-update was not on for \"$STOP_AUTO_NAME\"."
  fi
  exit 0
fi

# ── --cli: add a CLAUDE_CONFIG_DIR shell alias (no app cloning) ───────────────
if [[ -n "$CLI_ALIAS" ]]; then
  rc="$HOME/.zshrc"
  [[ -n "${BASH_VERSION:-}" ]] && rc="$HOME/.bashrc"
  config_dir="\$HOME/.${CLI_ALIAS}"
  line="alias ${CLI_ALIAS}='CLAUDE_CONFIG_DIR=${config_dir} claude'"
  if grep -qF "alias ${CLI_ALIAS}=" "$rc" 2>/dev/null; then
    echo "alias '${CLI_ALIAS}' is already in $rc — no change."
  else
    printf '%s\n' "$line" >> "$rc"
    ok "Added to $rc:"
    printf '    %s\n' "$line"
  fi
  echo ""
  echo "Open a new terminal (or: source $rc), run '${CLI_ALIAS}', then /login."
  echo ""
  echo "Check which account is active:"
  echo "  python3 -c \"import json,os; print(json.load(open(os.path.expanduser('~/.${CLI_ALIAS}/.claude.json')))['oauthAccount']['emailAddress'])\" 2>/dev/null || echo 'not logged in yet'"
  exit 0
fi

# ── validate ──────────────────────────────────────────────────────────────────
[[ -n "$NAME" ]] || die "--name is required (e.g. --name \"Claude Work\")"
[[ -d "$SOURCE_APP" ]] || die "source app not found: $SOURCE_APP (use --source PATH)"

[[ -z "$ICON" || -z "$TINT" ]] || die "use either --icon or --tint, not both"

TARGET_APP="/Applications/${NAME}.app"
SETTINGS=$(settings_file "$NAME")

# On --update, fill in whatever wasn't passed from what this copy was built with.
if [[ $UPDATE -eq 1 ]]; then
  if [[ -f "$SETTINGS" ]]; then
    [[ -n "$DATA_DIR" ]] || DATA_DIR=$(get_setting "$SETTINGS" DataDir)
    if [[ -z "$TINT" && -z "$ICON" ]]; then
      TINT=$(get_setting "$SETTINGS" Tint)
      ICON=$(get_setting "$SETTINGS" Icon)
    fi
  elif [[ -z "$DATA_DIR" ]]; then
    # Copy made before settings were remembered: read the data dir from its launcher.
    real=$(ls "$TARGET_APP/Contents/MacOS/"*.real 2>/dev/null | head -1 || true)
    [[ -z "$real" ]] \
      || DATA_DIR=$(sed -n 's/.*--user-data-dir="\([^"]*\)".*/\1/p' "${real%.real}" | head -1)
  fi
fi
[[ "$TINT" == none ]] && TINT=""
[[ "$ICON" == none ]] && ICON=""
if [[ -n "$ICON" ]]; then
  [[ -f "$ICON" ]] || die "icon not found: $ICON"
  ICON="$(cd "$(dirname "$ICON")" && pwd)/$(basename "$ICON")"   # absolute, to remember
fi
USER_ICON="$ICON"   # step 0 points ICON at the tinted file; remember the user's one

: "${DATA_DIR:=$HOME/Library/Application Support/${NAME}}"
PLIST="$TARGET_APP/Contents/Info.plist"
BUNDLE_ID="com.anthropic.claude.$(slugify "$NAME")"

# ── --if-changed (auto-update job): rebuild only when Claude has a new version ─
if [[ $IF_CHANGED -eq 1 ]]; then
  [[ -d "$TARGET_APP" ]] || { echo "$(date): $TARGET_APP is gone; nothing to do"; exit 0; }
  # Rebuild when Claude has a new version, or when the copy is no longer ours:
  # if the copy's own updater ever replaces it with a stock Claude, it loses its
  # app ID and launcher (and would open the original's data).
  cur_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST" 2>/dev/null || true)
  if [[ "$cur_id" != "$BUNDLE_ID" ]]; then
    echo "$(date): copy was replaced by a stock Claude (app ID: ${cur_id:-none}); rebuilding"
  elif [[ "$(bundle_version "$SOURCE_APP")" != "$(bundle_version "$TARGET_APP")" ]]; then
    echo "$(date): Claude changed ($(bundle_version "$TARGET_APP") -> $(bundle_version "$SOURCE_APP"))"
  else
    exit 0
  fi
  sleep 30   # let Claude's own updater finish replacing the app
  if app_running "$TARGET_APP"; then
    echo "$(date): \"$NAME\" is open; will retry later"
    osascript -e "display notification \"Quit ${NAME//\"/} so it can update to the new Claude version.\" with title \"Claude update waiting\"" 2>/dev/null || true
    exit 0
  fi
  UPDATE=1
fi

if [[ $UPDATE -eq 1 && -d "$TARGET_APP" ]] && app_running "$TARGET_APP"; then
  die "\"$NAME\" is open — quit it first, then re-run"
fi

hr
echo ""
echo "  Creating: $TARGET_APP"
echo "  Config:   $DATA_DIR"
echo "  Bundle:   $BUNDLE_ID"
echo ""

# ── 0. Optional: build a tinted copy of the original icon ─────────────────────
# Runs before anything is copied, so a bad --tint value leaves nothing behind.
# The hue of the icon's colored pixels is rotated to the requested color; white
# and gray pixels (the sparkle, the shadow) keep their look.
if [[ -n "$TINT" ]]; then
  command -v swift >/dev/null 2>&1 \
    || die "--tint needs Swift (install the Xcode Command Line Tools: xcode-select --install)"
  TINT_DIR=$(mktemp -d -t claude-clone-tint)
  trap 'rm -rf "$TINT_DIR"' EXIT
  info "Tinting the Claude icon ($TINT)"
  cat > "$TINT_DIR/tint.swift" <<'SWIFT'
import AppKit
import ImageIO

func fail(_ m: String) -> Never {
  FileHandle.standardError.write(("error: " + m + "\n").data(using: .utf8)!)
  exit(1)
}

let args = CommandLine.arguments
let appPath = args[1], tint = args[2].lowercased(), outPNG = args[3]

// ── target color ──
// Plain names and hue numbers only change the hue (the icon keeps its brightness).
// Hex colors and the shade names below match the color's darkness and intensity too.
let shades: [String: String] = [
  "burgundy": "#800020", "maroon": "#800000", "wine": "#722f37", "crimson": "#dc143c",
  "brown": "#8b4513", "gold": "#d4a017", "coral": "#ff7f50", "olive": "#808000",
  "forest": "#228b22", "navy": "#1f3a93", "slate": "#5a6b7d", "charcoal": "#3c3c3c",
]
let named: [String: Double] = [
  "red": 0, "orange": 28, "yellow": 52, "green": 125, "teal": 172, "cyan": 190,
  "blue": 218, "indigo": 245, "purple": 275, "magenta": 305, "pink": 335,
]
var targetHue = 0.0
var grayscale = false
var matchShade = false
var targetS = 0.0, targetV = 0.0
let spec = shades[tint] ?? tint
if let h = named[tint] {
  targetHue = h / 360
} else if tint == "gray" || tint == "grey" {
  grayscale = true
} else if spec.hasPrefix("#"), spec.count == 7, let v = UInt32(spec.dropFirst(), radix: 16) {
  let c = NSColor(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255,
                  blue: CGFloat(v & 0xff) / 255, alpha: 1)
  if c.saturationComponent < 0.1 { grayscale = true } else { targetHue = Double(c.hueComponent) }
  matchShade = true
  targetS = Double(c.saturationComponent)
  targetV = Double(c.brightnessComponent)
} else if let d = Double(tint), d >= 0, d <= 360 {
  targetHue = d / 360
} else {
  let names = (named.keys.sorted() + ["gray"] + shades.keys.sorted()).joined(separator: ", ")
  fail("unknown --tint '\(args[2])'. Use a hex color like #800020, a hue 0-360, or one of: \(names)")
}

// ── load the source icon: the bundled .icns, else whatever macOS shows ──
let S = 1024
var source: CGImage?
if let info = NSDictionary(contentsOfFile: appPath + "/Contents/Info.plist"),
   var file = info["CFBundleIconFile"] as? String {
  if !file.hasSuffix(".icns") { file += ".icns" }
  let url = URL(fileURLWithPath: appPath + "/Contents/Resources/" + file)
  if let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
    for i in 0..<CGImageSourceGetCount(src) {
      if let im = CGImageSourceCreateImageAtIndex(src, i, nil), im.width > (source?.width ?? 0) {
        source = im
      }
    }
  }
}
if source == nil {
  let img = NSWorkspace.shared.icon(forFile: appPath)
  img.size = NSSize(width: S, height: S)
  var r = NSRect(x: 0, y: 0, width: S, height: S)
  source = img.cgImage(forProposedRect: &r, context: nil, hints: nil)
}
guard let src = source else { fail("could not read the icon of \(appPath)") }

guard let ctx = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8, bytesPerRow: S * 4,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
else { fail("could not create a drawing context") }
ctx.interpolationQuality = .high
ctx.draw(src, in: CGRect(x: 0, y: 0, width: S, height: S))
let px = ctx.data!.bindMemory(to: UInt8.self, capacity: S * S * 4)

// Hue and saturation do not depend on brightness, so premultiplied values work as is.
func toHSV(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
  let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
  var h = 0.0
  if d > 0 {
    if mx == r { h = (g - b) / d; if h < 0 { h += 6 } }
    else if mx == g { h = (b - r) / d + 2 }
    else { h = (r - g) / d + 4 }
    h /= 6
  }
  return (h, mx == 0 ? 0 : d / mx, mx)
}
func toRGB(_ h: Double, _ s: Double, _ v: Double) -> (Double, Double, Double) {
  let hh = (h - floor(h)) * 6, f = hh - floor(hh)
  let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
  switch Int(hh) % 6 {
  case 0: return (v, t, p)
  case 1: return (q, v, p)
  case 2: return (p, v, t)
  case 3: return (p, q, v)
  case 4: return (t, p, v)
  default: return (v, p, q)
  }
}

// Average hue (circular mean), saturation and brightness of the clearly
// colored, opaque pixels: the icon's background color.
var sx = 0.0, sy = 0.0, sumS = 0.0, sumV = 0.0, n = 0.0
for i in stride(from: 0, to: S * S * 4, by: 4) where px[i + 3] > 200 {
  let (h, s, v) = toHSV(Double(px[i]), Double(px[i + 1]), Double(px[i + 2]))
  if s > 0.3 && v > 60 {
    sx += cos(h * 2 * .pi); sy += sin(h * 2 * .pi); sumS += s; sumV += v / 255; n += 1
  }
}
var meanHue = atan2(sy, sx) / (2 * .pi)
if meanHue < 0 { meanHue += 1 }
let shift = targetHue - meanHue
let ratioS = n > 0 && matchShade ? targetS / (sumS / n) : 1
let ratioV = n > 0 && matchShade ? targetV / (sumV / n) : 1

for i in stride(from: 0, to: S * S * 4, by: 4) where px[i + 3] > 0 {
  var (h, s, v) = toHSV(Double(px[i]), Double(px[i + 1]), Double(px[i + 2]))
  // How "colored" this pixel is: the white sparkle and gray shadow get ~0, so
  // they keep their look while the background takes the new shade.
  let w = min(1, s / 0.3)
  if matchShade {
    v = min(Double(px[i + 3]), v * (1 + w * (ratioV - 1)))
    s = min(1, s * (1 + w * (ratioS - 1)))
  }
  if grayscale { s = 0 } else { h += shift }
  let (r, g, b) = toRGB(h, s, v)
  px[i] = UInt8(min(255, max(0, r.rounded())))
  px[i + 1] = UInt8(min(255, max(0, g.rounded())))
  px[i + 2] = UInt8(min(255, max(0, b.rounded())))
}

guard let out = ctx.makeImage(),
      let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: outPNG) as CFURL,
                                                 "public.png" as CFString, 1, nil)
else { fail("could not write \(outPNG)") }
CGImageDestinationAddImage(dest, out, nil)
guard CGImageDestinationFinalize(dest) else { fail("could not write \(outPNG)") }
SWIFT
  swift "$TINT_DIR/tint.swift" "$SOURCE_APP" "$TINT" "$TINT_DIR/tinted.png" \
    || die "could not tint the icon"
  iconset="$TINT_DIR/tinted.iconset"
  mkdir "$iconset"
  for sz in 16 32 128 256 512; do
    sips -z "$sz" "$sz" "$TINT_DIR/tinted.png" --out "$iconset/icon_${sz}x${sz}.png" >/dev/null
    sips -z $((sz * 2)) $((sz * 2)) "$TINT_DIR/tinted.png" \
      --out "$iconset/icon_${sz}x${sz}@2x.png" >/dev/null
  done
  iconutil -c icns "$iconset" -o "$TINT_DIR/tinted.icns" || die "iconutil failed"
  ICON="$TINT_DIR/tinted.icns"
  ok "Tinted icon ready"
fi

# ── 1. Duplicate (or refresh) the app bundle ──────────────────────────────────
if [[ $UPDATE -eq 1 && -d "$TARGET_APP" ]]; then
  info "Update mode: removing old copy"
  rm -rf "$TARGET_APP"
elif [[ -d "$TARGET_APP" ]]; then
  die "$TARGET_APP already exists — pass --update to replace it"
fi
info "Copying $SOURCE_APP"
cp -R "$SOURCE_APP" "$TARGET_APP"
ok "Copied"

# ── 2. Give the copy its own identity (CFBundleIdentifier is the key step) ───
# Without a unique CFBundleIdentifier, macOS merges both apps into one Dock slot
# and routes notifications to whichever opened last.
# CFBundleName must stay as it is: Electron uses it to find its helper apps
# ("<CFBundleName> Helper.app"), so renaming it crashes the copy at launch with
# "FATAL: Unable to find helper app". The Dock and Finder use the .app name and
# CFBundleDisplayName instead.
info "Setting bundle identity"
/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName '$NAME'" "$PLIST" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Add :CFBundleDisplayName string '$NAME'" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier '$BUNDLE_ID'" "$PLIST"
ok "Identity set (name=\"$NAME\", id=$BUNDLE_ID)"

# ── 3. Optional custom icon ───────────────────────────────────────────────────
if [[ -n "$ICON" ]]; then
  [[ -f "$ICON" ]] || die "icon not found: $ICON"
  icon_key=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$PLIST" 2>/dev/null \
             || echo "AppIcon")
  icon_key="${icon_key%.icns}"
  cp "$ICON" "$TARGET_APP/Contents/Resources/${icon_key}.icns"
  # Newer Electron builds reference icons via an asset catalog (CFBundleIconName).
  # Force the loose .icns so our replacement is actually used.
  /usr/libexec/PlistBuddy -c "Set :CFBundleIconFile '${icon_key}'" "$PLIST" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c "Delete :CFBundleIconName" "$PLIST" 2>/dev/null || true
  ok "Icon set from $(basename "$ICON")"
fi

# ── 4. Wrapper executable ─────────────────────────────────────────────────────
# This is what makes normal Finder / Dock / Spotlight opens work without flags.
# The wrapper replaces the real binary with a one-line shell script that always
# forwards launches to the original binary with --user-data-dir pre-set.
# Re-signing (step 5) MUST happen after this edit.
EXE_NAME=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$PLIST")
EXE_PATH="$TARGET_APP/Contents/MacOS/$EXE_NAME"
REAL_PATH="${EXE_PATH}.real"

if [[ $NO_WRAP -eq 0 ]]; then
  info "Wrapping launcher (so Finder/Dock/Spotlight auto-apply --user-data-dir)"
  mv "$EXE_PATH" "$REAL_PATH"
  printf '%s\n' \
    '#!/bin/bash' \
    'APP_DIR="$(cd "$(dirname "$0")" && pwd)"' \
    "exec \"\$APP_DIR/${EXE_NAME}.real\" --user-data-dir=\"$DATA_DIR\" \"\$@\"" \
    > "$EXE_PATH"
  chmod +x "$EXE_PATH"
  ok "Wrapper created → config dir embedded"
fi

# ── 5. Re-sign ad-hoc (must run after ALL bundle edits, including wrapper) ───
# Sign INSIDE-OUT, deepest nested code first, the outer .app last. Apple has
# deprecated `codesign --deep` for signing — it silently mis-orders or skips
# nested helpers, leaving Anthropic's Developer-ID + hardened-runtime signature
# on a helper under an ad-hoc parent, which macOS then refuses to launch.
# Signing each component explicitly, innermost first, avoids it entirely.
info "Re-signing ad-hoc (inside-out)"
# 5a. nested frameworks
while IFS= read -r -d '' fw; do
  codesign --force --sign - "$fw" 2>/dev/null || true
done < <(find "$TARGET_APP/Contents/Frameworks" -name "*.framework" -type d -print0 2>/dev/null)
# 5b. nested helper .app bundles (Claude Helper.app, (GPU), (Renderer), (Plugin))
while IFS= read -r -d '' h; do
  codesign --force --sign - "$h" 2>/dev/null || true
done < <(find "$TARGET_APP/Contents/Frameworks" -name "*.app" -type d -print0 2>/dev/null)
# 5c. loose Mach-O helpers and the renamed real launcher binary
for extra in "$TARGET_APP/Contents/Helpers/"* "$REAL_PATH"; do
  [[ -f "$extra" ]] && codesign --force --sign - "$extra" 2>/dev/null || true
done
# 5d. the outer app bundle LAST, so its seal covers the freshly signed insides
codesign --force --sign - "$TARGET_APP"
# 5e. fail loudly if the result still won't verify (catches future bundle changes)
if ! codesign --verify --deep --strict "$TARGET_APP" 2>/dev/null; then
  die "re-sign failed strict verification — the app would crash on launch. \
Quit any running copy of \"$NAME\" and re-run."
fi
ok "Signed (inside-out) and verified"

# ── 6. Refresh caches ─────────────────────────────────────────────────────────
info "Refreshing Launch Services and icon caches"
"$LSREGISTER" -f "$TARGET_APP" 2>/dev/null || true
killall Dock Finder 2>/dev/null || true
ok "Caches refreshed"

# ── 6b. Remember this copy's options for --update and auto-update ─────────────
mkdir -p "$SUPPORT_DIR"
[[ -f "$SETTINGS" ]] || printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' \
  '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
  '<plist version="1.0"><dict/></plist>' > "$SETTINGS"
put_setting "$SETTINGS" DataDir "$DATA_DIR"
put_setting "$SETTINGS" Tint "$TINT"
put_setting "$SETTINGS" Icon "$( [[ -z "$TINT" ]] && echo "$USER_ICON" )"

# ── 7. Optional: auto-update job ──────────────────────────────────────────────
# A LaunchAgent that runs this script with --update --if-changed whenever
# Claude.app changes (plus every 30 minutes, in case a change was missed or the
# copy was open). It does nothing unless Claude's version differs from the copy's.
if [[ $AUTO_UPDATE -eq 1 ]]; then
  info "Turning on auto-update"
  mkdir -p "$SUPPORT_DIR" "$AGENT_DIR" "$HOME/Library/Logs"
  # Keep a stable copy of this script for the job to run.
  self="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
  job_script="$SUPPORT_DIR/claude-clone.sh"
  [[ "$self" == "$job_script" ]] || cp "$self" "$job_script"
  chmod +x "$job_script"

  # Data dir, tint and icon come from the remembered settings, so a later
  # manual --update with a new tint is kept by the job too.
  job_args=(/bin/bash "$job_script" --name "$NAME" --source "$SOURCE_APP" --update --if-changed)
  [[ $NO_WRAP -eq 1 ]] && job_args+=(--no-wrap)

  agent=$(agent_plist "$NAME")
  log="$HOME/Library/Logs/claude-clone-$(slugify "$NAME").log"
  {
    printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' \
      '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
      '<plist version="1.0"><dict>' \
      "  <key>Label</key><string>$(xml "$(agent_label "$NAME")")</string>" \
      '  <key>ProgramArguments</key><array>'
    for a in "${job_args[@]}"; do printf '    <string>%s</string>\n' "$(xml "$a")"; done
    printf '%s\n' '  </array>' \
      '  <key>WatchPaths</key><array>' \
      "    <string>$(xml "$SOURCE_APP/Contents/Info.plist")</string>" \
      '  </array>' \
      '  <key>StartInterval</key><integer>1800</integer>' \
      '  <key>RunAtLoad</key><true/>' \
      "  <key>StandardOutPath</key><string>$(xml "$log")</string>" \
      "  <key>StandardErrorPath</key><string>$(xml "$log")</string>" \
      '</dict></plist>'
  } > "$agent"
  plutil -lint "$agent" >/dev/null || die "could not write a valid $agent"
  launchctl bootout "gui/$(id -u)" "$agent" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$agent" || die "launchctl could not load $agent"
  ok "Auto-update on (log: $log)"
fi

# ── 8. Done ───────────────────────────────────────────────────────────────────
hr
echo ""
if [[ $NO_WRAP -eq 0 ]]; then
  echo "  Done. Open from Finder, Spotlight, or the Dock, or run:"
  echo ""
  echo "    open \"/Applications/${NAME}.app\""
else
  echo "  Done. Launch with:"
  echo ""
  echo "    open -n -a \"$NAME\" --args --user-data-dir=\"$DATA_DIR\""
fi
echo ""
echo "  Config dir: $DATA_DIR"
echo "  First launch: run /login inside Claude Code, or sign in via the app."
echo ""
echo "  Heads up:"
if [[ $AUTO_UPDATE -eq 1 || $IF_CHANGED -eq 1 ]]; then
  echo "    • Auto-update is on: this copy is rebuilt after each Claude update."
  echo "      Turn it off with: $0 --stop-auto-update \"$NAME\""
else
  echo "    • Re-run with --update after each Claude release (or add --auto-update)."
fi
echo "    • Signing in from the browser opens the original Claude, not this copy."
echo "      Right-click the page's \"Open Claude\" button, copy the link, then run:"
echo "        open -a \"$TARGET_APP\" 'PASTE-LINK-HERE'"
echo ""
