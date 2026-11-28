#!/usr/bin/env bash
# Patch the Claude for Chrome extension so it works in Vivaldi.
#
# Tested on macOS. UNTESTED on Linux — please open an issue with your output if
# you run it there.
#
# Copies the installed Claude extension from your Vivaldi profile to a separate
# folder, patches it (manifest, side-panel detection, tab groups), and prints
# instructions for loading the patched copy as an unpacked extension.
#
# Usage: install.sh [-f|--force] [destination]
#   -f, --force    Overwrite the destination folder without prompting.
#   destination    Target folder (default: ~/claude-extension-vivaldi-patched).
#
# Compatible with the bash 3.2 that ships with macOS.

set -euo pipefail

EXT_ID="fcoeoabgfenejglbffodgkkbkcdhcgfn"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SHIM_SRC="$SCRIPT_DIR/../patches/vivaldi-tabgroups-shim.js"

cyan()   { printf '\033[36m%s\033[0m\n' "$*"; }
green()  { printf '\033[32m%s\033[0m\n' "$*"; }
yellow() { printf '\033[33m%s\033[0m\n' "$*"; }
red()    { printf '\033[31m%s\033[0m\n' "$*"; }

step() { cyan "==> $*"; }
ok()   { green "    $*"; }
warn() { yellow "    $*"; }
err()  { red   "    $*"; }

usage() { echo "Usage: $0 [-f|--force] [destination]"; }

require_cmd() {
    command -v "$1" >/dev/null 2>&1 || { err "Missing required command: $1"; exit 1; }
}

# Returns 0 if extension version folder name $1 is newer than $2.
# Folder names look like 1.0.109_0 (version + "_" + install counter).
version_gt() {
    local IFS='._'
    local -a a b
    read -r -a a <<< "$1"
    read -r -a b <<< "$2"
    local n=${#a[@]} i x y
    if (( ${#b[@]} > n )); then n=${#b[@]}; fi
    for (( i = 0; i < n; i++ )); do
        x=${a[i]:-0}
        y=${b[i]:-0}
        if (( 10#$x > 10#$y )); then return 0; fi
        if (( 10#$x < 10#$y )); then return 1; fi
    done
    return 1
}

patch_failed() {
    err "$1"
    err "Claude extension ${EXT_VERSION:-?} differs from the version this script was written"
    err "for, so this patch needs updating. Please open an issue with this output."
    exit 1
}

# Replace the single occurrence of $3 with $4 in file $2. $1 names the patch.
replace_once() {
    local name="$1" file="$2" old="$3" new="$4" count
    count="$(OLD="$old" perl -0777 -ne '$c = () = /\Q$ENV{OLD}\E/g; print $c' "$file")"
    [[ "$count" -eq 1 ]] || patch_failed "Patch '$name': expected 1 match in $(basename "$file"), found $count."
    OLD="$old" NEW="$new" perl -0777 -i -pe 's/\Q$ENV{OLD}\E/$ENV{NEW}/' "$file"
    ok "$name"
}

# Like replace_once, but finds the one assets/*.js file containing $2.
patch_js() {
    local name="$1" old="$2" new="$3" files count
    files="$(grep -l -F -- "$old" "$DEST"/assets/*.js 2>/dev/null || true)"
    count="$(printf '%s' "$files" | grep -c . || true)"
    [[ "$count" -eq 1 ]] || patch_failed "Patch '$name': expected the code in 1 file, found it in $count."
    replace_once "$name" "$files" "$old" "$new"
}

# --- Parse arguments ---------------------------------------------------------
FORCE=0
DEST=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        -f|--force) FORCE=1 ;;
        -h|--help)  usage; exit 0 ;;
        -*)         err "Unknown option: $1"; usage; exit 1 ;;
        *)
            if [[ -n "$DEST" ]]; then err "Unexpected argument: $1"; usage; exit 1; fi
            DEST="$1"
            ;;
    esac
    shift
done
DEST="${DEST:-${HOME}/claude-extension-vivaldi-patched}"

require_cmd jq
require_cmd perl
[[ -f "$SHIM_SRC" ]] || { err "Missing $SHIM_SRC — run this script from a full clone of the repo."; exit 1; }

# --- Detect Vivaldi user data dir --------------------------------------------
case "$(uname -s)" in
    Darwin)  VIVALDI_DATA="${HOME}/Library/Application Support/Vivaldi" ;;
    Linux)
        VIVALDI_DATA=""
        for d in vivaldi vivaldi-stable vivaldi-snapshot; do
            if [[ -d "${HOME}/.config/${d}" ]]; then VIVALDI_DATA="${HOME}/.config/${d}"; break; fi
        done
        ;;
    *) err "Unsupported OS: $(uname -s)"; exit 1 ;;
esac

if [[ -z "$VIVALDI_DATA" || ! -d "$VIVALDI_DATA" ]]; then
    err "Vivaldi user data not found${VIVALDI_DATA:+ at: $VIVALDI_DATA}"
    err "Is Vivaldi installed for this user? Aborting."
    exit 1
fi

# --- Find the extension (newest version across all profiles) -----------------
# Only consider folders directly under <profile>/Extensions/<id>/ whose name is
# a version number and that contain a manifest.json.
step "Locating Vivaldi's installed Claude extension"
version_re='^[0-9]+([._][0-9]+)*$'
LATEST=""
LATEST_VER=""
for ext_root in "$VIVALDI_DATA"/*/Extensions/"$EXT_ID"; do
    [[ -d "$ext_root" ]] || continue
    for dir in "$ext_root"/*/; do
        dir="${dir%/}"
        ver="$(basename "$dir")"
        [[ "$ver" =~ $version_re ]] || continue
        [[ -f "$dir/manifest.json" ]] || continue
        if [[ -z "$LATEST" ]] || version_gt "$ver" "$LATEST_VER"; then
            LATEST="$dir"
            LATEST_VER="$ver"
        fi
    done
done

if [[ -z "$LATEST" ]]; then
    err "Claude extension ($EXT_ID) not found in any Vivaldi profile."
    err "Install it from the Chrome Web Store in Vivaldi first, then re-run."
    exit 1
fi

ok "Found: $LATEST"

# --- Destination -------------------------------------------------------------
step "Preparing destination: $DEST"
case "$DEST" in
    ""|/|"$HOME"|"$HOME"/) err "Refusing to use $DEST as the destination."; exit 1 ;;
esac
if [[ -e "$DEST" ]]; then
    if [[ $FORCE -eq 0 ]]; then
        reply=""
        read -r -p "Destination exists. Overwrite? (y/N) " reply || true
        case "$reply" in
            [yY]*) ;;
            *) echo "Aborted."; exit 0 ;;
        esac
    fi
    rm -rf "$DEST"
fi
mkdir -p "$DEST"

# --- Copy (skip _metadata CRX signature dir) ---------------------------------
step "Copying extension files"
(cd "$LATEST" && find . -mindepth 1 -maxdepth 1 ! -name '_metadata' \
    -exec cp -R {} "$DEST"/ \;)
ok "Copied to $DEST"

# --- Patch manifest.json -----------------------------------------------------
step "Patching manifest.json"
MANIFEST="$DEST/manifest.json"
if [[ ! -f "$MANIFEST" ]]; then
    err "manifest.json not found in $DEST after copying from:"
    err "  $LATEST"
    exit 1
fi
EXT_VERSION="$(jq -r '.version // "?"' "$MANIFEST")"
tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
jq '
    .side_panel = { default_path: "sidepanel.html" }
    | del(.update_url)
    | .name = "Claude (Vivaldi-patched)"
' "$MANIFEST" > "$tmp"
mv "$tmp" "$MANIFEST"
ok "Added side_panel.default_path, removed update_url"

# --- Patch side-panel detection ----------------------------------------------
# Vivaldi hosts the side panel as a tab, so checks that treat "has a tab" as
# "is not the side panel" also accept the extension's own sidepanel.html tab.
step "Patching side-panel detection (extension $EXT_VERSION)"
patch_js "Side panel page: load instead of refusing" \
    'return{kind:"refused",reason:e}' \
    'return"framed"===e?{kind:"refused",reason:e}:{kind:"sidePanel"}'
patch_js "Service worker: accept the panel's connection" \
    'return void 0!==e&&void 0===e.tab&&e.id===chrome.runtime.id' \
    'return void 0!==e&&(void 0===e.tab||!!e.tab.url?.startsWith(chrome.runtime.getURL("sidepanel.html")))&&e.id===chrome.runtime.id'
patch_js "Service worker: account info for claude.ai in the panel" \
    'const e=void 0===a.tab,t=Jf(a.origin)' \
    'const e=void 0===a.tab||!!a.tab.url?.startsWith(chrome.runtime.getURL("sidepanel.html")),t=Jf(a.origin)'
patch_js "Service worker: panel actions for claude.ai in the panel" \
    'if(void 0!==a.tab||!Jf(a.origin))' \
    'if(void 0!==a.tab&&!a.tab.url?.startsWith(chrome.runtime.getURL("sidepanel.html"))||!Jf(a.origin))'

# --- Install tab-group shim --------------------------------------------------
# Vivaldi drops extension-created tab groups, which browser tools rely on.
step "Installing tab-group shim"
cp "$SHIM_SRC" "$DEST/assets/vivaldi-tabgroups-shim.js"
LOADER="$DEST/service-worker-loader.js"
[[ -f "$LOADER" ]] || patch_failed "service-worker-loader.js not found."
{ printf "import './assets/vivaldi-tabgroups-shim.js';\n"; cat "$LOADER"; } > "$tmp"
mv "$tmp" "$LOADER"
ok "Service worker loads the shim"
SHIM_TAG='<script type="module" src="/assets/vivaldi-tabgroups-shim.js"></script>'
for page in sidepanel.html options.html; do
    replace_once "$page loads the shim" "$DEST/$page" \
        '<script type="module"' "$SHIM_TAG
    <script type=\"module\""
done

# --- Native messaging check (best-effort) ------------------------------------
step "Checking native-messaging host registration for Vivaldi"
NM_PATH="${VIVALDI_DATA}/NativeMessagingHosts/com.anthropic.claude_browser_extension.json"

if [[ -f "$NM_PATH" ]]; then
    ok "Manifest present: $NM_PATH"
else
    warn "Native-messaging host NOT registered for Vivaldi at:"
    warn "  $NM_PATH"
    warn "Claude Desktop's MCP browser tools will not reach the Vivaldi extension."
    warn "See https://github.com/stolot0mt0m/claude-chromium-native-messaging for setup."
fi

# --- Next steps --------------------------------------------------------------
echo
cyan "Done. Manual steps in Vivaldi:"
echo "  1. Open vivaldi://extensions"
echo "  2. Disable (do not remove) the existing 'Claude' extension"
echo "  3. Toggle Developer mode ON (top-right)"
echo "  4. Click 'Load unpacked' and select:"
yellow "       $DEST"
echo "  5. Pin the new 'Claude (Vivaldi-patched)' icon and click it"
echo
echo "  Re-running this script? Just click the reload icon on 'Claude (Vivaldi-patched)'."
echo
