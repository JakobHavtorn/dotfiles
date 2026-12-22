# Dotfiles

Chezmoi applies authored configs to `$HOME`; `dump.sh` captures observed state into manifests. This glossary fixes the meaning of the terms AGENTS.md and the scripts use — one word, one meaning.

## Language

### Config model

**authored config**:
A config this repo hand-writes as a chezmoi source file — you write it, chezmoi applies it.
_Avoid_: hand-written config, source file

**observed config**:
Machine state an external tool owns and this repo captures instead of authors.
_Avoid_: generated config, dump output

**manifest**:
A readable-in-git file under `chezmoi/manifests/` that records observed state. Installation is one way, manifest → machine; manifests are never written back to `$HOME`.
_Avoid_: declaration, lockfile

**dump**:
The daily capture of machine state into manifests, run by launchd (`scripts/dump.sh`).
_Avoid_: backup, export

**dump branch**:
The dated `chore/dump-YYYY-MM-DD` branch dump.sh commits the daily capture to; main of the chezmoi source clone never carries dump state, so `chezmoi update`'s pull can never collide with a capture.
_Avoid_: dump PR branch, capture branch

**curation gate**:
PR review — the only place a manifest change is accepted. `dump.sh` regenerates; review decides.
_Avoid_: review gate, approval step

**additive-only**:
The dump pipeline property: deleting a manifest line never uninstalls the thing it names. Uninstalls stay manual.
_Avoid_: non-destructive

### Run model

**bootstrap**:
One full run that converges a machine: one or more applies, the run scripts, and the end-of-run report.
_Avoid_: install, setup

**apply**:
The chezmoi operation that writes managed files and runs the scripts — no rollback, no transaction; a failure mid-apply leaves earlier files written.
_Avoid_: sync, push

**update**:
The chezmoi operation that pulls the source repo and then applies — `git pull` plus one apply.
_Avoid_: upgrade

**layer**:
One bootstrap concern that owns machine state — brew, OMF, pipx, Obsidian config, macOS defaults. Realized as one or more run scripts, probed by `run_after_98`; a single script is not a layer.
_Avoid_: script, step, component

**guard**:
A cheap precondition test at the top of a script, run against the machine at execution time. The repair for a broken install is always the same: delete it, re-apply — the guard sees the deletion and the layer reinstalls.
_Avoid_: skip condition, precheck

**non-fatal**:
Describes a layer or command whose failure is logged but never aborts the apply.
_Avoid_: optional, best-effort

**opt-out**:
An environment variable that deliberately skips one interactive layer (`SKIP_HOMEBREW_INSTALL`, `SKIP_GITHUB_SSH_SEED`). An opt-out is a choice, not failure handling.
_Avoid_: kill switch, feature flag

**run_once**:
Runs exactly once per machine; chezmoi records it in its state DB. The prefix is a guard, not idempotency — the body stays safe to re-run. Escape hatch: `chezmoi state delete-bucket --bucket=scriptState`.

**run_onchange**:
Re-runs only when the script's own rendered content changes; embedded facts flip that hash when the world outside the script changes.

**run_after**:
Runs on every apply, after file application; guard-first and idempotent, so a settled machine pays only a guard test.

**run_before**:
Runs on every apply, before file application; same guard rule, and the number orders scripts within a phase.

**sourcing contract**:
The rule that a run script sources the defining file of every shared/ function its call graph reaches — a called function's own calls count (mcp_bearer_resolve calls log_skip, so its callers need log.sh); sourcing a file alone requires nothing. ci-local renders every run script, recomputes the graph, and fails the build on a call without its source.
_Avoid_: import check, source check

**defer list**:
The defers `run_after_98` records at the end of an apply. Nothing is stored, so a cleared precondition drops out on the next apply.
_Avoid_: defer window, defer queue, failure list

**probe registry**:
`run_after_98` — the single place a new layer registers its precondition probes, so the report never changes when layers are added.
_Avoid_: probe home, probe host

**self-heal**:
A deferred layer's ability to clear on a later apply once its precondition exists. No manual repair needed.
_Avoid_: retry, back-fill

**seed**:
To place one prerequisite before the repo exists on a machine. The SSH seeder runs pre-clone via curl and byte-matches what chezmoi manages, so the first apply converges with no diff.
_Avoid_: preinstall, bootstrap

**stock settings**:
The settings an app writes by itself at first launch, before the user customizes anything. An installer may replace them; it never replaces customized settings.
_Avoid_: default settings, factory settings

### Facts

**fact**:
A comment inside a `run_onchange` script whose rendered value participates in the script's content hash. When the world the fact describes changes, the hash flips and the script re-runs.
_Avoid_: marker, cache key

**manifest hash**:
A fact that embeds a manifest file's checksum, so a manifest edit re-triggers the layer that installs it.

**presence fact**:
A fact that embeds a probe for an installable precondition (a tool's path or version). The probe finds the tool without the shell's PATH, because chezmoi renders facts in its own environment.

**identity fact**:
A fact that embeds the rendered identity set, so an identity change re-runs the layers scoped to identities.

**bearer fact**:
A fact that embeds whether an auth secret exists in the environment, so the layer retries once the secret lands.

**dependency hash**:
A fact that embeds another script's rendered hashes, so a re-render that clobbers this layer's output re-triggers the repair.

### Log levels

**skip**:
A routine outcome — the layer had nothing to do. Needs no follow-up.

**defer**:
An unfinished outcome — the layer could not run, because a precondition is missing. Defers replay in the report with a fix hint and clear on a later apply. A skip is routine; a defer is unfinished work.
_Avoid_: postpone, warning

**warn**:
A recoverable problem — the layer ran, but something needs attention. Replays in the report.

**error**:
A failure that stopped a layer. The apply still completes, and the report replays the error with the log path.

**session log**:
The plain-text log at `~/.local/state/dotfiles/last-apply.log`. Every `log_*` call tees a line to it; `run_before_00` rotates it, so every line belongs to the current apply.
_Avoid_: apply log, run log

### Machine scope

**identity**:
The primary machine identity, one of `work` or `personal`. The first-listed entry in `.identity`; it sets the git author and names the session log.
_Avoid_: profile, mode

**identity set**:
Every active identity on the machine, in `.identity_set`. Layers scope with `has` membership; `dig "identity_set" (list .identity) .` falls back to the primary for configs written before the set existed.
_Avoid_: roles

**rootless**:
Installed without root, into user-writable paths (`~/.local/bin`). The Linux strategy: no sudo, no system packages.
_Avoid_: user-level, sudoless

**harness**:
A coding-agent tool this repo wires models, plugins, and MCP servers into: opencode, OMP, Claude Code, Codex, Pi, Hermes.
_Avoid_: client, IDE

**harness profile**:
A second config dir for a harness whose login is tied to its config dir (Claude Code, Codex), named `~/.<harness>-<profile>` and launched as `<harness>-<profile>`. It serves one identity, and is active only when that identity is in the identity set and is not the primary identity. The harness's own config dir is the default profile. Resolution lives in `.chezmoitemplates/harness-profiles`.
_Avoid_: account, identity

**skills store**:
`~/.agents/skills` — the skills directory every harness reads, so one install serves them all.
_Avoid_: universal store, shared skills dir, agent-skills clone

**agent-skills clone**:
The git clone of the agent-skills repo at `~/.agent-skills` — `run_after_30` syncs it to `origin/main` on every apply, and `skillctl link` links its skills into each harness.
_Avoid_: skills store

**home repo clone**:
The git clone of the private Home Repo (JakobHavtorn/home) at `~/Documents/repos/home-personal` — a working repo, so `run_after_31` only fast-forwards a clean `main` and never resets it; its `skills/` install into the skills store via `npx skills add`, and skills it no longer ships are removed via the global lock (`~/.agents/.skill-lock.json`). Personal identity only.
_Avoid_: agent-skills clone

**env file**:
The user-level secrets store at `~/.env` — one `NAME=value` per line, loaded by fish at shell start, read by bearer probes, written by `envfile_ensure` call sites.
_Avoid_: .env file, secrets file

**secret store**:
A file whose config fields are live credentials — the Local REST API plugin's `data.json`, the `OBSIDIAN_LOCAL_REST_MCP_TOKEN` source. dump.sh never captures one; check-secrets.sh blocks committing their shapes.
_Avoid_: secrets file
