# shellcheck shell=bash
# iterm2.sh — iTerm2 settings inspection for chezmoi scripts
# Source from other scripts: source "{{ .chezmoi.sourceDir }}/shared/iterm2.sh"

# True when iTerm2 settings are stock: iTerm2 was launched, but the user
# customized nothing. First launch writes a settings file, so the file's
# existence alone does not mean there are settings to protect.
#
# Usage: iterm2_is_stock <live.plist> <manifest.plist> <DefaultBookmark.plist>
#
# Stock means both:
#   - no manifest-tracked setting differs from the manifest, profiles aside —
#     iTerm2 writes some tracked keys itself; importing an equal value is safe
#   - the only profile equals the one iTerm2 ships, apart from the keys that
#     iTerm2 fills in at first launch
# Anything else, including an unreadable file, is not stock — a wrong "no"
# costs a manual import, a wrong "yes" overwrites settings.
iterm2_is_stock() {
    python3 - "$1" "$2" "$3" 2>/dev/null <<'PY'
import plistlib
import sys

PROFILE_KEYS = {"New Bookmarks", "Default Bookmark Guid"}
FIRST_LAUNCH_KEYS = {
    "Description", "Guid", "Jobs to Ignore", "Prompt Before Closing 2",
    "Terminal Type", "Working Directory",
}


def load(path):
    with open(path, "rb") as f:
        return plistlib.load(f)


def comparable(profile):
    return {k: v for k, v in profile.items() if k not in FIRST_LAUNCH_KEYS}


live, manifest, shipped = (load(path) for path in sys.argv[1:4])
tracked = (set(live) & set(manifest)) - PROFILE_KEYS
if any(live[key] != manifest[key] for key in tracked):
    sys.exit(1)
profiles = live.get("New Bookmarks", [])
shipped_profile = shipped["New Bookmarks"][0] if "New Bookmarks" in shipped else shipped
if len(profiles) > 1 or any(comparable(p) != comparable(shipped_profile) for p in profiles):
    sys.exit(1)
PY
}
