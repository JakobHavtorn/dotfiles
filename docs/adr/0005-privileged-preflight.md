# Privileged preflight

Root-requiring one-time setup is collected and batched, not sprinkled: `run_before_09` gathers pure directory-test guards unprivileged, then runs one batched root command per fix — a settled machine never elevates. Elevation is mode-matched: sudo in the terminal for admin accounts, the native administrator dialog for regular ones. Recurring privilege is designed away instead of automated — the cask `appdir` pattern installs to `~/Applications` so `brew bundle` never needs `/Applications` write.

## Consequences

- Karabiner-Elements installs via its pkg in the preflight, not as a cask: a brew cask cannot elevate on a regular account.
- The fish login-shell change is deferred until fish exists; it lands on the apply after brew bundle installs fish.
- Guards are pure file/dir tests, so they run unprivileged and without side effects.
