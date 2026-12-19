# Run-script trigger policy

The trigger type of a run script follows where the decision's state lives. When the repo input is authoritative and the layer is expensive to re-run, use `run_onchange` with embedded facts, so a guard-skip can never permanently silence the layer. When machine state decides, use `run_after` with a guard, so recovery flows ("delete the file and re-apply") always work. A cheap guard also moves an expensive install to `run_after`: `run_after_20` runs `brew bundle check` every apply, because a content hash records that the install ran, not that it succeeded. Use `run_once` only when nothing can defer.

## Consequences

- Every installable precondition of a `run_onchange` layer gets a fact, and facts render without the shell's PATH, because chezmoi renders in its own environment.
- Homebrew resolves by direct path in `run_after_20`, because a `run_before` script cannot export PATH back into chezmoi's process — a brew installed earlier in the same apply works.
- The `run_once` prefix is a guard, not idempotency. The body stays safe to re-run; the state DB records the run.
