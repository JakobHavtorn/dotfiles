#!/usr/bin/env bash
# ci-local.sh — lint checks for the dotfiles repo.
#
# Single source of truth for both local and CI runs.
# Called from .github/workflows/lint.yml and runnable as scripts/ci-local.sh.
#
# Usage: scripts/ci-local.sh
#
# Checks:
#   1. JSON template files parse as valid JSON
#   2. Shellcheck on all .sh files (severity: warning, matching CI)
#   3. set -euo pipefail present in all executable scripts
#   4. Chezmoi templates render for both identities (work, personal)
#   5. Session-log read/write contract round-trip (log.sh)
#   6. Env-file ensure-var contract round-trip (envfile.sh)
#
# Does NOT run the clean-install workflows — those need a fresh OS
# and have side effects unsuitable for a live machine.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

# shellcheck disable=SC1091
source "$REPO_ROOT/chezmoi/shared/log.sh"

_fail=0

log_section "lint checks"

# ---------------------------------------------------------------------------
# 1. Validate JSON template files
# ---------------------------------------------------------------------------
log_info "validating JSON templates..."
# Intentionally a list — adding more JSON templates later is trivial.
# shellcheck disable=SC2043
for _f in chezmoi/dot_config/opencode/cli.json.tmpl; do
    [[ -f "$_f" ]] || continue
    if python3 -c "import json; json.load(open('$_f'))" 2>/dev/null; then
        log_ok "$_f: valid JSON"
    else
        log_err "$_f: invalid JSON"
        _fail=1
    fi
done
unset _f

# ---------------------------------------------------------------------------
# 2. Shellcheck (severity: warning — same as CI)
# ---------------------------------------------------------------------------
if command -v shellcheck >/dev/null 2>&1; then
    log_info "running shellcheck..."
    # Only .sh files; .sh.tmpl contains Go template syntax ({{ }}) that
    # is not valid bash.
    _sc_files=()
    while IFS= read -r _f; do
        _sc_files+=("$_f")
    done < <(find chezmoi scripts -name '*.sh' \
        | grep -v '/shared/log.sh$' \
        | grep -v '/shared/env.sh$' \
        | grep -v '/shared/manifest.sh$' \
        | sort)
    if [[ ${#_sc_files[@]} -gt 0 ]]; then
        if shellcheck --severity=warning "${_sc_files[@]}" 2>&1; then
            log_ok "shellcheck (${#_sc_files[@]} files)"
        else
            log_err "shellcheck found issues"
            _fail=1
        fi
    fi
    unset _sc_files _f
else
    log_warn "shellcheck not found — skipping"
fi

# ---------------------------------------------------------------------------
# 3. Verify set -euo pipefail in all executable scripts
# ---------------------------------------------------------------------------
log_info "checking set -euo pipefail..."
_missing=0
while IFS= read -r _f; do
    [[ -f "$_f" ]] || continue
    case "$_f" in
        */shared/log.sh|*/shared/env.sh|*/shared/manifest.sh|*/shared/envfile.sh) continue ;;
    esac
    if ! grep -q 'set -euo pipefail' "$_f"; then
        log_err "missing 'set -euo pipefail': $_f"
        _missing=1
    fi
done < <(find chezmoi/run_before_* chezmoi/run_once_* chezmoi/run_onchange_* chezmoi/run_after_* scripts/*.sh chezmoi/shared/*.sh 2>/dev/null | sort)
if [[ $_missing -eq 0 ]]; then
    log_ok "all scripts have 'set -euo pipefail'"
else
    _fail=1
fi
unset _f _missing

# ---------------------------------------------------------------------------
# 4. Render templates for every identity case
# ---------------------------------------------------------------------------
if command -v chezmoi >/dev/null 2>&1; then
    log_info "rendering templates for every identity case..."
    _chezmoi_config="$(mktemp)"
    _chezmoi_cleanup() { rm -f "$_chezmoi_config"; }
    trap '_chezmoi_cleanup' EXIT

    _identity_config() {
        # $1: identity case, $2: config output path.
        # work: no identity_set — exercises the dig fallback for configs
        # written before identity_set existed. personal/dual: current
        # format; dual is IDENTITY="work,personal" with work primary.
        case "$1" in
            work)
                printf 'sourceDir = "%s"\n[data]\nidentity = "work"\n' "$REPO_ROOT" ;;
            personal)
                printf 'sourceDir = "%s"\n[data]\nidentity = "personal"\nidentity_set = ["personal"]\n' "$REPO_ROOT" ;;
            dual)
                printf 'sourceDir = "%s"\n[data]\nidentity = "work"\nidentity_set = ["work", "personal"]\n' "$REPO_ROOT" ;;
        esac > "$2"
    }

    # .chezmoidata.yaml (identities map) is always loaded from the source
    # dir, so only the identity fields go in the config.
    for _case in work personal dual; do
        _identity_config "$_case" "$_chezmoi_config"
        _tmpl_fail=0
        while IFS= read -r _f; do
            if ! chezmoi execute-template --config "$_chezmoi_config" --config-format toml < "$_f" > /dev/null 2>&1; then
                log_err "FAILED: $_f (identity=$_case)"
                chezmoi execute-template --config "$_chezmoi_config" --config-format toml < "$_f" 2>&1 || true
                _tmpl_fail=1
            fi
        done < <(find . -name '*.tmpl' -not -path './.git/*' -not -name '.chezmoi.toml.tmpl' | sort)
        if [[ $_tmpl_fail -eq 0 ]]; then
            log_ok "templates render (identity=$_case)"
        else
            _fail=1
        fi
    done

    # Identity scoping: an MCP server scoped to an identity renders only
    # when that identity is in the machine's identity_set; dual renders
    # both. Assert on the opencode render (synapse, handle, providers).
    _scope_want() { # $1 pattern, $2 expected (1 present / 0 absent)
        if [[ "$2" -eq 1 ]] && ! grep -qF "$1" <<<"$_render"; then
            log_err "identity=$_case: expected $1 in opencode.jsonc"
            _scope_fail=1
        elif [[ "$2" -eq 0 ]] && grep -qF "$1" <<<"$_render"; then
            log_err "identity=$_case: did not expect $1 in opencode.jsonc"
            _scope_fail=1
        fi
    }
    for _case in work personal dual; do
        _identity_config "$_case" "$_chezmoi_config"
        _render="$(chezmoi execute-template --config "$_chezmoi_config" --config-format toml < chezmoi/dot_config/opencode/opencode.jsonc.tmpl)"
        _scope_fail=0
        case "$_case" in
            work)     _scope_want '"synapse"' 1; _scope_want '"handle"' 0; _scope_want '"providers"' 1 ;;
            personal) _scope_want '"synapse"' 0; _scope_want '"handle"' 1; _scope_want '"providers"' 0 ;;
            dual)     _scope_want '"synapse"' 1; _scope_want '"handle"' 1; _scope_want '"providers"' 1 ;;
        esac
        if [[ $_scope_fail -eq 0 ]]; then
            log_ok "identity scoping (identity=$_case)"
        else
            _fail=1
        fi
    done

    unset -f _identity_config _scope_want
    unset _case _tmpl_fail _f _render _scope_fail
    _chezmoi_cleanup
    trap - EXIT
    unset _chezmoi_config _chezmoi_cleanup
else
    log_warn "chezmoi not found — skipping template rendering"
fi

# ---------------------------------------------------------------------------
# 5. Session-log read/write contract (log.sh)
# ---------------------------------------------------------------------------
# log.sh owns both sides of the session-log line format: the log_* write
# path and session_read. Round-trip them through the module's own
# functions under a sandboxed HOME — log.sh derives its state dir from
# $HOME at source time, so the real session log is never touched. The
# subshell keeps the re-source and its writes contained.
log_info "round-tripping session-log read/write contract..."
if (
    _rt_home="$(mktemp -d "${TMPDIR:-/tmp}/session-log-contract.XXXXXX")"
    [ -n "$_rt_home" ] || exit 1
    trap 'rm -rf "$_rt_home"' EXIT
    HOME="$_rt_home"
    # shellcheck disable=SC1091
    source "$REPO_ROOT/chezmoi/shared/log.sh"

    _rt_expect() {
        # $1 = label, $2 = expected output, $3 = actual output.
        if [ "$3" = "$2" ]; then
            log_ok "$1"
        else
            log_err "$1: expected [$2], got [$3]"
            exit 1
        fi
    }

    # A missing log reads as no output, exit 0.
    _rt_expect "read of missing log is empty" "" "$(session_read warn error defer)"

    # Round-trip every replayed level through the write functions — the
    # log file is what is under test, so the terminal echo is dropped.
    # The other levels must stay invisible to the read.
    log_warn "w-1 with  double  spaces" >/dev/null
    log_err "e-1 (punctuation: ok?)" >/dev/null 2>&1
    log_defer "d-1 fix hint" >/dev/null
    log_ok "not replayed" >/dev/null
    log_info "not replayed" >/dev/null
    log_skip "not replayed" >/dev/null
    _rt_expect "levels, order, and messages round-trip" \
        $'warn w-1 with  double  spaces\nerror e-1 (punctuation: ok?)\ndefer d-1 fix hint' \
        "$(session_read warn error defer)"
    _rt_expect "single-level read" \
        $'defer d-1 fix hint' \
        "$(session_read defer)"
    _rt_expect "read of a never-written level is empty" "" "$(session_read section)"

    # An unreadable log reads as no output, exit 0. Point _SESSION_LOG at
    # a directory, read, then restore — so the assertion's own log_ok
    # writes to a usable log.
    _rt_real_log="$_SESSION_LOG"
    mkdir "$_rt_home/log-is-a-dir"
    _SESSION_LOG="$_rt_home/log-is-a-dir"
    _rt_unreadable="$(session_read warn)"
    _SESSION_LOG="$_rt_real_log"
    _rt_expect "read of unreadable log is empty" "" "$_rt_unreadable"
); then
    log_ok "session-log contract holds"
else
    log_err "session-log read/write contract broken"
    _fail=1
fi

# ---------------------------------------------------------------------------
# 6. Env-file ensure-var contract (envfile.sh)
# ---------------------------------------------------------------------------
# envfile_ensure owns the ensure-var operation and its source priority:
# call-site value, then shell env (explicit override), then the env
# file, then warn. Round-trip every path under a sandboxed HOME —
# envfile.sh derives the env-file path from $HOME at source time (the
# session-log pattern), so the real ~/.env is never touched. The
# subshell keeps the re-source and its writes contained.
log_info "round-tripping env-file ensure-var contract..."
if (
    _rt_home="$(mktemp -d "${TMPDIR:-/tmp}/envfile-contract.XXXXXX")"
    [ -n "$_rt_home" ] || exit 1
    trap 'rm -rf "$_rt_home"' EXIT
    HOME="$_rt_home"
    # shellcheck disable=SC1091
    source "$REPO_ROOT/chezmoi/shared/log.sh"
    # shellcheck disable=SC1091
    source "$REPO_ROOT/chezmoi/shared/envfile.sh"

    _rt_expect() {
        # $1 = label, $2 = expected output, $3 = actual output.
        if [ "$3" = "$2" ]; then
            log_ok "$1"
        else
            log_err "$1: expected [$2], got [$3]"
            exit 1
        fi
    }

    _rt_target="$_rt_home/hermes.env"

    # write: the call-site value lands in the env file, verbatim.
    envfile_ensure RT_ONE "rt-one fix hint" "value-one" >/dev/null
    _rt_expect "call-site value written verbatim" \
        "RT_ONE=value-one" "$(head -1 "$HOME/.env")"

    # present: already in the target — no second copy, no rewrite.
    envfile_ensure RT_ONE "rt-one fix hint" "value-two" >/dev/null
    _rt_expect "present is idempotent" \
        "RT_ONE=value-one" "$(head -1 "$HOME/.env")"
    _rt_expect "target stays single-line" \
        "1" "$(wc -l < "$HOME/.env" | tr -d ' ')"

    # read: the env file is the fallback source — its value crosses
    # into another target (--in), like the Hermes profile .env.
    envfile_ensure --in "$_rt_target" RT_ONE "rt-one fix hint" >/dev/null
    _rt_expect "env-file value crosses into the --in target" \
        "RT_ONE=value-one" "$(head -1 "$_rt_target")"

    # override: the shell env beats the env file.
    echo "RT_TWO=envfile-value" >> "$HOME/.env"
    export RT_TWO=shell-value
    envfile_ensure --in "$_rt_target" RT_TWO "rt-two fix hint" >/dev/null
    unset RT_TWO
    _rt_expect "shell env overrides the env file" \
        "RT_TWO=shell-value" "$(grep '^RT_TWO=' "$_rt_target")"

    # the call-site value beats the shell env — the authoritative-source
    # semantics the 86 call site depends on.
    export RT_FOUR=shell-value
    envfile_ensure RT_FOUR "rt-four fix hint" "plugin-value" >/dev/null
    unset RT_FOUR
    _rt_expect "call-site value overrides the shell env" \
        "RT_FOUR=plugin-value" "$(grep '^RT_FOUR=' "$HOME/.env")"

    # absent: no value resolves anywhere — warn with the message, write
    # nothing, return 0 (a warn must not kill the caller under set -e).
    # The warn is asserted through the session log — log.sh's own read
    # side, the same contract section 5 round-trips.
    if envfile_ensure --in "$_rt_target" RT_THREE "rt-three fix hint" >/dev/null; then
        log_ok "absent returns 0"
    else
        log_err "absent must return 0"
        exit 1
    fi
    _rt_expect "absent warns with the call-site message" \
        "warn rt-three fix hint" "$(session_read warn)"
    _rt_expect "absent writes nothing" \
        "" "$(grep '^RT_THREE=' "$_rt_target" || true)"
); then
    log_ok "env-file ensure-var contract holds"
else
    log_err "env-file ensure-var contract broken"
    _fail=1
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
if [[ $_fail -eq 0 ]]; then
    log_ok "all checks passed"
    exit 0
else
    log_err "some checks failed"
    exit 1
fi
