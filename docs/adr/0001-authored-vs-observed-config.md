# Authored configs vs. observed manifests

This repo manages two kinds of config that flow in opposite directions. Authored configs (fish, git, SSH, omp, herdr, k9s, LaunchAgents) are hand-written chezmoi source files: we write them, chezmoi applies them. Observed state (Brewfile, pipx.txt, omf.txt, macOS defaults, Obsidian and iTerm2 config) is owned by external tools: `dump.sh` captures it daily into `chezmoi/manifests/`, and PR review is the curation gate that accepts changes. The rule: if you hand-write it, it is a source file; if a tool generates it, it is a manifest.

## Consequences

- The dump pipeline is additive-only: deleting a manifest line never uninstalls anything. `brew bundle cleanup` runs as a dry-run report only, never automated.
- A manifest is the allowlist: gone keys keep their last recorded value, so one machine's dump can never silently drop a setting another machine still has. New keys surface for deliberate addition.
- Installers for observed state never overwrite what exists — iTerm2 and Karabiner install only where nothing is present. iTerm2 writes a settings file at first launch, so its stock settings count as nothing present; one customized setting makes the live state win. The live state is the source of truth; `dump.sh` observes it.
- Manifests are readable in git and never written to `$HOME`. Installation is one way: manifest → machine.
