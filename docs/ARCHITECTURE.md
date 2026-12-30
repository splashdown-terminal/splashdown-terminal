# Where things are

A map for finding the right file quickly. It names files and the main types in them; it does not
repeat what the code says. When a file's job changes, change its line here.

```
Splashdown.app ──── unix socket (daemon.sock) ──── splashdownctl daemon ──── PTYs ──── shells, agents, services
 SplashdownUI                                        SplashdownDaemonKit
 AppModel ← Snapshot / SnapshotChange ─────────── SessionHost
          ─ ClientMessage (input, resize, put…) →
```

The service owns every session, so the window can quit or be replaced without ending anything.
The app holds no session state of its own: it shows the last `Snapshot` and sends requests.

## How a change reaches the screen

1. Something happens in a session: output, a hook from an agent, an exit, a timer round (`SessionHost.tick`, once a second).
2. `SessionHost` updates `Workspace` (what the user set up: saved in `workspace.json`) or `SessionRuntime`
   (what is true right now: state, branch, agent status; `runtime.json`), and broadcasts.
3. Clients that asked for it get only what changed (`SnapshotChange`), others a whole `Snapshot`.
4. `AppModel.receive` drops a snapshot that looks the same as the last, publishes the rest.
5. SwiftUI views read `AppModel`. Sidebar rows compare their own `SessionRowState` and skip unchanged ones.
6. Terminal output takes a shorter path: bytes go to the session's `TerminalController`, which feeds SwiftTerm.

Going the other way, a click or shortcut becomes a `KeyAction` name → `AppModel.perform` → usually a
`ClientMessage` to the service (`model.client?.send(…)`).

## SplashdownCore: logic without AppKit

| File | Holds |
|---|---|
| `Models.swift` | `Workspace`, `WorkContext` (saved as "realm"), `SessionSpec`, `SessionRuntime`, `Snapshot`, `ActionItem` (an Inbox entry), todos, aliases, variables, secrets' names |
| `Protocol.swift` | `ClientMessage`, `ServerMessage`, framing, the protocol version |
| `AppVariant.swift` | Splashdown or Splashdown Dev: name, folder and identifiers, decided when compiled |
| `Config.swift` | The settings file: `Settings`, `ConfigFile` (read, write, patch one line), toolbar items |
| `KeyBindings.swift` | `KeyActions.all`: every action with name, title, default shortcut; menus; `keybind` lines |
| `Agent.swift` | `AgentTracker`: an agent's state from OSC 7501, hooks and the screen; Claude hook events; continue-after-sleep |
| `AgentCatalog.swift` | Built-in and user-defined agents: commands, resume, screen rules |
| `Repos.swift`, `RepoWatch.swift`, `History.swift` | git status, the git buttons' tasks, FSEvents watching, prompt history |
| `GitGuard.swift` | Which repositories git may run in without asking: the harmless settings, the question, what was allowed. Use `Repos.look` for what the app does by itself and `Repos.act` for a button, never `Repos.git` |
| `SessionOutlook.swift` | What the status bar under an agent says and which next step it offers |
| `Shell.swift` | Shell integration scripts, alias/variable files, the block in `~/.zshrc` |
| `PromptLibrary.swift` | The Prompt Manager's data, `{{variables}}`, header and footer |
| `Usage.swift` | Token counts from transcripts, plan usage, prices |
| `Fuzzy.swift` | Search Everything's matching and ranking |
| `Skills.swift`, `Dictation.swift`, `Actions.swift`, `FolderTree.swift`, `TerminalLinks.swift`, `Themes.swift`, `Update.swift`, `Secrets.swift`, `Paths.swift`, `Replay.swift` | What their names say; `Paths.swift` lists every file Splashdown keeps |

## SplashdownDaemonKit: the service

| File | Holds |
|---|---|
| `SessionHost.swift` | The service: sessions and PTYs, handling of every `ClientMessage`, the 1-second round, persistence, restore. `SplashdownVersion.current` |
| `Access.swift` | Who a connected client is (owner, session, tool, restricted), how the app proves itself, and what each may do. Read `docs/SECURITY.md` before changing |
| `Socket.swift` | `UnixSocket`, `DaemonServer`, `DaemonClient` (the app and CLI side), starting the service |
| `TermEngine.swift` | A headless SwiftTerm per session: the screen as text for status rules and search |
| `Handoff.swift`, `Updater.swift` | Passing live sessions to a new build; installing updates |
| `Zshrc.swift`, `Keychain.swift`, `ProcInfo.swift` | The `~/.zshrc` block, the Keychain item, process lookups |

## SplashdownUI: the app

| File | Holds |
|---|---|
| `App.swift` | `AppDelegate` (windows, menu bar, key monitor), `AutomationGate`, `AutomationServer` (the test socket and its `state()`) |
| `AutomationTree.swift` | `UITree`: a window as text, for the `tree` command |
| `AppModel.swift` | All app state and what commands do; connection to the service; `SidePanel`, `Sheet`, `SettingsTab` |
| `Keys.swift` | `AppModel.perform` (action name → code), key handling, Settings ▸ Keys |
| `MainViews.swift` | `RootView`, toolbar, panes (`PaneTree`, `PaneView`), status marks |
| `Sidebar.swift` | Context switcher, arrange bar, `SessionRow`, new-session buttons |
| `Repos.swift` | The git section, activity and mode icons, resize handles, the elapsed-time label |
| `Panels.swift` | Inbox, Todos, Overview, Search Everything |
| `SessionStatusBar.swift`, `UsageView.swift`, `Skills.swift`, `PromptManager.swift`, `Dictation.swift` | One feature each |
| `SettingsViews.swift`, `AgentSettings.swift`, `Sheets.swift` | The settings window's pages; dialogs |
| `Terminal.swift` | `SplashdownTerminalView` (SwiftTerm subclass), `TerminalController` (one per session), `TerminalHost` (SwiftUI wrapper) |
| `Theme.swift` | Colours (`Tok`), button styles, `.autoID`, `AutomationRegistry` |

## Recipes

**A setting.** Field in `Settings` (`Config.swift`), a `case "its-name":` where the file is read and
an `Entry(keys: ["its-name"])` where it is written, a row in `SettingsViews.swift`. Test in
`Tests/SplashdownCoreTests/SearchConfigTests.swift`. Settings reload live; nothing else to wire.

**An action** (menu item, shortcut, Search Everything entry). One `KeyAction(…)` line in
`KeyActions.all`, its menu position in `KeyActions.menus` if it belongs in one, and a case in
`AppModel.perform` (`Keys.swift`). `actionsWithoutHandler` in the app's `state` must stay empty; the
README table is regenerated with `SPLASHDOWN_WRITE_README=1 scripts/test.sh --filter theReadmeTableIsTheActionTable`.

**A side panel.** A case in `SidePanel`, the view in the `switch` in `RootView` (`MainViews.swift`), a
`ToolbarItem` if it has a button, an action to toggle it.

**Something the service must know or do.** A `ClientMessage` case (`Protocol.swift`), its handling in
`SessionHost.handle`, and who may send it in `Access.swift`. Old apps and services meet during an
update: add optional fields, do not rename, and bump the protocol version only when they cannot talk.

**A named control.** `.autoID("area.thing")`. It is clickable from tests (`app.click("area.thing")`)
and from `scripts/bf click`, and shows in `scripts/bf ui`.

**State a test needs.** A key in `AutomationServer.state()`. Never a secret's value.

**A UI test.** `let app = try await AppDriver.start(); defer { app.cleanup() }`, then `app.key`,
`app.click`, `app.wait("what") { condition }`, `app.screen(name)`. Wait for conditions, never sleep.
When it fails, the message carries the app's state and the path of a picture.

**A SwiftTerm change.** Edit `Vendor/SwiftTerm`, then record it as a patch against upstream 1.99.3 in
`patches/` (`git diff --relative=Vendor/SwiftTerm -- Vendor/SwiftTerm`), so the next upgrade can carry it.

## Files Splashdown keeps (in `SPLASHDOWN_HOME`, by default `~/Library/Application Support/Splashdown`, or `…/Splashdown Dev`)

`workspace.json` (contexts, sessions, aliases, variables, todos), `runtime.json`, `config` (settings),
`prompt-library.json`, `usage.json`, `logs/<session>.log` (scrollback), `daemon.sock`, `daemon.pid`,
`daemon.log`, `shell/` (integration scripts), `vars/` (per-context variable files).
