# Splashdown security model

## The service socket

`daemon.sock` (mode 0600, created owner-only) is how the app and `splashdownctl` reach the background
service. Owner-only keeps other users out, but every program running as you could connect. So the
service decides **when a client connects** what it may do, from the process the kernel reports on the
other end (`LOCAL_PEERTOKEN`). See `Sources/SplashdownDaemonKit/Access.swift`.

| Role | Who | May |
|---|---|---|
| owner | The `Splashdown` program in the same folder as the service's own program, with a valid signature (once the service is signed with a Developer ID: from the same team, and as that very program), outside every session, that has **proven** it (below). Also this process itself, and the service's parent when the Splashdown folder is not the user's own (tests). | everything |
| session(id) | Any descendant of the program a session started, or a process in its terminal session. Neither can be claimed: a process cannot choose its parent or join another session. | hooks, status line, notifications and secrets **for that session only**; hello, ping |
| tool | A live program outside every session (`splashdownctl` in another terminal, a script) | list, create **new** sessions (which run **without the context's secrets**), notify, stop. `splashdownctl reload`: only the signed `splashdownctl` in the same folder as the service's own program, and only to itself |
| restricted | A process that ended before it could be looked at, that says it came from a session (`SPLASHDOWN_SESSION_ID` in its environment) but is no longer under it, or whose connection another program took over | hello, ping, notifications without a session |

Only the owner may type into sessions, read their output, read or change secrets, change aliases,
variables or settings, or replace the service with another program. A refused request gets
`Not permitted: …` and is noted in `daemon.log`. Short-lived CLI commands wait for the service's
answer before they exit, so the service can still see who they are.

**Proof.** The kernel reports the process that last used the connection, as it is now. A connection can be
shared between processes, and a process can turn into another program, so looking once is not enough
for the role that may do everything. A client that looks like the app gets a random question and is a
*tool* until it has answered. The answer counts only when the process that gave it is the same run of the
same program (pid and pid version) as the one looked at. After that the service looks again at every
read: when another process uses the connection, it may only report from then on. Splashdown answers
only on connections it opened itself, does not pass them on to programs it starts, and drops
standard input, output and error that are sockets. An app from before this has no answer and is treated as a *tool*:
after an update made outside the app, quit the window and open it again. An app that answers after the time is up (15 seconds)
is disconnected and connects again, with a new question.

**Number of connections.** Programs other than the app may have 160 connections open at once, 48 of them from one session.
The app always gets one.

## Git in folders you visit

Splashdown runs git by itself in the folder a session is in, to show the branch and what is not committed.
A repository's own settings can name programs for git to start, so before git runs, the settings in the repository and
its worktree are compared with a list of harmless ones (`Sources/SplashdownCore/GitGuard.swift`). Anything else,
also a setting the list does not know, is shown in the git section and nothing runs there until **Allow** is
pressed. That covers those settings with those values in that repository (`git-allowed.json` holds fingerprints of them);
a change asks again. The git buttons have the same check, which then includes submodules.

- What Splashdown runs by itself to look reads a private copy of the settings, the one that was checked, so settings that change
  afterwards are not used. Settings that you have allowed, that include other files, are kept per worktree or turn on git's own
  file-system monitor are read from the repository, and so they are for fetching and for the buttons.
- What Splashdown runs by itself never runs the repository's hooks and does not go into submodules, so changes
  inside a submodule's files do not count as "not committed". Fetching runs no hooks either.
- Git writes nothing in a repository whose `.git` folder (or a submodule's, for the buttons) has links to folders or out of it, other
  than for the hooks, `info/exclude` and `info/attributes`. Checkouts made
  by Android's `repo` or `git-new-workdir` are built of such links: they are shown, but not fetched, and the buttons do not work there.
- Commit, Pull, Push and Merge do run hooks, as the same command typed in a terminal does.
- An approval is for the setting, not for what is in the script it names.
- A bare repository among the files of another one is not used.
- A folder a program reports (OSC 7) counts only when the program in the foreground really is there, so output from another
  computer or a file moves nothing.

## Claude and conflicts

"Resolve" has Claude Code edit the files in conflict. It has no shell, may edit only inside the repository (not
`.git` or `.claude`), and does not load the repository's Claude settings, hooks or MCP servers.
A Claude Code without `--restricted`, which keeps its file tools to the folder, is not asked: update it first.
Splashdown stages the result and concludes the merge or rebase. Nothing is pushed until the button is pressed
again. The call that writes a commit message has no tools at all.
It is sent what is about to be committed (up to 60,000 characters), with strings shaped like keys and passwords taken out;
that goes to the user's Claude account through Claude Code on every Commit with changes.

## Links and questions from programs

- A click on a link to a file opens the kinds that are only looked at or edited: text, source code, pictures, sound, film, PDF and
  plain folders, as far as macOS knows them as such. Files that can run are refused, scripts (`.sh`, `.py`, `.js`) among them.
  Every other kind is shown in Finder instead of opened, and so are web pages, XML, SVG and playlists.
- The Inbox shows all of the command, address or request an agent asks about (for a file its name; what is written in it is shown
  in the session), above the buttons that answer (up to 20,000 characters; then it says how
  much is missing). For agents that do not report their questions the command is read off the screen, row by row; when its
  beginning may be above what is read, the Inbox says so.
- Names and messages from GitHub are shown on one line, shortened and without invisible characters, and a click on a run opens only
  `https://github.com`.

## The automation socket

`SPLASHDOWN_AUTOMATION` (tests, demos) gives full remote control of the app. It opens only with a
Splashdown folder of its own (`SPLASHDOWN_HOME`, resolved through links), never with the user's own,
because any program can start the app with any variables (`open --env`).
`SPLASHDOWN_UPDATE_FEED`, `SPLASHDOWN_UPDATE_REQUIREMENT` and `SPLASHDOWN_SECRETS_FILE` follow the same rule.

## Signing and updates

The app and `splashdownctl` are signed with the hardened runtime (`packaging/Splashdown.entitlements`).
Another program therefore cannot load code into them with `DYLD_INSERT_LIBRARIES` and borrow their
privacy permissions or Keychain access. Releases are signed with a Developer ID and notarised.

**A download is installed only when it is signed with the Developer ID of Splashdown's team** (27S8VA45ZG),
whatever signs the copy it replaces, and on top of matching its published checksum. The app's updater and `install.sh`
check the very copy they put in place, and refuse when the check cannot be made. They leave a quarantine mark alone,
but downloads made this way normally have none, so Gatekeeper does not look at them: the signature is the check. Homebrew checks the checksum in the cask, and Gatekeeper the notarisation.

Local builds (`scripts/build-app.sh`, `scripts/update-local.sh`) download nothing and need none of this. Update Splashdown in a
copy run from a checkout first pulls the checkout's branch when nothing is being edited there, and then builds and signs
what came: it trusts whoever can push to that branch. They are signed with the team's Developer ID when this Mac has it, else ad-hoc;
`CODESIGN_IDENTITY` decides otherwise. A service signed by a team accepts only an app of that team, so the
scripts stop before an ad-hoc build replaces a signed copy whose service is running.

The release workflow tests in a job without the signing secrets and with a read-only token, and builds, signs
and publishes in another from a fresh checkout.

Splashdown Dev, which `scripts/update-local.sh` makes, is signed with other identifiers than the released app, for the
app and for `splashdownctl` alike. Which of the two a program is, is compiled in (`AppVariant`). Neither app's service
takes the other app for its own, their secrets are in separate Keychain items, and macOS gives each its own
permissions. The folders of both count as the user's own where a rule above says so.

## Known limits (not fixed)

- **Same-user code is not contained.** A program running as you can edit `~/.zshrc`, read
  `~/Library/Application Support/Splashdown/logs` (all scrollback) and `workspace.json`, or modify
  `/Applications/Splashdown.app` and re-sign it. The roles stop the socket from making that easier, and
  from making an agent in one session into a remote control for all of them. They do not replace
  macOS's own boundaries.
- **A program that deliberately leaves its session** (double fork, `env -i`, `launchctl`, `open`)
  becomes a *tool*. It can then create sessions and run commands with Splashdown's privacy permissions
  (Full Disk Access, if granted). Those sessions get no secrets.
- **0.1.0 has the older updater**, which accepts any download that matches its published checksum. The first update from it is
  the last one checked that way.
- **What the user allowed is a file.** A program running as you can write `git-allowed.json`, as it can your `~/.gitconfig`.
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
