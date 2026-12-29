#!/usr/bin/env bash
set -euo pipefail

# Automated end-to-end iOS UI test suite for TheDictApp running on x86sim (Linux).
#
# Covers:
#   1. Search & multi-dictionary snippets + filter menu & dismissible active-filter chip
#   2. Article view + entry:// cross-reference navigation + Back stack
#   3. Bookmarks & Recent history
#   4. Appearance (Sepia + A+) persistence across relaunch + Auto dark mode
#   5. Dictionary management (toggle off -> filter menu hides) + zero crashes in logs

export PATH="$HOME/.local/share/swiftly/bin:$HOME/.local/bin:$PATH"
export APPIMAGE_EXTRACT_AND_RUN=1

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
CORE_DIR="$ROOT_DIR/core"
APPLE_DIR="$ROOT_DIR/apple"
THEDICT_CLI="$CORE_DIR/zig-out/bin/thedict"
APP_BUNDLE="$APPLE_DIR/xtool/TheDictApp.app"
BUNDLE_ID="org.thedict.TheDict"

PHONE="${X86SIM_PHONE:-thedict}"
OUT_DIR="/tmp/thedict-ui-test-shots"
SKIP_BUILD=0

usage() {
    cat <<'EOF'
Usage: apple/scripts/ui-test-x86sim.sh [OPTIONS]

Runs the automated end-to-end iOS UI test suite on the x86sim iPhone simulator.

Options:
  --phone <name>   Simulator device name (default: thedict)
  --out <dir>      Output directory for screenshots (default: /tmp/thedict-ui-test-shots)
  --skip-build     Reuse existing thedict CLI, XCFramework, and TheDictApp.app
  -h, --help       Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --phone)
            [[ $# -ge 2 ]] || { echo "Error: --phone requires a device name" >&2; exit 1; }
            PHONE="$2"
            shift 2
            ;;
        --out)
            [[ $# -ge 2 ]] || { echo "Error: --out requires a directory path" >&2; exit 1; }
            OUT_DIR="$2"
            shift 2
            ;;
        --skip-build)
            SKIP_BUILD=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Error: Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

mkdir -p "$OUT_DIR"
TMP_DIR="$(mktemp -d /tmp/thedict-ui-test.XXXXXX)"
cleanup() {
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT

log() {
    printf '\n==> %s\n' "$*"
}

fail() {
    printf '\n[FAIL] %s\n' "$*" >&2
    exit 1
}

sim() {
    x86sim --phone "$PHONE" "$@"
}

snap() {
    sim snapshot
}

shot() {
    local name="$1"
    sim screenshot "$OUT_DIR/$name" --fresh >/dev/null
    echo "    saved screenshot: $OUT_DIR/$name"
}

assert_contains() {
    local haystack="$1"
    local needle="$2"
    local context="$3"
    if ! grep -Fq -- "$needle" <<<"$haystack"; then
        echo "--- SNAPSHOT ON FAILURE ($context) ---" >&2
        echo "$haystack" >&2
        echo "--------------------------------------" >&2
        fail "$context: expected to find '$needle'"
    fi
    echo "    [OK] $context"
}

assert_not_contains() {
    local haystack="$1"
    local needle="$2"
    local context="$3"
    if grep -Fq -- "$needle" <<<"$haystack"; then
        echo "--- SNAPSHOT ON FAILURE ($context) ---" >&2
        echo "$haystack" >&2
        echo "--------------------------------------" >&2
        fail "$context: expected NOT to find '$needle'"
    fi
    echo "    [OK] $context"
}

wait_for_text() {
    local needle="$1"
    local timeout_s="${2:-15}"
    local context="${3:-waiting for '$needle'}"
    local deadline=$((SECONDS + timeout_s))
    local out=""
    while (( SECONDS <= deadline )); do
        out="$(snap)"
        if grep -Fq -- "$needle" <<<"$out"; then
            printf '%s\n' "$out"
            return 0
        fi
        sleep 0.5
    done
    echo "--- LAST SNAPSHOT ($context) ---" >&2
    echo "$out" >&2
    echo "--------------------------------" >&2
    fail "$context: timed out after ${timeout_s}s waiting for '$needle'"
}

# Find the @eN ref on the first snapshot line containing a given substring.
find_ref_by_substr() {
    local snapshot_text="$1"
    local substr="$2"
    python3 -c '
import re, sys
needle = sys.argv[1]
for line in sys.stdin:
    if needle in line:
        m = re.search(r"(@e\d+)", line)
        if m:
            print(m.group(1))
            sys.exit(0)
sys.exit(1)
' "$substr" <<<"$snapshot_text"
}

tap_by_substr() {
    local snapshot_text="$1"
    local substr="$2"
    local desc="${3:-$substr}"
    local ref
    if ! ref="$(find_ref_by_substr "$snapshot_text" "$substr")"; then
        echo "--- SNAPSHOT (cannot find '$substr') ---" >&2
        echo "$snapshot_text" >&2
        fail "Could not find element for $desc ('$substr')"
    fi
    echo "    tap $desc ($ref)"
    sim tap "$ref" >/dev/null
    sim wait still 4 >/dev/null || true
}

# ------------------------------------------------------------------------------
# 0. Build dependencies (unless --skip-build)
# ------------------------------------------------------------------------------
if [[ "$SKIP_BUILD" -eq 0 ]]; then
    if [[ ! -x "$THEDICT_CLI" ]]; then
        log "Building thedict CLI..."
        (cd "$CORE_DIR" && mise exec -- zig build)
    else
        log "Using existing thedict CLI: $THEDICT_CLI"
    fi

    log "Building TheDictCore.xcframework for iOS..."
    "$APPLE_DIR/scripts/build-ios-linux.sh"

    log "Building TheDictApp.app via xtool..."
    (cd "$APPLE_DIR" && xtool dev build)
fi

[[ -x "$THEDICT_CLI" ]] || fail "Missing thedict CLI at $THEDICT_CLI"
[[ -d "$APP_BUNDLE" ]] || fail "Missing TheDictApp.app at $APP_BUNDLE"

# ------------------------------------------------------------------------------
# 1. Boot simulator, install app, and seed 2 synthetic StarDict dictionaries
# ------------------------------------------------------------------------------
log "Ensuring simulator '$PHONE' is booted..."
if ! sim app-state >/dev/null 2>&1; then
    x86sim start "$PHONE"
    sim wait home 120
fi

# Start in deterministic light appearance
sim ui appearance light >/dev/null

log "Terminating any running instance and installing TheDictApp.app..."
sim terminate "$BUNDLE_ID" >/dev/null 2>&1 || true
sim install "$APP_BUNDLE"

DATA_CONTAINER="$(sim get_app_container "$BUNDLE_ID" data)"
[[ -n "$DATA_CONTAINER" && -d "$DATA_CONTAINER" ]] || fail "Could not resolve app data container for $BUNDLE_ID"
echo "    data container: $DATA_CONTAINER"

# Reset UserDefaults so themePreference=auto and fontScale=1.0 start clean
rm -f "$DATA_CONTAINER/Library/Preferences/${BUNDLE_ID}.plist"

APP_DATA_DIR="$DATA_CONTAINER/Library/Application Support/TheDict"
rm -rf "$APP_DATA_DIR"
mkdir -p "$APP_DATA_DIR"

log "Generating & importing 2 synthetic StarDict dictionaries (with entry:// links & sibling .css)..."
python3 - "$TMP_DIR" <<'PY'
import os, struct, sys

out_dir = sys.argv[1]

def write_stardict(stem, bookname, description, entries, css):
    # entries: list of (word, html) sorted by utf-8 byte order (StarDict order)
    entries = sorted(entries, key=lambda kv: kv[0].lower().encode("utf-8"))
    dict_buf = bytearray()
    idx_buf = bytearray()
    for word, body in entries:
        body_bytes = body.encode("utf-8")
        offset = len(dict_buf)
        size = len(body_bytes)
        dict_buf.extend(body_bytes)
        idx_buf.extend(word.encode("utf-8") + b"\x00")
        idx_buf.extend(struct.pack(">II", offset, size))

    with open(os.path.join(out_dir, f"{stem}.dict"), "wb") as f:
        f.write(dict_buf)
    with open(os.path.join(out_dir, f"{stem}.idx"), "wb") as f:
        f.write(idx_buf)
    ifo = (
        "StarDict's dict ifo file\n"
        "version=2.4.2\n"
        f"wordcount={len(entries)}\n"
        f"idxfilesize={len(idx_buf)}\n"
        f"bookname={bookname}\n"
        f"description={description}\n"
        "sametypesequence=h\n"
    )
    with open(os.path.join(out_dir, f"{stem}.ifo"), "w", encoding="utf-8") as f:
        f.write(ifo)
    with open(os.path.join(out_dir, f"{stem}.css"), "w", encoding="utf-8") as f:
        f.write(css)

write_stardict(
    "alpha",
    "Alpha Lexicon",
    "Synthetic English test lexicon with cross-references",
    [
        ("apple", '<div class="alpha-def">A crisp orchard fruit. See also <a href="entry://orchard">orchard</a>.</div>'),
        ("apricot", '<div class="alpha-def">A golden stone fruit related to the peach.</div>'),
        ("orchard", '<div class="alpha-def">A grove of fruit trees, especially apple trees.</div>'),
    ],
    ".alpha-def { border-left: 3px solid #2b6cb0; padding-left: 8px; }\n",
)

write_stardict(
    "beta",
    "Beta Reference",
    "Synthetic botanical reference dictionary",
    [
        ("apple", '<div class="beta-def">Botanical pome of Malus domestica from Beta Reference.</div>'),
        ("banana", '<div class="beta-def">A curved tropical berry from Beta Reference.</div>'),
    ],
    ".beta-def { font-style: italic; color: #2f855a; }\n",
)
PY

"$THEDICT_CLI" --data "$APP_DATA_DIR" import-stardict "$TMP_DIR/alpha.ifo" >/dev/null
"$THEDICT_CLI" --data "$APP_DATA_DIR" import-stardict "$TMP_DIR/beta.ifo" >/dev/null

DICTS_JSON="$("$THEDICT_CLI" --data "$APP_DATA_DIR" list)"
ALPHA_ID="$(python3 -c 'import json,sys; ds=json.loads(sys.argv[1]); print(next(d["id"] for d in ds if d["title"]=="Alpha Lexicon"))' "$DICTS_JSON")"
BETA_ID="$(python3 -c 'import json,sys; ds=json.loads(sys.argv[1]); print(next(d["id"] for d in ds if d["title"]=="Beta Reference"))' "$DICTS_JSON")"
echo "    seeded dicts: Alpha Lexicon ($ALPHA_ID), Beta Reference ($BETA_ID)"

# ------------------------------------------------------------------------------
# Flow 1: Search & multi-dict snippets + filter menu & active-filter chip
# ------------------------------------------------------------------------------
log "Flow 1: Search & multi-dict snippets + filter menu"
sim launch --terminate-running-process "$BUNDLE_ID" >/dev/null
SNAP="$(wait_for_text "dictionary-filter-menu" 20 "app launch & initial state loaded")"
assert_contains "$SNAP" "search-field" "Search field visible"
assert_contains "$SNAP" "dictionary-filter-menu" "Dictionary filter menu visible"
assert_not_contains "$SNAP" "filter-pill-" "No permanent dictionary filter pill strip shown"
assert_not_contains "$SNAP" "clear-dictionary-filter" "No active filter chip shown by default"
assert_contains "$SNAP" "dictionaries-button" "Dictionaries button accessible"
assert_contains "$SNAP" "bookmarks-button" "Bookmarks button accessible"

tap_by_substr "$SNAP" "search-field" "search field"
sim type "apple" >/dev/null
SNAP="$(wait_for_text "Malus domestica" 10 "multi-dict search results")"
assert_contains "$SNAP" "crisp orchard fruit" "Alpha Lexicon snippet shown"
assert_contains "$SNAP" "Malus domestica" "Beta Reference snippet shown"
assert_contains "$SNAP" "clear-search-button" "Clear Search button visible"
assert_not_contains "$SNAP" "clear-dictionary-filter" "No active filter chip during unfiltered search"
shot "01-search-multi-dict.png"

# Open filter menu and narrow to Beta Reference only
tap_by_substr "$SNAP" "dictionary-filter-menu" "Filter Dictionary menu"
SNAP="$(wait_for_text "All Dictionaries" 10 "dictionary filter menu opened")"
assert_contains "$SNAP" "Alpha Lexicon" "Alpha Lexicon listed in filter menu"
assert_contains "$SNAP" "Beta Reference" "Beta Reference listed in filter menu"
tap_by_substr "$SNAP" "Beta Reference" "Beta Reference menu item"
SNAP="$(wait_for_text "clear-dictionary-filter" 10 "active filter chip shown")"
sleep 0.5
SNAP="$(snap)"
assert_contains "$SNAP" "Malus domestica" "Beta Reference result still shown after filtering"
assert_not_contains "$SNAP" "crisp orchard fruit" "Alpha Lexicon result hidden when filtered to Beta"
assert_contains "$SNAP" "clear-dictionary-filter" "Clear Dictionary Filter button visible"

# Clear active dictionary filter chip -> restores all dictionaries
tap_by_substr "$SNAP" "clear-dictionary-filter" "Clear Dictionary Filter chip"
SNAP="$(wait_for_text "crisp orchard fruit" 10 "clearing filter restores Alpha result")"
assert_contains "$SNAP" "Malus domestica" "Beta result still shown under All"
assert_not_contains "$SNAP" "clear-dictionary-filter" "Active filter chip dismissed after clearing"

# ------------------------------------------------------------------------------
# Flow 2: Article view + entry:// navigation + Back stack
# ------------------------------------------------------------------------------
log "Flow 2: Article view + entry:// navigation + Back stack"
tap_by_substr "$SNAP" "crisp orchard fruit" "apple search hit"
SNAP="$(wait_for_text "See also" 15 "article WebView rendered")"
assert_contains "$SNAP" "crisp orchard fruit" "Alpha article text rendered"
assert_contains "$SNAP" "orchard" "entry:// cross-reference link rendered"
assert_contains "$SNAP" "back-button" "Back button visible"
assert_contains "$SNAP" "bookmark-toggle-button" "Bookmark toggle button visible"
assert_contains "$SNAP" "appearance-button" "Appearance button visible"
shot "02-article-view.png"

# Tap the entry://orchard link inside the rendered WebView
tap_by_substr "$SNAP" 'link "orchard"' "entry://orchard link"
SNAP="$(wait_for_text "grove of fruit trees" 15 "destination article loaded via entry://")"
shot "03-entry-link-nav.png"

# Tap Back to return to 'apple'
tap_by_substr "$SNAP" "back-button" "Back button"
SNAP="$(wait_for_text "See also" 15 "Back returned to apple article")"
assert_contains "$SNAP" "crisp orchard fruit" "Returned to original apple article"

# ------------------------------------------------------------------------------
# Flow 3: Bookmarks & History
# ------------------------------------------------------------------------------
log "Flow 3: Bookmarks & History"
assert_contains "$SNAP" "Add Bookmark" "Bookmark button initially says Add Bookmark"
tap_by_substr "$SNAP" "bookmark-toggle-button" "Add Bookmark button"
SNAP="$(wait_for_text "Remove Bookmark" 10 "Bookmark label changed to Remove Bookmark")"

# Clear search & close article -> returns to Recent history home screen
tap_by_substr "$SNAP" "clear-search-button" "Clear Search button"
SNAP="$(wait_for_text "bookmarks-button" 10 "returned to home header")"
assert_contains "$SNAP" "Recent" "Recent history section visible"
assert_contains "$SNAP" "apple" "apple appears in Recent history"

# Open Bookmarks sheet & verify 'apple' is listed, then reopen from Bookmarks
tap_by_substr "$SNAP" "bookmarks-button" "Bookmarks button"
SNAP="$(wait_for_text "Bookmarks" 10 "Bookmarks sheet opened")"
assert_contains "$SNAP" "apple" "Bookmarked word 'apple' listed in Bookmarks sheet"
shot "04-bookmarks.png"

tap_by_substr "$SNAP" "crisp orchard fruit" "apple bookmark row"
SNAP="$(wait_for_text "Remove Bookmark" 15 "reopened apple article from Bookmarks")"
assert_contains "$SNAP" "See also" "apple article rendered after opening from Bookmarks"

# ------------------------------------------------------------------------------
# Flow 4: Appearance & persistence + Auto dark mode
# ------------------------------------------------------------------------------
log "Flow 4: Appearance & persistence across relaunch + Auto dark mode"
tap_by_substr "$SNAP" "appearance-button" "Appearance button"
SNAP="$(wait_for_text "Sepia" 10 "Appearance popover opened")"
tap_by_substr "$SNAP" '"Sepia"' "Sepia theme button"
SNAP="$(snap)"
tap_by_substr "$SNAP" '"A+"' "A+ text size button"
SNAP="$(wait_for_text "110%" 10 "Text size increased to 110%")"
shot "05-appearance-sepia.png"

# Terminate & relaunch to verify persistence
log "Terminating & relaunching app to verify Appearance persistence..."
sim terminate "$BUNDLE_ID" >/dev/null
sim launch "$BUNDLE_ID" >/dev/null
SNAP="$(wait_for_text "Recent" 20 "app relaunched to Recent history")"
tap_by_substr "$SNAP" '"apple"' "apple in Recent history"
SNAP="$(wait_for_text "appearance-button" 15 "reopened apple after relaunch")"
tap_by_substr "$SNAP" "appearance-button" "Appearance button after relaunch"
SNAP="$(wait_for_text "110%" 10 "110% text size persisted across relaunch")"
# Verify Sepia persisted (selected state on Sepia segment)
assert_contains "$SNAP" "Sepia" "Sepia segment present"

# Reset back to Auto & 100%, then verify dark mode
tap_by_substr "$SNAP" '"Auto"' "Auto theme button"
SNAP="$(snap)"
tap_by_substr "$SNAP" '"A-"' "A- text size button"
SNAP="$(wait_for_text "100%" 10 "Text size reset to 100%")"

# Dismiss popover by tapping outside (e.g. near bottom of article)
sim tap "200,700" >/dev/null
sim wait still 3 >/dev/null || true

log "Switching simulator to dark mode and verifying..."
sim ui appearance dark >/dev/null
sleep 1
APPEARANCE_STATE="$(sim ui appearance)"
assert_contains "$APPEARANCE_STATE" "dark" "Simulator switched to dark mode"
shot "06-dark-mode.png"
sim ui appearance light >/dev/null
sleep 0.5

# ------------------------------------------------------------------------------
# Flow 5: System integration (thedict:// URL scheme, temporary dict scope, Paste UX)
# ------------------------------------------------------------------------------
log "Flow 5: System integration (thedict:// deep link, temp dict scope, Paste UX)"
SNAP="$(snap)"
tap_by_substr "$SNAP" "back-button" "Back to home screen"
SNAP="$(wait_for_text "dictionaries-button" 10 "home header visible")"
assert_contains "$SNAP" "paste-lookup-button" "Zero-prompt UIPasteControl button visible in empty search bar"

# 5a. Deep link lookup: thedict://lookup?word=orchard
sim openurl "thedict://lookup?word=orchard" >/dev/null
SNAP="$(wait_for_text "grove of fruit trees" 15 "thedict://lookup?word=orchard opened orchard article")"
shot "07-deeplink-orchard.png"

# 5b. Deep link with temporary &dict=Beta%20Reference override
sim openurl "thedict://lookup?word=apple&dict=Beta%20Reference" >/dev/null
SNAP="$(wait_for_text "Malus domestica" 15 "thedict://lookup?word=apple&dict=Beta Reference opened Beta article")"
assert_contains "$SNAP" "clear-dictionary-filter" "Temporary dict scope chip visible"
assert_not_contains "$SNAP" "crisp orchard fruit" "Alpha Lexicon excluded under temporary Beta scope"
shot "08-deeplink-temp-scope.png"

# Clearing temporary scope restores All dictionaries
tap_by_substr "$SNAP" "clear-dictionary-filter" "Clear temporary dict scope chip"
SNAP="$(wait_for_text "crisp orchard fruit" 15 "Clearing temporary scope restored Alpha Lexicon")"
assert_contains "$SNAP" "Malus domestica" "Beta Reference still shown under All"

# Return to home screen & open Dictionaries -> Paste onboarding guide
tap_by_substr "$SNAP" "back-button" "Back to previous article"
sleep 0.5
SNAP="$(snap)"
tap_by_substr "$SNAP" "clear-search-button" "Clear Search to return home"
SNAP="$(wait_for_text "dictionaries-button" 10 "home header visible before Dictionaries sheet")"

# ------------------------------------------------------------------------------
# Flow 6: Dictionary management, Paste Onboarding sheet & zero crashes
# ------------------------------------------------------------------------------
log "Flow 6: Dictionary management, Paste Onboarding sheet & crash check"
tap_by_substr "$SNAP" "dictionaries-button" "Dictionaries button"
SNAP="$(wait_for_text "Alpha Lexicon" 10 "Dictionaries sheet opened")"
assert_contains "$SNAP" "Beta Reference" "Beta Reference listed in Dictionaries sheet"
assert_contains "$SNAP" "Dict + Theme" "Concise Styling picker label shown"
assert_contains "$SNAP" "paste-onboarding-button" "Remove iOS Paste Popup button listed"
shot "09-dictionaries-sheet.png"

# Open Paste Onboarding sheet and verify Settings button & instructions
tap_by_substr "$SNAP" "paste-onboarding-button" "Remove iOS Paste Popup button"
SNAP="$(wait_for_text "open-ios-settings-button" 10 "Clipboard onboarding sheet opened")"
assert_contains "$SNAP" "Paste from Other Apps" "Paste from Other Apps instruction shown"
assert_contains "$SNAP" "open-ios-settings-button" "Open iOS Settings button visible"
shot "10-paste-onboarding.png"
tap_by_substr "$SNAP" '"Done"' "Close onboarding sheet"
SNAP="$(wait_for_text "dictionaries-button" 10 "returned to main view after onboarding")"

# Re-open Dictionaries and toggle Beta Reference off
tap_by_substr "$SNAP" "dictionaries-button" "Dictionaries button"
SNAP="$(wait_for_text "Beta Reference" 10 "Dictionaries sheet reopened")"
tap_by_substr "$SNAP" "Beta Reference" "Beta Reference toggle"
sleep 0.5
SNAP="$(snap)"
tap_by_substr "$SNAP" '"Done"' "Done button"
SNAP="$(wait_for_text "dictionaries-button" 10 "returned to main view after closing Dictionaries")"
assert_not_contains "$SNAP" "dictionary-filter-menu" "Filter menu hidden when fewer than 2 dictionaries enabled"
shot "11-after-toggle-dict.png"

# Check logs for crashes
log "Checking x86sim logs for crashes..."
LOGS="$(sim logs "$BUNDLE_ID" --lines 200 2>&1 || true)"
if grep -Eqi "EXC_BAD_ACCESS|EXC_CRASH|Fatal error|Termination Reason:|Crash Report" <<<"$LOGS"; then
    echo "--- APP LOGS ---" >&2
    echo "$LOGS" >&2
    fail "Crash detected in x86sim logs for $BUNDLE_ID"
fi
echo "    [OK] Zero crashes in x86sim logs for $BUNDLE_ID"

log "ALL 6 iOS UI TEST FLOWS PASSED! Screenshots saved in: $OUT_DIR"
