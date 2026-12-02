# Identity model

A machine has one primary identity and a set of active identities. `.identity` holds the primary — the first listed; it sets the git author and names the session log. `.identity_set` holds every active identity; layers scope with `has` membership, and `dig "identity_set" (list .identity) .` falls back to the primary for configs written before the set existed. `IDENTITY="work,personal"` activates several identities; re-run `chezmoi init` to change them.
