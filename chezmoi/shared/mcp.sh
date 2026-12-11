# shellcheck shell=bash
# mcp.sh — shared helpers for the MCP registrar scripts
# (run_onchange_after_86-*-mcp.sh.tmpl). Source from other scripts:
#   source "{{ .chezmoi.sourceDir }}/shared/mcp.sh"
# Requires the caller to source shared/log.sh first — dependencies follow
# the call graph (ci-local's sourcing contract): mcp_bearer_resolve and
# the codex upsert log through log_*; mcp_env_ensure additionally calls
# envfile_ensure in shared/envfile.sh. Source what you call.
#
# The server list in .chezmoidata.yaml is the one origin; these helpers
# hold the format knowledge that is not per-harness: bearer-token and
# OAuth client resolution, the ~/.env store, and the Codex config.toml
# table surgery.

# mcp_bearer_token <env_var> [token_file] [json_field]
#   Print a bearer token, or return 1 (token file absent) / 2 (file
#   present, field empty or unreadable). Resolution order: the env var
#   (set by a shell that loaded ~/.env), then a JSON file with ~ meaning
#   $HOME. Never logs — callers pick skip or defer from the return code.
mcp_bearer_token() {
    local _env="$1" _file="${2:-}" _field="${3:-}" _value
    _value="${!_env:-}"
    if [[ -n "$_value" ]]; then
        printf '%s\n' "$_value"
        return 0
    fi
    [[ -n "$_file" ]] || return 1
    _file="${_file/#\~/$HOME}"
    [[ -f "$_file" ]] || return 1
    _value="$(python3 -c '
import json, sys
try:
    print(json.load(open(sys.argv[1])).get(sys.argv[2], ""))
except Exception:
    sys.exit(1)
' "$_file" "$_field" 2>/dev/null)" || _value=""
    if [[ -z "$_value" ]]; then
        return 2
    fi
    printf '%s\n' "$_value"
    return 0
}

# mcp_bearer_resolve <server> <env_var> <token_file> <json_field>
#   Resolve a bearer token and log the outcome: token on stdout; skip
#   when the token file is absent (source not installed); defer when the
#   file exists but the field is empty. Return code matches
#   mcp_bearer_token.
mcp_bearer_resolve() {
    local _server="$1" _token _rc
    _token="$(mcp_bearer_token "$2" "$3" "$4")" && _rc=0 || _rc=$?
    case "$_rc" in
        0) printf '%s\n' "$_token" ;;
        1) log_skip "$_server mcp (token file not installed)" ;;
        2) log_defer "$_server mcp (token file present, field $4 empty — re-run the token source, then re-apply)" ;;
    esac
    return "$_rc"
}

# mcp_env_ensure <env_file> <name> <value>
#   Thin adapter: the ensure-var operation lives in envfile.sh — one
#   operation, one source priority, one contract test (ci-local
#   section 7). The value arrives resolved by mcp_bearer_resolve, so
#   it is the authoritative call-site value; a present line always
#   wins (a hand-rotated value stays).
mcp_env_ensure() {
    envfile_ensure --in "$1" "$2" "token value missing" "$3"
}

# mcp_oauth_value <server> <literal> <env_var>
#   Print an OAuth client field: the literal when set, else the env var
#   (set by a shell that loaded ~/.env), else nothing. Returns 1 and logs
#   a defer when an env var is named but empty, so the caller skips the
#   registration instead of writing a half-configured client.
mcp_oauth_value() {
    local _server="$1" _literal="$2" _env="$3"
    if [[ -n "$_literal" ]]; then
        printf '%s\n' "$_literal"
        return 0
    fi
    [[ -n "$_env" ]] || return 0
    if [[ -z "${!_env:-}" ]]; then
        log_defer "$_server mcp ($_env not set — load ~/.env, then re-apply)"
        return 1
    fi
    printf '%s\n' "${!_env}"
}

# mcp_codex_remove <config> <server>
#   Delete the [mcp_servers.<server>] table and its subtables
#   ([mcp_servers.<server>.oauth], which Codex itself writes on login) —
#   each header line to the next table header or EOF. Removes every copy
#   (a config can carry duplicates from earlier unguarded appends). No-op
#   when absent.
mcp_codex_remove() {
    local _config="$1" _server="$2" _tmp
    [[ -f "$_config" ]] || return 0
    grep -qE "^\[mcp_servers\.$_server(\.[A-Za-z0-9_]+)*\]$" "$_config" || return 0
    _tmp="$(mktemp)"
    awk -v hdr="[mcp_servers.$_server]" -v subhdr="[mcp_servers.$_server." '
        $0 == hdr || index($0, subhdr) == 1 { inblock = 1; next }
        /^\[/ { inblock = 0 }
        !inblock { print }
    ' "$_config" > "$_tmp"
    mv "$_tmp" "$_config"
}

# mcp_codex_set_top <config> <key> <toml_value>
#   Set a top-level key (one that belongs before the first table) to a
#   TOML value: drops every existing top-level copy, then writes the key
#   as the first line. Keys inside tables are never touched.
mcp_codex_set_top() {
    local _config="$1" _key="$2" _value="$3" _tmp
    _tmp="$(mktemp)"
    {
        printf '%s = %s\n' "$_key" "$_value"
        [[ -f "$_config" ]] && awk -v key="$_key" '
            /^\[/ { intable = 1 }
            !intable && $0 ~ "^" key "[ \t]*=" { next }
            { print }
        ' "$_config"
    } > "$_tmp"
    mv "$_tmp" "$_config"
}

# mcp_codex_upsert <config> <server>   (table body on stdin)
#   Remove-then-append: after the call the config carries exactly one
#   [mcp_servers.<server>] table, no matter how many it carried before.
#   TOML forbids duplicate tables, so an unguarded append would break
#   Codex config parsing — this is the structural fix for that bug.
mcp_codex_upsert() {
    local _config="$1" _server="$2"
    mcp_codex_remove "$_config" "$_server"
    {
        printf '\n[mcp_servers.%s]\n' "$_server"
        cat
    } >> "$_config"
    log_ok "codex: $_server mcp upserted"
}
