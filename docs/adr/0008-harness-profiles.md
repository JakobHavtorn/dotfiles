# Harness profiles follow the identity set

Claude Code and Codex tie one login to one config dir (`CLAUDE_CONFIG_DIR`, `CODEX_HOME`). A dual-identity machine needs a second login per harness. Decision: a harness profile is a second config dir that serves exactly one identity. A profile is active only when its identity is in the identity set and is not the primary identity. The default config dir is the default profile: it serves the primary identity and every active identity that no active profile of that harness covers. `.chezmoitemplates/harness-profiles` is the one place that resolves this; the fish launcher, run_after_32, both MCP registrars, the layer-defers probes, and ci-local all read it.

## Considered Options

- Profiles independent of identity — any machine gets every listed profile. Rejected: a work-only machine would get a personal login slot and personal MCP servers, which breaks the identity split ADR 0004 sets up.
- Set the config-dir variable for the default profile too (`CLAUDE_CONFIG_DIR=~/.claude`). Rejected: Claude Code then reads its global config from `~/.claude/.claude.json` and a differently keyed Keychain entry, so the existing login and MCP registrations would vanish. The default profile runs with the variable unset.
- chezmoi `symlink_` source files for the shared items. Rejected: they hardcode each profile dir name in the source tree. A run script keeps the profile list in `.chezmoidata.yaml` as the only input.
- Adapters for opencode, Pi, and OMP. Rejected for now: they reach models through API keys and providers that coexist in one config, so they have no per-dir login to split.

## Consequences

- On a dual machine, identity-scoped MCP servers move to the profile of their identity: `handle` leaves `~/.claude` and lands in `~/.claude-personal`. Each identity's servers land in exactly one profile per harness; ci-local checks it per profile.
- Shared items (skills, agents, AGENTS.md, settings, hooks) are symlinks to the default dir, so skillctl and herdr keep one target. A harness that replaces a link with a real file is never overwritten; run_after_98 reports it.
- Removing a profile leaves its dir and login in place. Cleanup is manual.
- The Claude desktop app is out of scope: GUI apps do not inherit the shell environment, and the desktop app's config-dir and multi-account behavior is undocumented.
