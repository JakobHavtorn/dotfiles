# Paseo daemon config is observed state with gated seeding

`~/.paseo/config.json` is observed state (ADR 0001): Paseo's Settings UI and CLI are its writers, `dump.sh` captures it into `manifests/paseo/config.json`, and the installer seeds only machines with no config yet. One entry, `agents.providers.claude-personal`, is additionally held back from the seed unless two gates pass: the personal identity is in the identity set (ADR 0008), and the installed Paseo is a Nightly build.

## Considered Options

- Path ownership via `paseo daemon config set`, re-asserting owned keys on every apply. Rejected: a third writer pattern the repo does not have. A UI edit forgotten in the data file is silently reverted by the next apply — for the personal provider that is the identity-confusion failure (a "Claude (personal)" that runs on the work login). No enforcement benefit for a per-machine, rarely edited config.
- Whole-file chezmoi template (single-writer render, like `opencode.jsonc`). Rejected: the Settings UI legitimately rewrites the file — the Duplicate-a-provider flow wrote the `instanceSettings` form — and apply would clobber it.
- Seed the manifest unconditionally. Rejected: the `instanceSettings` form is Nightly-only, and Paseo rejects the entire config on an unknown key (verified 2026-12-24 on 0.22.5-nightly: `Unrecognized key`). A stable install would fail to load the seeded file. The identity gate follows ADR 0008.

## Consequences

- The repo lags live machines until `dump.sh` runs. The reset path is delete-the-live-file-and-re-apply.
- `shownModels` lists are a snapshot, not derived from `coding_agents.corti.models`.
- Fresh machines seed every key except `claude-personal`. The personal provider is created per machine in the UI after Nightly opt-in and `claude-personal` login; the seed cannot deliver it because both gates fail on a fresh machine (stable app, no login yet).
- `provider-secrets.json`, `paseo.db`, `worktrees/`, `server-id`, and `daemon-keypair.json` are never captured. The dump secret guard additionally refuses a `daemon.auth.password` hash in the manifest.
- The app installs via `manifests/macos-apps.txt` (self-updating bundle, updater-owned — no Brewfile cask), which also links the bundled `paseo` CLI into `~/.local/bin`, replacing a stale hand-copied wrapper.
