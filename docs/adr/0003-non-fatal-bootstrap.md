# Non-fatal bootstrap

One failed layer never halts the apply. Each layer is non-fatal: its warn, error, and defer lines replay from the session log in the end-of-run report. Fail-fast was rejected because a bootstrap must converge a machine — stopping at the first broken layer leaves the rest unconfigured, with no summary of what was skipped.

## Consequences

- The session log is the single record of a run. `run_before_00` rotates it at apply start, so every line belongs to the current apply; log writes are fail-safe — an unusable state dir degrades to terminal-only.
- `run_after_98` is the probe registry; `run_after_99` is pure presentation that replays warn/error/defer lines via raw printf, so it cannot aggregate itself.
- The defer list is always fresh — no state is kept. A cleared precondition drops out on the next apply.
- A `run_onchange` layer that fails without changing its inputs is not retried by re-applying, because its content hash did not flip. Failures print a manual retry command. `run_after` layers, such as brew bundle, retry on every apply.
- `scripts/check-bootstrap.sh` exists because an interrupted apply silently skips staged `run_*` scripts on later renders; it detects this from the state DB.
