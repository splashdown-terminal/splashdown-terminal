# Looking at Splashdown and driving it: `scripts/bf` and the automation socket

For anyone, human or AI agent, who changes the app and needs to see the result. Before this existed
an agent had to know several environment variables, pick a socket path, start the app by hand and
remember to stop it; its pictures showed terminals as blank boxes; and nothing said what was on
screen in words.

## `scripts/bf`

One file, Python 3 standard library only. `scripts/bf help` prints the list.

| Command | What it does |
|---|---|
| `bf up [--demo] [--size WxH] [--visible] [--keep] [--env SPLASHDOWN_X=…]` | Builds `Splashdown` and `splashdownctl` (debug), stops a running copy of the same name and starts a fresh one. `--demo` adds four stand-in agents in different states, a service, two shells, two git repositories, todos. `--visible` puts the window on screen behind the others, with a Dock icon, so a person can watch. `--keep` keeps the copy's folder (sessions, settings). `--defaults` starts without the config line that shows every toolbar button. A failed build stops the old copy, so nothing stale is left to look at. |
| `bf down [--all]` | Stops the copy and deletes its folder, except the pictures. `--all`: every copy built from this checkout (never another worktree's). |
| `bf list` | Running copies. |
| `bf shot [NAME or PATH] [--window settings] [--crop ID] [--max PX] [--now]` | A PNG of the window, drawn by the app itself. Prints the path. `--crop ID` cuts out one named control (with 12 pt around it) at full resolution. Pictures are scaled to at most 1600 px unless `--max 0`. It waits 0.35 s first so a sliding panel has arrived (`--now` skips that). |
| `bf ui [FILTER] [--window settings]` | The window as an outline: role, `#name` if it has one, label or text, `(disabled)`, position and size. |
| `bf state [KEY…] [--all]` | A summary of the app's state; `--all` for every key; named keys for just those. |
| `bf screen [SESSION] [--service]` | The text in a session's terminal (the focused one by default). Sessions not shown in a pane are read from the service. |
| `bf ids [FILTER]` | Named controls with their rectangles. |
| `bf click NAME` / `bf click X Y [--count 2]` | Clicks a named control once it stands still, or a point measured from the window's top-left corner. |
| `bf key CHORD…` | `cmd+shift+a`, `return`, `escape`, `ctrl+3`, `tab`, `up`… |
| `bf type TEXT [--enter]` | Types into whatever has the keyboard. |
| `bf run [ACTION]` | Runs an action by its name in the settings file (`new_shell`, `toggle_inbox`) or its command id; without a name, lists all of them with their shortcuts. |
| `bf select SESSION`, `bf settings [TAB or close]`, `bf resize WxH` | Shortcuts for common steps. Tabs: general, appearance, toolbar, layout, tooltips, agents, aliases, environment, secrets, shortcuts, about. |
| `bf wait [--screen TEXT [--session S]] [--state KEY=VALUE] [--timeout 10]` | Waits for text in a terminal and/or a state value. Exit code 2 on timeout. Use it instead of `sleep`. |
| `bf ctl ARGS…` | The copy's own `splashdownctl`, pointed at the copy (`bf ctl new --kind shell --name x`). |
| `bf raw JSON` | Any automation command (below). |
| `bf log`, `bf path` | The end of the app's and the service's logs; the copy's folder. |

`-n NAME` picks a copy; the default is named after the checkout's folder, so each worktree has its own.

### A typical loop

```sh
scripts/bf up --demo
scripts/bf click toolbar.actions && scripts/bf wait --state panel=actions && scripts/bf shot inbox
# read the PNG; change the code
scripts/bf up --demo && scripts/bf click toolbar.actions && scripts/bf shot inbox
scripts/bf down
```

### What a copy is, and what keeps it safe

- **Its own everything.** Folder `/tmp/splashdown-dev-<uid>/<name>/` (mode 0700, checked to be yours):
  `state/` is its `SPLASHDOWN_HOME`, `home/` its `HOME`, `secrets.json` stands in for the Keychain,
  `home/.zshrc` for your `~/.zshrc`. The environment is built from nothing: only `USER`, `LOGNAME`,
  `TMPDIR` and `LANG` come from your shell. `PATH` is `home/bin` and the system's folders, so nothing
  you installed (a signed-in `claude`, say) runs there by accident.
- **It cannot be pointed at the real Splashdown.** The app opens its automation socket only when its
  folder is not the user's own (`AutomationGate` in `Sources/SplashdownUI/App.swift`; the user's own is
  judged by the system's user record, so a moved `CFFIXED_USER_HOME` does not fool it), and `bf` never
  passes another folder. `bf up --env` accepts only `SPLASHDOWN_*`/`SWIFTTERM_*` names and refuses the
  ones that define the copy (`SPLASHDOWN_HOME`, `SPLASHDOWN_AUTOMATION`, `SPLASHDOWN_SECRETS_FILE`…).
- **The socket is owner-only** (mode 0600 in a 0700 folder).
- **Pictures show only the copy's own window.** They are drawn inside the app (`cacheDisplay` plus
  the terminals' own drawing), not captured from the screen. No Screen Recording permission is used
  and nothing else on your screen can be in one.
- **The outline needs no Accessibility permission.** That permission is about reading other apps;
  the app reads its own tree.
- **Nothing is left running.** A small watchdog is the app's parent. `bf down`, the app quitting, or
  30 minutes without a `bf` command (`--idle MIN`, 0 for never) ends the app and its service; if the
  watchdog itself is killed, the service (`SPLASHDOWN_EXIT_WITH_PID`) and an off-screen app (test mode
  watches its parent) end on their own. An on-screen copy (`--visible`) then stays as a window you
  can quit; the next `bf up` or `bf down` of that name ends it.
- **The clipboard is the Mac's real one.** `state` carries its text because tests check copying; `bf`
  leaves that key out unless you ask for it by name (`bf state clipboard`). Copying something in a
  copy replaces what you had on the clipboard.
- **Typing is running.** `bf type`, `bf key` and `bf raw` can type into a shell that runs as you
  (in the copy's HOME, but with your user's rights). That is no more than an agent's own shell can
  do, so do not put those commands on an allow-list that your own shell commands are not on.

### Limits

- The caret and a terminal's scroll bar are not in pictures.
- Menus of the menu bar and right-click menus are separate windows and are not in pictures;
  `bf state menus contextMenu` and `bf run` cover what they contain.
- Text is as sharp as on a 2× display; colours are sRGB. What a real display adds (translucency
  behind the window, the GPU's glyph rendering) is not shown: terminals are drawn by Core Graphics
  for the picture and go back to the GPU afterwards.
- Real agents are not signed in inside a copy. `scripts/demo/agent.sh [permission|question|work|finish]`
  plays one; `Tests/Fixtures/agents` holds recorded output of the real ones.
- An off-screen copy runs in test mode: scripted speech instead of the microphone, git polled faster,
  no system-wide hotkey. `--visible` runs the ordinary code paths.

## The automation socket

`SPLASHDOWN_AUTOMATION=<path>` makes the app listen on a unix socket: one JSON object per line in, one
out. It is the same socket the UI tests use (`Tests/SplashdownUITests/Driver.swift`). Handlers are in
`AutomationServer.handle` (`Sources/SplashdownUI/App.swift`).

| Command | Fields | Answer |
|---|---|---|
| `state` | | Everything the app knows that a test has needed: sessions, panels, focus, settings, repos… Add keys here rather than reading pixels. |
| `tree` | `window` (main, settings) | `nodes`: the window as text (`UITree`, `Sources/SplashdownUI/AutomationTree.swift`), `size` |
| `ids` | | `ids` (centres), `frames` (rectangle and window per named control), `windows` (sizes of open windows) |
| `snapshot` | `path`, `window` | Writes a PNG of the window |
| `screen` / `daemonScreen` | `session` (id) | `rows` as the terminal view / the service has them |
| `press` | `id` | Clicks a named control |
| `click`, `drag` | `x`, `y`, `count` / `toX` | Mouse events at window points |
| `key`, `type`, `doubleShift` | `key`, `mods` / `text` | Key events through AppKit |
| `run` | `id` | An action or command |
| `select`, `layout`, `resize`, `window`, `front` | | Selection, panes, window size, which window gets input |
| `settings`, `closeSettings`, `sheet`, `search` | `tab` / `name` / `category` | Opens things |
| `seed` | `aliases`, `env`, `secrets`, `todos`, `prompts` | Fills data for demos |
| `focusedText`, `hit`, `linkTarget`, `searchResults`, `gpuCheck`, `ptySize` | | Probes for particular tests |
| `speak`, `promptDrop`, `promptEdit`, `promptMove`, `sessionDrop`, `sessionDrag` | | Stand-ins for what cannot be synthesised (speech, drags). `sessionDrop`: `{"session","onto","edge"}` (left, right, top, bottom or center) places a session on a pane as a drop in Multi does |
| `quit` | | Quits the app |

## Environment switches

| Variable | Effect |
|---|---|
| `SPLASHDOWN_HOME` | Where Splashdown keeps its files. Anything but the user's own folder (Splashdown's or Splashdown Dev's) counts as a test or demo |
| `SPLASHDOWN_AUTOMATION` | Socket path for the automation socket (needs a debug build, test mode or `SPLASHDOWN_ALLOW_AUTOMATION=1`, and a folder of its own) |
| `SPLASHDOWN_TEST_MODE=1` | No Dock icon, window off screen, never active, scripted speech, quits when its parent ends |
| `SPLASHDOWN_BACKGROUND=1` | Opens behind other windows and leaves the keyboard alone |
| `SPLASHDOWN_SECRETS_FILE` | A JSON file instead of the Keychain |
| `SPLASHDOWN_UPDATE_FEED` | A file or address with release JSON, instead of asking GitHub (needs a folder of its own) |
| `SPLASHDOWN_UPDATE_REQUIREMENT` | With the feed: the code requirement a download must meet, instead of the release's Developer ID. Never when a released copy would be replaced |
| `CODESIGN_IDENTITY` | What `scripts/build-app.sh` signs with; `-` is ad-hoc. Unset: the team's Developer ID when this Mac has it (`scripts/signing-identity.sh`) |
| `SPLASHDOWN_ZSHRC` | The file the alias editor edits instead of `~/.zshrc` |
| `SPLASHDOWN_EXIT_WITH_PID` | The service ends when that process does |
| `SPLASHDOWN_TICK` | Seconds between the service's periodic rounds (tests use 0.2) |
| `SPLASHDOWN_RENDERER=cpu` | Terminals drawn by Core Graphics |
| `SPLASHDOWN_OTHER_FPS` | Frame limit for terminals without the keyboard |
| `SPLASHDOWN_UI_SLOTS` | How many app instances the UI tests run at once |
| `SPLASHDOWN_FAIL_DIR` | Where UI tests put pictures of failures (default `/tmp/splashdown-test-failures-<uid>`) |
| `SPLASHDOWN_TEST_NO_LOCK=1` | `scripts/test.sh` without the machine-wide lock |
| `SPLASHDOWN_RELEASE_TEST_LIMIT` | Seconds `scripts/release-local.sh` gives the tests before it stops them (default 900) |
| `SPLASHDOWN_RELEASE_LOCKED` | Set by `scripts/release-local.sh` for itself once it holds the one-release-at-a-time lock; do not set it |
| `NOTARY_PROFILE` | Notarisation credentials kept in the keychain (`xcrun notarytool store-credentials`), for `scripts/notarize.sh`, `make-dmg.sh`, `release-local.sh` (default `splashdown`) |
| `SPLASHDOWN_WRITE_README=1` | With `--filter theReadmeTableIsTheActionTable`: rewrites the README's shortcut table |
| `SPLASHDOWN_SOCKET`, `SPLASHDOWN_SESSION_ID`, `SPLASHDOWN_CONTEXT` | Set by Splashdown in its sessions. Unset the first two before running a development `splashdownctl` |

## Why a script and not an MCP server

An MCP server was considered. A script does the same work and: every agent can use it (Claude Code,
Codex, Gemini, a person) without configuration or an approval step; nothing keeps running between
calls; there is no second copy of the command list to keep in step; and what it may do is visible in
one file. Pictures reach an agent as a file path, which every agent that can read images can open.
If an agent host without a shell ever needs this, a thin MCP wrapper over `bf` is a small job.
