# shellcheck shell=bash
# envfile.sh — env-file ensure-var helper for chezmoi scripts
# Source from other scripts: source "{{ .chezmoi.sourceDir }}/shared/envfile.sh"
#
# Needs log.sh's log_skip / log_ok / log_warn — source both.
#
# The env file (GLOSSARY.md) is the user-level secrets store at ~/.env.
# Its path is derived from $HOME at source time — the session-log
# pattern (log.sh) — so a sandboxed HOME redirects every read and
# write; the real ~/.env is never touched by tests.
_ENVFILE="$HOME/.env"

# Ensure a variable exists in an env file — one operation, one source
# priority. The value resolves by first match:
#   1. <value> — a call-site value, authoritative when given. The call
#      site owns a source no helper could know (e.g. the Obsidian API
#      key read from the plugin's data.json); the value replaces the
#      chain, it is not a link in it.
#   2. the shell environment — an explicit override set by the
#      operator (config.fish loads the env file into new shells, so a
#      terminal apply sees the store through it).
#   3. the env file — where the variable persistently lives; the path
#      for applies that run before fish loads it (launchd, raw sh).
#   4. nothing anywhere — log_warn "<message>".
#
# Usage: envfile_ensure <var> <message> [<value>]
#        envfile_ensure --in <target> <var> <message> [<value>]
#
#   <var>     variable name, e.g. CORTI_BEARER
#   <message> the absent-case warn: what breaks and how to fix it,
#             written by the call site
#   <value>   optional call-site value; empty or absent falls through
#             to the chain
#   --in <target>
#             ensure into <target> instead of the env file — for tools
#             that read their own env file (the Hermes profile .env)
#
# Outcomes — idempotent and never fatal (a warn or a failed append must
# not kill the caller under its own set -e):
#   present  log_skip "<var> already in <target>"
#   written  log_ok "added <var> to <target>"
#   absent   log_warn "<message>"
envfile_ensure() {
    local _target="$_ENVFILE"
    if [[ "${1:-}" == "--in" ]]; then
        _target="$2"
        shift 2
    fi
    local _var="$1"
    local _message="$2"
    local _value="${3:-}"

    # Present already: nothing to do, whatever a source could say —
    # the target wins over every value source. A missing target file
    # reads as absent; the grep cannot fail this function.
    if grep -q "^${_var}=" "$_target" 2>/dev/null; then
        log_skip "${_var} already in ${_target}"
        return 0
    fi

    if [[ -z "$_value" ]]; then
        _value="${!_var:-}"
    fi
    # The pipeline exits 1 when the env file lacks the variable; the
    # || true keeps that from killing this function under the caller's
    # set -euo pipefail (88's inline copy died on exactly this before
    # the helper existed).
    if [[ -z "$_value" ]]; then
        _value="$(grep "^${_var}=" "$_ENVFILE" 2>/dev/null | head -1 | cut -d= -f2- || true)"
    fi

    if [[ -n "$_value" ]]; then
        # Unquoted: fish's env-file loader does not strip quotes, so a
        # quoted value in ~/.env would export with the quotes on.
        if printf '%s=%s\n' "$_var" "$_value" >> "$_target" 2>/dev/null; then
            log_ok "added ${_var} to ${_target}"
        else
            log_warn "${_var}: cannot write ${_target} — check its directory"
        fi
    else
        log_warn "$_message"
    fi
    return 0
}
