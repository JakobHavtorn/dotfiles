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
#   4. Chezmoi templates render for every identity case (work, personal,
#      dual, dual-codex), with harness profile resolution checked and MCP
#      parity: the three templated harness renders match
#      the server list in .chezmoidata.yaml in both directions, and the
#      registrar scripts register/remove exactly the listed servers
#   5. Session-log read/write contract round-trip (log.sh)
#   6. MCP registrar contract round-trip (mcp.sh): Codex upsert
#      idempotence, duplicate-table and subtable healing, top-level key
#      set, bearer-token and OAuth client resolution
#   7. Env-file ensure-var contract round-trip (envfile.sh)
#   8. Shared-function sourcing contract for run scripts
#   9. Secret-pattern scan (check-secrets.sh)
#  10. iTerm2 stock-settings contract (iterm2.sh)
# 11. Paseo seed gating contract (run_after_87-paseo-config)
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
        # Sourced libraries: the caller sets -euo pipefail; a library
        # must not enable errexit mid-source.
        */shared/log.sh|*/shared/env.sh|*/shared/manifest.sh|*/shared/mcp.sh|*/shared/envfile.sh|*/shared/iterm2.sh) continue ;;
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
            dual-codex)
                # Config data overrides .chezmoidata.yaml: tests the codex adapter.
                printf 'sourceDir = "%s"\n[data]\nidentity = "work"\nidentity_set = ["work", "personal"]\n[data.coding_agents.profiles.personal]\nidentity = "personal"\nharnesses = ["claude", "codex"]\n' "$REPO_ROOT" ;;
        esac > "$2"
    }

    # .chezmoidata.yaml (identities map) is always loaded from the source
    # dir, so only the identity fields go in the config.
    for _case in work personal dual dual-codex; do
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

    # Identity scoping, non-MCP part: the providers block is work-only.
    # MCP server scoping is asserted below by parity against the server
    # list, which subsumes the old synapse/handle spot checks.
    _providers_want() { # $1 expected (1 present / 0 absent)
        if [[ "$1" -eq 1 ]] && ! grep -qF '"providers"' <<<"$_render"; then
            log_err "identity=$_case: expected providers in opencode.jsonc"
            _scope_fail=1
        elif [[ "$1" -eq 0 ]] && grep -qF '"providers"' <<<"$_render"; then
            log_err "identity=$_case: did not expect providers in opencode.jsonc"
            _scope_fail=1
        fi
    }
    for _case in work personal dual; do
        _identity_config "$_case" "$_chezmoi_config"
        _render="$(chezmoi execute-template --config "$_chezmoi_config" --config-format toml < chezmoi/dot_config/opencode/opencode.jsonc.tmpl)"
        _scope_fail=0
        case "$_case" in
            work)     _providers_want 1 ;;
            personal) _providers_want 0 ;;
            dual)     _providers_want 1 ;;
        esac
        if [[ $_scope_fail -eq 0 ]]; then
            log_ok "providers scoping (identity=$_case)"
        else
            _fail=1
        fi
    done

    # MCP parity — the server list in .chezmoidata.yaml is the one
    # origin. For every identity case, each templated harness render must
    # be valid JSON and carry exactly the visible server set: a server in
    # the data but missing from a render fails; a render carrying an
    # unlisted server fails. Both directions, per identity case.
    _mcp_expected_tmpl='{{ $ids := dig "identity_set" (list .identity) . }}{{ range $n, $s := .coding_agents.mcp.servers }}{{ if or (eq (dig "identity" "" $s) "") (has (dig "identity" "" $s) $ids) }}{{ $n }}
{{ end }}{{ end }}'
    _mcp_servers() { # $1: rendered config on stdin → sorted server names
        python3 -c '
import json, sys
d = json.load(sys.stdin)
servers = d.get("mcpServers") or d.get("mcp", {}).get("servers", {})
if servers:
    print("\n".join(sorted(servers)))
'
    }
    for _case in work personal dual; do
        _identity_config "$_case" "$_chezmoi_config"
        _expected="$(printf '%s' "$_mcp_expected_tmpl" | chezmoi execute-template --config "$_chezmoi_config" --config-format toml || true)"
        _parity_fail=0
        for _f in \
            chezmoi/dot_config/opencode/opencode.jsonc.tmpl \
            chezmoi/dot_omp/private_agent/mcp.json.tmpl \
            chezmoi/dot_pi/agent/mcp.json.tmpl; do
            if ! _render="$(chezmoi execute-template --config "$_chezmoi_config" --config-format toml < "$_f")"; then
                log_err "MCP render failed: $_f (identity=$_case)"
                _parity_fail=1
                continue
            fi
            if ! _actual="$(printf '%s' "$_render" | _mcp_servers)"; then
                log_err "MCP render is not valid JSON: $_f (identity=$_case)"
                _parity_fail=1
                continue
            fi
            if [[ "$_expected" != "$_actual" ]]; then
                log_err "MCP parity broken: $_f (identity=$_case)"
                log_err "  expected: [$_expected]"
                log_err "  actual:   [$_actual]"
                _parity_fail=1
            fi
        done
        if [[ $_parity_fail -eq 0 ]]; then
            log_ok "mcp parity, all three templated harnesses (identity=$_case)"
        else
            _fail=1
        fi
    done

    # Registrar parity — every server in the list appears in each
    # harness's rendered registrar script with the right verb, per
    # harness profile: register where the profile serves the server's
    # identity, remove elsewhere. Both directions, per identity case.
    _reg_calls_tmpl='{{ range $p := includeTemplate "harness-profiles" (dict "harness" (env "_REG_HARNESS") "data" .) | fromJson }}{{ range $n, $s := $.coding_agents.mcp.servers }}{{ if or (eq (dig "identity" "" $s) "") (has (dig "identity" "" $s) $p.ids) }}{{ $p.name }} register {{ $n }}
{{ else }}{{ $p.name }} remove {{ $n }}
{{ end }}{{ end }}{{ end }}'
    _reg_expected() { # $1 harness → sorted "profile verb name" lines from the data
        printf '%s' "$_reg_calls_tmpl" \
            | _REG_HARNESS="$1" chezmoi execute-template --config "$_chezmoi_config" --config-format toml \
            | sort
    }
    _reg_calls() { # $1 harness, $2 rendered script → sorted "profile verb name" lines
        local _re
        case "$1" in
            claude) _re='claude_(register_[a-z_]+|remove) "[a-z0-9_-]+"' ;;
            codex)  _re='mcp_codex_(upsert|remove) "[$]CODEX_CONFIG" "[a-z0-9_-]+"' ;;
        esac
        awk -v re="$_re" '
            /^# ── profile: / { profile = $4; next }
            match($0, re) {
                call = substr($0, RSTART, RLENGTH)
                verb = (call ~ /remove/) ? "remove" : "register"
                n = split(call, parts, "\"")
                print profile, verb, parts[n - 1]
            }
        ' <<<"$2" | sort
    }
    for _case in work personal dual dual-codex; do
        _identity_config "$_case" "$_chezmoi_config"
        _parity_fail=0
        for _h in claude codex; do
            _f="chezmoi/run_onchange_after_86-$_h-mcp.sh.tmpl"
            if ! _render="$(chezmoi execute-template --config "$_chezmoi_config" --config-format toml < "$_f")"; then
                log_err "registrar render failed: $_f (identity=$_case)"
                _parity_fail=1
                continue
            fi
            _want="$(_reg_expected "$_h" || true)"
            _got="$(_reg_calls "$_h" "$_render")"
            if [[ -z "$_want" || "$_want" != "$_got" ]]; then
                log_err "registrar parity broken: $_f (identity=$_case)"
                log_err "  expected: [$_want]"
                log_err "  actual:   [$_got]"
                _parity_fail=1
            fi
        done
        if [[ $_parity_fail -eq 0 ]]; then
            log_ok "registrar parity per profile, claude + codex (identity=$_case)"
        else
            _fail=1
        fi
    done

    # Fish launchers match the active non-default profiles.
    _prof_tmpl='{{ range $h, $_ := .coding_agents.profile_harnesses }}{{ range $p := includeTemplate "harness-profiles" (dict "harness" $h "data" $) | fromJson }}{{ if not $p.default }}{{ $h }}-{{ $p.name }}
{{ end }}{{ end }}{{ end }}'
    for _case in work personal dual dual-codex; do
        _identity_config "$_case" "$_chezmoi_config"
        _want="$(printf '%s' "$_prof_tmpl" | chezmoi execute-template --config "$_chezmoi_config" --config-format toml | sort)"
        _got="$(chezmoi execute-template --config "$_chezmoi_config" --config-format toml \
            < chezmoi/dot_config/fish/conf.d/harness-profiles.fish.tmpl \
            | sed -n 's/^function \([a-z0-9_-]*\) .*/\1/p' | sort)"
        case "$_case" in
            work|personal) _expect_set="" ;;
            dual)          _expect_set="claude-personal" ;;
            dual-codex)    _expect_set=$'claude-personal\ncodex-personal' ;;
        esac
        if [[ "$_want" == "$_expect_set" && "$_got" == "$_expect_set" ]]; then
            log_ok "harness profiles (identity=$_case): [${_got//$'\n'/, }]"
        else
            log_err "harness profiles broken (identity=$_case)"
            log_err "  expected:  [$_expect_set]"
            log_err "  resolved:  [$_want]"
            log_err "  launchers: [$_got]"
            _fail=1
        fi
    done

    unset -f _identity_config _providers_want _mcp_servers _reg_expected _reg_calls
    unset _case _tmpl_fail _f _render _scope_fail _parity_fail _expected _actual _want _got _h _prof_tmpl _expect_set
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
# 6. MCP registrar contract (shared/mcp.sh)
# ---------------------------------------------------------------------------
# mcp_codex_upsert is the duplicate-table guard: run it twice against a
# scratch config and there must be exactly one table after — the TOML
# duplicate-table bug the old per-server scripts shipped (unguarded
# append re-run by any chezmoidata edit) must stay structurally
# impossible. Sandbox HOME so log.sh writes its session log under a temp
# dir; the functions under test take config paths, never live state.
log_info "round-tripping MCP registrar contract..."
if (
    _rt_home="$(mktemp -d "${TMPDIR:-/tmp}/mcp-registrar-contract.XXXXXX")"
    [ -n "$_rt_home" ] || exit 1
    trap 'rm -rf "$_rt_home"' EXIT
    HOME="$_rt_home"
    # shellcheck disable=SC1091
    source "$REPO_ROOT/chezmoi/shared/log.sh"
    # shellcheck disable=SC1091
    source "$REPO_ROOT/chezmoi/shared/envfile.sh"
    # shellcheck disable=SC1091
    source "$REPO_ROOT/chezmoi/shared/mcp.sh"

    _rt_cfg="$_rt_home/scratch-config.toml"
    _rt_seed='# hand-managed section
[model]
model = "gpt-5"

[mcp_servers.obsidian]
url = "http://127.0.0.1:27123/mcp"
bearer_token_env_var = "OBSIDIAN_LOCAL_REST_MCP_TOKEN"
'
    printf '%s' "$_rt_seed" > "$_rt_cfg"

    _rt_expect() {
        # $1 = label, $2 = expected output, $3 = actual output.
        if [ "$3" = "$2" ]; then
            log_ok "$1"
        else
            log_err "$1: expected [$2], got [$3]"
            exit 1
        fi
    }
    _rt_tables() { # $1 server — count of its tables in the scratch config
        grep -c "^\[mcp_servers\.$1\]$" "$_rt_cfg" || true
    }

    # Upsert handle twice — the second run must not append a second table.
    mcp_codex_upsert "$_rt_cfg" "handle" <<'EOF'
command = "uvx"
args = ["handle-mcp@latest"]
EOF
    mcp_codex_upsert "$_rt_cfg" "handle" <<'EOF'
command = "uvx"
args = ["handle-mcp@latest"]
EOF
    _rt_expect "double upsert leaves one table" 1 "$(_rt_tables handle)"

    # A config already carrying duplicates — the shipped bug — heals to one.
    printf '\n[mcp_servers.handle]\ncommand = "uvx"\n' >> "$_rt_cfg"
    mcp_codex_upsert "$_rt_cfg" "handle" <<'EOF'
command = "uvx"
args = ["handle-mcp@latest"]
EOF
    _rt_expect "upsert heals duplicate tables" 1 "$(_rt_tables handle)"
    _rt_expect "upsert refreshes the body" 1 "$(grep -c '^args = \["handle-mcp@latest"\]$' "$_rt_cfg" || true)"

    # Remove deletes the whole table and only that table.
    mcp_codex_remove "$_rt_cfg" "handle"
    _rt_expect "remove deletes the table" 0 "$(_rt_tables handle)"
    _rt_expect "remove keeps other tables" 1 "$(_rt_tables obsidian)"
    _rt_expect "remove keeps hand-managed section" 1 "$(grep -c '^\[model\]$' "$_rt_cfg" || true)"

    # Codex writes [mcp_servers.<name>.oauth] itself on login; upsert must
    # replace it with the table, or TOML gets a duplicate subtable.
    printf '\n[mcp_servers.slack]\nurl = "u"\n\n[mcp_servers.slack.oauth]\ncallback_url = "c"\n' >> "$_rt_cfg"
    mcp_codex_upsert "$_rt_cfg" "slack" <<'EOF'
url = "u"

[mcp_servers.slack.oauth]
client_id = "id1"
EOF
    _rt_expect "upsert leaves one oauth subtable" 1 "$(grep -c '^\[mcp_servers\.slack\.oauth\]$' "$_rt_cfg" || true)"
    _rt_expect "upsert drops stale subtable keys" 0 "$(grep -c '^callback_url' "$_rt_cfg" || true)"
    mcp_codex_remove "$_rt_cfg" "slack"
    _rt_expect "remove deletes subtables" 0 "$(grep -c '^\[mcp_servers\.slack' "$_rt_cfg" || true)"

    # Top-level keys go before the first table, once; table keys survive.
    printf '\n[tbl]\nport = 1\n' >> "$_rt_cfg"
    mcp_codex_set_top "$_rt_cfg" port 2
    mcp_codex_set_top "$_rt_cfg" port 3
    _rt_expect "set_top writes the first line" "port = 3" "$(head -1 "$_rt_cfg")"
    _rt_expect "set_top keeps one top-level copy" 1 "$(grep -c '^port = 3$' "$_rt_cfg" || true)"
    _rt_expect "set_top leaves table keys alone" 1 "$(grep -c '^port = 1$' "$_rt_cfg" || true)"

    # Bearer-token resolution: env var first, then token file; absent
    # file and empty field are failures the caller turns into skip/defer.
    _rt_json="$_rt_home/token.json"
    # Fixture values stay short (under check-secrets.sh's 8-char threshold)
    # so the secret-shape rule never flags its own test data.
    printf '{"apiKey": "kf1"}\n' > "$_rt_json"
    _rt_expect "token from file" "kf1" "$(mcp_bearer_token RT_TOKEN "$_rt_json" apiKey)"
    # shellcheck disable=SC2034 # used indirectly via ${!_env} in mcp_bearer_token
    RT_TOKEN=key-from-env
    _rt_expect "token from env var" "key-from-env" "$(mcp_bearer_token RT_TOKEN "" "")"
    if mcp_bearer_token RT_TOKEN2 "$_rt_home/absent.json" apiKey; then
        log_err "absent token file must fail"
        exit 1
    else
        log_ok "absent token file fails"
    fi
    printf '{"apiKey": ""}\n' > "$_rt_json"
    if mcp_bearer_token RT_TOKEN3 "$_rt_json" apiKey; then
        log_err "empty token field must fail"
        exit 1
    else
        log_ok "empty token field fails"
    fi

    # OAuth client fields: literal first, then env var; a named but
    # empty env var defers.
    _rt_expect "oauth value from literal" "lit" "$(mcp_oauth_value s lit RT_OAUTH)"
    # shellcheck disable=SC2034 # used indirectly via ${!_env} in mcp_oauth_value
    RT_OAUTH=from-env
    _rt_expect "oauth value from env var" "from-env" "$(mcp_oauth_value s "" RT_OAUTH)"
    _rt_expect "oauth value without source is empty" "" "$(mcp_oauth_value s "" "")"
    if mcp_oauth_value s "" RT_OAUTH_UNSET >/dev/null; then
        log_err "empty oauth env var must defer"
        exit 1
    else
        log_ok "empty oauth env var defers"
    fi

    # ~/.env materialization is append-once; a hand-rotated value wins.
    mcp_env_ensure "$_rt_home/env-file" RT_NAME key1
    mcp_env_ensure "$_rt_home/env-file" RT_NAME key2
    _rt_expect "env ensure is idempotent" "RT_NAME=key1" "$(grep '^RT_NAME=' "$_rt_home/env-file")"
); then
    log_ok "MCP registrar contract holds"
else
    log_err "MCP registrar contract broken"
    _fail=1
fi

# ---------------------------------------------------------------------------
# 7. Env-file ensure-var contract (envfile.sh)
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
# 8. Shared-function sourcing contract (rendered run scripts)
# ---------------------------------------------------------------------------
# A run script sources the defining file of every shared/ function its
# call graph reaches — a called function's own calls count too
# (mcp_bearer_resolve calls log_skip, so its callers need log.sh), but
# sourcing a file alone requires nothing: bash needs the definition only
# when the call happens. The graph is recomputed from the rendered script
# every run, so a call site added later fails the build until its source
# line follows. Rendering catches what CI cannot execute — guarded layers
# never run in clean-install, so an undefined-function bug ships to the
# first real machine otherwise (the 88-hermes envfile_ensure breakage).
# Scope: chezmoi run scripts. scripts/*.sh are dev-run and shellchecked.
log_info "checking shared-function sourcing in run scripts..."
if command -v chezmoi >/dev/null 2>&1; then
    _sc_config="$(mktemp)"
    _sc_bdir="$(mktemp -d)"
    _sc_cleanup() { rm -f "$_sc_config"; rm -rf "$_sc_bdir"; }
    trap '_sc_cleanup' EXIT
    printf 'sourceDir = "%s"\n[data]\nidentity = "work"\n' "$REPO_ROOT" > "$_sc_config"

    # Definition map: one "<function> <file>" line per shared function,
    # each function's comment-stripped body cached for the closure walk.
    _sc_defs=""
    for _sc_f in chezmoi/shared/*.sh; do
        while IFS= read -r _sc_fn; do
            _sc_defs+="$_sc_fn $_sc_f"$'\n'
            awk -v _hdr="$_sc_fn() {" '
                $0 == _hdr { _in = 1; next }
                _in && $0 == "}" { exit }
                _in { print }
            ' "$_sc_f" | grep -v '^[[:space:]]*#' > "$_sc_bdir/$_sc_fn"
        done < <(grep -oE '^[a-zA-Z_][a-zA-Z0-9_]*\(\)' "$_sc_f" | tr -d '()')
    done

    _sc_nfail=0
    while IFS= read -r _sc_tmpl; do
        _sc_rendered="$(mktemp)"
        if ! chezmoi execute-template --config "$_sc_config" --config-format toml \
            < "$_sc_tmpl" > "$_sc_rendered" 2>/dev/null; then
            log_err "cannot render: $_sc_tmpl"
            _sc_nfail=1
            rm -f "$_sc_rendered"
            continue
        fi
        # Full-line comments stripped — a mention in a comment is not a call.
        _sc_code="$(grep -v '^[[:space:]]*#' "$_sc_rendered")"
        rm -f "$_sc_rendered"
        # Call-graph closure: work starts as the script's own code and
        # grows by each reached function's cached body until no new
        # shared function matches; seen keeps the expanded functions.
        # Sourcing a file alone requires nothing — the call decides.
        _sc_work="$_sc_code"
        _sc_seen=""
        _sc_needed=""
        _sc_changed=1
        while (( _sc_changed )); do
            _sc_changed=0
            while IFS= read -r _sc_pair; do
                [[ -n "$_sc_pair" ]] || continue
                _sc_fn="${_sc_pair%% *}"
                _sc_file="${_sc_pair#* }"
                grep -qx "$_sc_fn" <<<"$_sc_seen" && continue
                grep -qw "$_sc_fn" <<<"$_sc_work" || continue
                _sc_seen+="$_sc_fn"$'\n'
                _sc_work+="$(cat "$_sc_bdir/$_sc_fn")"$'\n'
                _sc_def="$(basename "$_sc_file")"
                grep -qx "$_sc_def" <<<"$_sc_needed" || _sc_needed+="$_sc_def"$'\n'
                _sc_changed=1
            done <<<"$_sc_defs"
        done
        while IFS= read -r _sc_def; do
            [[ -n "$_sc_def" ]] || continue
            grep -q "shared/$_sc_def" <<<"$_sc_code" && continue
            log_err "$(basename "$_sc_tmpl") calls shared/$_sc_def functions without sourcing the file"
            _sc_nfail=1
        done <<<"$_sc_needed"
    done < <(find chezmoi -maxdepth 1 -name 'run_*.sh.tmpl' | sort)

    if [[ $_sc_nfail -eq 0 ]]; then
        log_ok "run scripts source every shared function they call"
    else
        _fail=1
    fi

    _sc_cleanup
    trap - EXIT
    unset _sc_config _sc_cleanup _sc_defs _sc_nfail _sc_tmpl _sc_rendered \
        _sc_code _sc_work _sc_seen _sc_needed _sc_changed _sc_def \
        _sc_bdir _sc_fn _sc_file _sc_f _sc_pair
else
    log_warn "chezmoi not found — skipping sourcing contract"
fi

# ---------------------------------------------------------------------------
# 9. Secret shapes (scripts/check-secrets.sh)
# ---------------------------------------------------------------------------
# Private-key blocks, known token shapes, secret-bearing JSON fields,
# key-like filenames — the safety net behind dump.sh's secret-store
# exclusion (the obsidian-local-rest-api data.json of 2026-12-06 shipped
# exactly this way). Hits print file:line only, never the content, so
# the check itself cannot leak what it detects.
log_info "scanning for private keys and token shapes..."
if ! bash "$REPO_ROOT/scripts/check-secrets.sh"; then
    log_err "secret-shaped content found — see file:line above"
    _fail=1
fi

# ---------------------------------------------------------------------------
# 10. iTerm2 stock-settings contract (iterm2.sh)
# ---------------------------------------------------------------------------
# iterm2_is_stock decides whether 87-iterm2-config may replace the live
# settings. A wrong "yes" destroys settings, so every kind of
# customization must read as not stock. Fixtures are generated; the real
# iTerm2 domain is never read.
log_info "checking iterm2 stock-settings contract..."
if (
    _rt_dir="$(mktemp -d "${TMPDIR:-/tmp}/iterm2-contract.XXXXXX")"
    [ -n "$_rt_dir" ] || exit 1
    trap 'rm -rf "$_rt_dir"' EXIT
    # shellcheck disable=SC1091
    source "$REPO_ROOT/chezmoi/shared/iterm2.sh"

    python3 - "$_rt_dir" <<'PY'
import plistlib
import sys

shipped = {"Name": "Default", "Normal Font": "Monaco 12", "Terminal Type": "xterm"}
stock = {**shipped, "Guid": "A", "Terminal Type": "xterm-256color", "Working Directory": "/Users/x"}


def settings(*profiles, **extra):
    return {"New Bookmarks": list(profiles), "Default Bookmark Guid": "A", "NoSyncX": 1, **extra}


fixtures = {
    "shipped": shipped,
    "manifest": {"New Bookmarks": [], "Default Bookmark Guid": "B", "TabStyle": 1},
    "stock": settings(stock),
    "no-profiles": {"NoSyncX": 1},
    "edited-profile": settings({**stock, "Normal Font": "Fira 14"}),
    "extra-profile-key": settings({**stock, "Shortcut": "1"}),
    "second-profile": settings(stock, {**stock, "Guid": "C"}),
    "equal-tracked-setting": settings(stock, TabStyle=1),
    "changed-tracked-setting": settings(stock, TabStyle=2),
}
for name, data in fixtures.items():
    with open(f"{sys.argv[1]}/{name}.plist", "wb") as f:
        plistlib.dump(data, f)
PY

    _rt_verdict() {
        # $1 = live fixture, $2 = shipped fixture (default: shipped).
        if iterm2_is_stock "$_rt_dir/$1.plist" "$_rt_dir/manifest.plist" "$_rt_dir/${2:-shipped}.plist"; then
            echo stock
        else
            echo custom
        fi
    }
    _rt_expect() {
        # $1 = expected verdict, $2... = _rt_verdict arguments.
        local _want="$1" _got
        shift
        _got="$(_rt_verdict "$@")"
        if [ "$_got" = "$_want" ]; then
            log_ok "$* is $_want"
        else
            log_err "$*: expected [$_want], got [$_got]"
            exit 1
        fi
    }

    _rt_expect stock stock
    _rt_expect stock no-profiles
    _rt_expect custom edited-profile
    _rt_expect custom extra-profile-key
    _rt_expect custom second-profile
    _rt_expect stock equal-tracked-setting
    _rt_expect custom changed-tracked-setting
    _rt_expect custom missing-live-file
    _rt_expect custom stock missing-shipped-file
); then
    log_ok "iterm2 stock-settings contract holds"
else
    log_err "iterm2 stock-settings contract broken"
    _fail=1
fi

# ---------------------------------------------------------------------------
# 11. Paseo seed gating contract (run_after_87-paseo-config)
# ---------------------------------------------------------------------------
if command -v chezmoi >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1 \
    && [ "$(uname)" = "Darwin" ]; then
    log_info "checking paseo seed gating contract..."
    _paseo_rt="$(mktemp -d "${TMPDIR:-/tmp}/paseo-contract.XXXXXX")"
    _paseo_fail=0

    # Fixture manifest: claude-personal in the Nightly instanceSettings form.
    cat > "$_paseo_rt/manifest.json" <<'FIXTURE'
{
  "version": 1,
  "agents": {
    "providers": {
      "claude": { "shownModels": ["claude-opus-5-5"] },
      "codex": { "enabled": false },
      "claude-personal": {
        "extends": "claude",
        "label": "Claude (personal)",
        "instanceSettings": {
          "configDir": { "mode": "custom", "path": "/Users/fixture/.claude-personal" }
        }
      }
    }
  }
}
FIXTURE

    # Fixture Info.plists for the channel gate.
    _paseo_plist() {
        cat > "$2" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>$1</string></dict></plist>
PLIST
    }
    _paseo_plist "0.22.4" "$_paseo_rt/stable.plist"
    _paseo_plist "0.22.5-nightly.20261223.4" "$_paseo_rt/nightly.plist"

    # Render the seed script per identity case. sourceDir points at the
    # chezmoi dir so the rendered script can source shared/log.sh.
    printf 'sourceDir = "%s/chezmoi"\n[data]\nidentity = "work"\n' "$REPO_ROOT" > "$_paseo_rt/cfg-work.toml"
    printf 'sourceDir = "%s/chezmoi"\n[data]\nidentity = "work"\nidentity_set = ["work", "personal"]\n' "$REPO_ROOT" > "$_paseo_rt/cfg-dual.toml"
    chezmoi execute-template --config "$_paseo_rt/cfg-work.toml" --config-format toml \
        < chezmoi/run_after_87-paseo-config.sh.tmpl > "$_paseo_rt/seed-work.sh"
    chezmoi execute-template --config "$_paseo_rt/cfg-dual.toml" --config-format toml \
        < chezmoi/run_after_87-paseo-config.sh.tmpl > "$_paseo_rt/seed-dual.sh"

    # Run one seed case. $1: rendered script, $2: Info.plist, $3: live path.
    _paseo_run() {
        PASEO_MANIFEST="$_paseo_rt/manifest.json" \
        PASEO_LIVE_CONFIG="$3" \
        PASEO_INFO_PLIST="$2" \
        bash "$1"
    }

    # $1: live path; $2: want (present|absent); codex must survive either way.
    _paseo_check() {
        local got
        got="$(python3 -c '
import json, sys
cfg = json.load(open(sys.argv[1]))
providers = cfg.get("agents", {}).get("providers", {})
print("present" if "claude-personal" in providers else "absent")
print("codex" if "codex" in providers else "codex-gone")
' "$1")"
        [ "$(printf '%s' "$got" | sed -n '1p')" = "$2" ] && grep -q '^codex$' <<<"$got"
    }

    _paseo_case() { # $1: label, $2: script, $3: plist, $4: live, $5: want
        if _paseo_run "$2" "$3" "$4" && _paseo_check "$4" "$5"; then
            log_ok "paseo seed ($1): claude-personal $5"
        else
            log_err "paseo seed ($1): expected claude-personal $5"
            _paseo_fail=1
        fi
    }

    _paseo_case "dual, nightly"  "$_paseo_rt/seed-dual.sh" "$_paseo_rt/nightly.plist" "$_paseo_rt/live-dual-nightly.json"  present
    _paseo_case "dual, stable"   "$_paseo_rt/seed-dual.sh" "$_paseo_rt/stable.plist"  "$_paseo_rt/live-dual-stable.json"   absent
    _paseo_case "work, nightly"  "$_paseo_rt/seed-work.sh" "$_paseo_rt/nightly.plist" "$_paseo_rt/live-work-nightly.json"  absent
    _paseo_case "dual, no app"   "$_paseo_rt/seed-dual.sh" "$_paseo_rt/absent.plist"  "$_paseo_rt/live-dual-noapp.json"    absent

    # Existing live config is never overwritten.
    printf '{"version":1,"sentinel":"keep"}\n' > "$_paseo_rt/live-existing.json"
    if _paseo_run "$_paseo_rt/seed-dual.sh" "$_paseo_rt/nightly.plist" "$_paseo_rt/live-existing.json" \
        && grep -q '"sentinel":"keep"' "$_paseo_rt/live-existing.json"; then
        log_ok "paseo seed (existing config): skipped, live state wins"
    else
        log_err "paseo seed (existing config): live state was overwritten"
        _paseo_fail=1
    fi

    # Missing manifest seeds nothing.
    if PASEO_MANIFEST="$_paseo_rt/absent-manifest.json" \
       PASEO_LIVE_CONFIG="$_paseo_rt/live-nomanifest.json" \
       PASEO_INFO_PLIST="$_paseo_rt/nightly.plist" \
       bash "$_paseo_rt/seed-dual.sh" \
       && [ ! -e "$_paseo_rt/live-nomanifest.json" ]; then
        log_ok "paseo seed (no manifest): nothing written"
    else
        log_err "paseo seed (no manifest): wrote without a manifest"
        _paseo_fail=1
    fi

    if [[ $_paseo_fail -eq 0 ]]; then
        log_ok "paseo seed gating contract holds"
    else
        log_err "paseo seed gating contract broken"
        _fail=1
    fi
    rm -rf "$_paseo_rt"
    unset _paseo_rt _paseo_fail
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
