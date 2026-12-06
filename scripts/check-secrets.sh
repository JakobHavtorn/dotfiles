#!/usr/bin/env bash
# check-secrets.sh — block committing what looks like private keys and tokens.
#
# Pre-commit enforcement rides on the existing ci-local hook (pre-commit
# stashes unstaged files, so the tree this scans during a commit is the
# staged tree); dump.sh runs it over its staged capture before committing;
# CI runs it via ci-local. Scans the files given as arguments — with none,
# every tracked file. Hits print file:line only, never the matching text,
# so the check cannot echo what it detects. Last-resort bypass:
# git commit --no-verify — know why you are using it.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

files=()
if [ "$#" -gt 0 ]; then
    files=("$@")
else
    while IFS= read -r _f; do files+=("$_f"); done < <(git ls-files)
fi

# Paths deleted in the index are fine to skip.
scan=()
for _f in "${files[@]}"; do
    [ -f "$_f" ] && scan+=("$_f")
done
[ "${#scan[@]}" -gt 0 ] || exit 0

_fail=0

_hits() { # $1: icase (yes|no), $2: label, $3: ERE — prints file:line only
    local _flags=(-InE)
    [ "$1" = "yes" ] && _flags=(-InEi)
    local _lines
    _lines="$(grep "${_flags[@]}" -- "$3" "${scan[@]}" 2>/dev/null | cut -d: -f1,2 || true)"
    if [ -n "$_lines" ]; then
        printf '  ✗ %s (matching text not shown):\n' "$2"
        while IFS= read -r _l; do printf '    %s\n' "$_l"; done <<<"$_lines"
        _fail=1
    fi
}

_hits no  "private key block"         '-----BEGIN [A-Z ]*PRIVATE KEY'
_hits no  "GitHub token"              'gh[pousr]_[A-Za-z0-9]{36}'
_hits no  "GitHub fine-grained PAT"   'github_pat_[A-Za-z0-9_]{22,}'
_hits no  "AWS access key id"         'AKIA[0-9A-Z]{16}'
_hits no  "Slack token"               'xox[baprs]-[A-Za-z0-9-]{10,}'
_hits no  "Google API key"            'AIza[0-9A-Za-z_-]{35}'
_hits no  "OpenAI-style key"          'sk-[A-Za-z0-9_-]{20,}'
_hits no  "JWT"                       'eyJ[A-Za-z0-9_-]+\.eyJ[A-Za-z0-9_-]+\.'
_hits yes "secret-bearing JSON field" '"(api[_-]?key|token|secret|password)"[[:space:]]*:[[:space:]]*"[^"{}$][^"]{7,}'

# Key-like filenames carry material by shape, whatever the content.
for _f in "${scan[@]}"; do
    case "$(basename "$_f")" in
        id_rsa*|id_dsa*|id_ecdsa*|id_ed25519*|*.pem|*.p12|*.pfx|*.key)
            printf '  ✗ key-like filename: %s\n' "$_f"
            _fail=1
            ;;
    esac
done

if [ "$_fail" -eq 0 ]; then
    echo "  ✓ no private keys or token shapes"
    exit 0
fi
echo "  secret-shaped content found — remove it, or rotate if already exposed" >&2
exit 1
