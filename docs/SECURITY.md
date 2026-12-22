# Splashdown security model

## The service socket

`daemon.sock` (mode 0600, created owner-only) is how the app and `splashdownctl` reach the background
service. Owner-only keeps other users out, but every program running as you could connect. So the
service decides **when a client connects** what it may do, from the process the kernel reports on the
other end (`LOCAL_PEERPID`, `LOCAL_PEERTOKEN`). See `Sources/SplashdownDaemonKit/Access.swift`.

| Role | Who | May |
|---|---|---|
| owner | The `Splashdown` program in the same folder as the service's own program, with a valid signature (from the same Developer ID team once releases are signed), outside every session. Also this process itself, and the service's parent when the Splashdown folder is not the user's own (tests). | everything |
| session(id) | Any descendant of the program a session started, or a process in its terminal session. Neither can be claimed: a process cannot choose its parent or join another session. | hooks, status line, notifications and secrets **for that session only**; hello, ping |
| tool | A live program outside every session (`splashdownctl` in another terminal, a script) | list, create **new** sessions (which run **without the context's secrets**), notify, stop, reload to itself |
| restricted | A process that ended before it could be looked at, or that says it came from a session (`SPLASHDOWN_SESSION_ID` in its environment) but is no longer under it | hello, ping, notifications without a session |

Only the owner may type into sessions, read their output, read or change secrets, change aliases,
variables or settings, or replace the service with another program. A refused request gets
`Not permitted: …` and is noted in `daemon.log`. Short-lived CLI commands wait for the service's
answer before they exit, so the service can still see who they are.

## The automation socket

`SPLASHDOWN_AUTOMATION` (tests, demos) gives full remote control of the app. It opens only with a
Splashdown folder of its own (`SPLASHDOWN_HOME`, resolved through links), never with the user's own,
because any program can start the app with any variables (`open --env`).
`SPLASHDOWN_UPDATE_FEED` and `SPLASHDOWN_SECRETS_FILE` follow the same rule.

## Signing

The app and `splashdownctl` are signed with the hardened runtime (`packaging/Splashdown.entitlements`).
Another program therefore cannot load code into them with `DYLD_INSERT_LIBRARIES` and borrow their
privacy permissions or Keychain access. Releases are signed with a Developer ID and notarised;
local builds are ad-hoc signed unless `CODESIGN_IDENTITY` is set.

## Known limits (not fixed)

- **Same-user code is not contained.** A program running as you can edit `~/.zshrc`, read
  `~/Library/Application Support/Splashdown/logs` (all scrollback) and `workspace.json`, or modify
  `/Applications/Splashdown.app` and re-sign it. The roles stop the socket from making that easier, and
  from making an agent in one session into a remote control for all of them. They do not replace
  macOS's own boundaries.
- **A program that deliberately leaves its session** (double fork, `env -i`, `launchctl`, `open`)
  becomes a *tool*. It can then create sessions and run commands with Splashdown's privacy permissions
  (Full Disk Access, if granted). Those sessions get no secrets.
- **An update must be signed by the same Developer ID team as the installed copy**, on top of matching
  the checksum published in its GitHub release. An ad-hoc signed copy (a local build, or 0.1.0) has no
  team, so for it only the checksum applies: that catches a damaged download, not a compromised account.
- **Every program in a session sees its context's secrets** in its environment, agents included. A
  per-secret "not for agents" switch is a possible next step.
- **What "Improve my workflow" counts** (`workflow/`) is sealed with a public key; the private key is
  in the Keychain. That protects the counts in backups, on a copied or synced disk and from other
  users. It does not protect them from a program running as you, which can ask the Keychain as
  Splashdown does, and can read Claude Code's own transcripts in `~/.claude/projects`, which hold far
  more. A program running as you can also replace `workflow/public.key` and so read what is counted
  from then on. The counts hold no prompt text, but they do hold folder paths, context names and
  fingerprints of short prompts (a typed "yes" can be recognised by its fingerprint).
- **Suggestions.** `improve.json` (what was suggested, applied and turned down, with what is needed
  to take a change back: old session names, lines added to a CLAUDE.md) and `prompts.jsonl` (every
  prompt typed to an agent) are plain files readable by the user only. "Ask Claude for more" sends
  numbers and prompts to the user's Claude account through Claude Code, after showing the exact
  text; known secret values and key-shaped strings are taken out first, which catches the usual
  shapes and not everything a person can type. Apply writes only where its preview says: a
  CLAUDE.md, a skill's folder, `permissions.allow` (from a fixed list of commands that only read,
  build or test) or `disabledMcpjsonServers` in a Claude Code settings file, and Splashdown's own
  settings. Reading the counts (`workflowDays`) is for the app alone; a session or another program
  is refused.
- Scrollback logs are kept unencrypted with no expiry. The transcript path in a hook is followed as
  given, but only for the sender's own session.
