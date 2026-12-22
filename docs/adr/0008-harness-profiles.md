# Harness profiles follow the identity set

Claude Code and Codex tie one login to one config dir. Decision: a harness profile is a second config dir for one identity. It is active only when its identity is active and not primary. The default config dir serves every other active identity.

## Considered Options

- Profiles independent of identity. Rejected: a work-only machine would get a personal login and personal MCP servers.
- Set `CLAUDE_CONFIG_DIR=~/.claude` for the default profile. Rejected: it moves Claude Code's global config and Keychain entry, so the existing login disappears.
- Adapters for opencode, Pi, and OMP. Rejected: their providers coexist in one config, so there is no login to split.

## Consequences

- On dual machines, identity-scoped MCP servers move to their identity's profile.
- Removing a profile leaves its dir and login. Cleanup is manual.
