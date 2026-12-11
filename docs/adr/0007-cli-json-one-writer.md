# cli.json has one writer

Two scripts wrote `~/.config/opencode/cli.json`: run_onchange_after_20 rendered the base, and run_onchange_after_85 re-added the herdr plugin entry that each re-render clobbered. 85's dependency hashes covered only two of 20's four triggers, so a chezmoidata edit or an identity change erased the entry until an unrelated fact flipped. Decision: cli.json.tmpl renders the herdr entry (`./herdr-opencode`) itself — one mechanism per file, as `.chezmoiignore.tmpl` documents — and 85's cross-script dependency hashes are deleted; the bookkeeping that went stale disappears with the clobber it tracked.

## Considered Options

- Merge-preserving render in script 20 — the render preserves keys the template does not own, the shape the repo documents for tui-preferences.jsonc. Rejected: the entry is a stable pointer, not observed state. Both shipped herdr versions (0.9.3 pinned on linux, 0.9.5 via brew) write the identical entry, so hardcoding it cannot drift across what this repo ships; a JSON merge step in bash 3.2 would add a moving part to every apply.
- Extending 85's fact set — add the chezmoidata hash and identity fact that 20 has. Rejected: it deepens the hand-restated trigger mirroring that already went stale; every future trigger added to 20 would need a matching manual copy on 85.

## Consequences

- `herdr integration install opencode` stays in 85 — it is the sole installer of the files the entry points at (`herdr-opencode/tui.js`, `herdr-tui-session.js`, `plugins/herdr-agent-state.js`, `tui.jsonc`). Finding the entry present, it leaves cli.json byte-identical (verified against herdr 0.9.3 and 0.9.5), so script 20's render is the only writer.
- ADR 0002's fact rule covers a layer's own installable preconditions; 85 keeps exactly one fact — herdr presence. Facts mirroring another layer's triggers are gone, and with them the trigger gap.
- cli.json.tmpl must stay parseable JSON (ci-local validates it with `json.load`), so the entry renders unconditionally. Herdr is a bootstrap precondition on every machine; a deferred herdr install leaves a short window where the entry points at not-yet-installed files, which run_after_98 surfaces as a defer.
