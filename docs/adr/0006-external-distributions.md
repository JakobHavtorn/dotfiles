# External distributions

The repo holds references, not packages. Configs with a native distribution mechanism live in their own repos and install by their own tooling — the Hermes profile installs via `hermes profile install` from its repo, invoked by a `run_onchange` script instead of vendored as chezmoi source. This mirrors the Brewfile and pipx.txt, which reference packages by name or URL: the repo records what to install and from where, never the content.

## Consequences

- It replaced v1 sed-patching of the live profile: a native install is versioned and survives `hermes update` without pattern-matching fragility.
- The boundary generalizes: anything with a native distribution mechanism ships from its own repo; anything without one (Obsidian config) lives here as a manifest.
