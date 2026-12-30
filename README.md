<p align="center"><img src="site/assets/icon.png" width="128" alt="Splashdown icon"></p>

# Splashdown

A macOS terminal for developers who run many sessions and several AI agents at once.

A splashdown is the moment a mission comes home: the capsule is in the water and the
job is done. You send out shells, services and AI agents; Splashdown watches every one
of them and brings each back to you the moment it needs an answer or has finished, so
you can close the loop and move on. You think fast and type slowly; Splashdown makes
what comes back easy to see and easy to answer.

![Splashdown with agents, services and a shell](site/assets/02-action-list.png)

## What it does

| | |
|---|---|
| **Contexts (Workspaces)** | A context is a workspace for one piece of work: its own sessions, services, agents and environment variables. Switch in one keystroke (`⌃1`–`⌃9`). Everything in the other contexts keeps running. |
| **Inbox** | Every question and permission prompt from every agent, every failed service and finished command, in one place. Answer there without visiting the session. |
| **Search everything** | Press Shift twice. Sessions, contexts, prompts you typed to agents, terminal output, commands, todos, aliases. |
| **Survives restarts** | Quit the app and sessions keep running. After a crash or reboot, shells reopen in their folder with their scrollback, services start again, agents resume their conversation. |
| **Agents are first-class** | Claude Code, Codex, Gemini, Grok, aider and OpenCode, and agents you add yourself in Settings ▸ Agents. Splashdown shows whether each is working, waiting for you, or finished. See [Agents](#agents). |
| **Services and port forwards** | Give a command and optionally a port. Splashdown shows whether the port answers and can restart the command when it dies. |
| **Aliases and environment** | Aliases: a plain list of the ones in your `~/.zshrc` (name, what it runs, delete). Variables: a table, scoped to one context if you like (`KUBECONFIG`, `DOCKER_CONTEXT`). Changes reach shells that are already open at their next prompt. |
| **Todos** | A todo list next to your sessions. Send a todo to an agent as a prompt. |
| **Skills** | Claude Code's skills and commands for the selected session: how often each is used there and in all sessions, switch one on or off, add one, move one to the Trash, read them again. |
| **Improve my workflow** | Reads how you work in a context (counts kept sealed on your Mac, the prompts you typed, what is set up) and suggests changes, each with the number it rests on and one button: a start prompt, a skill, a line in CLAUDE.md, allow rules for commands that only read, MCP servers nobody calls switched off, session names. Every change shows what it will write and can be taken back, and is checked afterwards. Claude is asked for more only after you have seen what is sent. |
| **Prompt Manager** | Keep the prompts you reuse in nested folders. Drag one onto a session and it is typed there, ready to send. `{{variables}}` are asked for, or filled in from the session. |
| **A real terminal** | GPU-rendered, true colour, ligatures, kitty keyboard protocol (Shift+Return works in agents), kitty graphics and sixel, OSC 8 links, OSC 52 clipboard, synchronized output, find in scrollback, splits, themes. Built on [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm). |

More screenshots: [search](site/assets/03-search.png) ·
[overview](site/assets/04-overview.png) · [contexts](site/assets/09-realms.png) ·
[environment editor](site/assets/06-environment.png) · [themes](site/assets/08-themes.png) ·
[light theme](site/assets/10-light.png) · [20-second video](site/assets/splashdown-demo.mp4).
The screenshots show the bundled demo workspace (`scripts/demo/`), where a stand-in
script plays the agents.

## Install

Requires macOS 14 or later.

```sh
# With Homebrew
brew install --cask splashdown-terminal/tap/splashdown

# The latest release, checksum and signature verified, into /Applications
curl -fsSL https://raw.githubusercontent.com/splashdown-terminal/splashdown-terminal/main/install.sh | bash

# Or build it yourself (Xcode 16 or later)
git clone https://github.com/splashdown-terminal/splashdown-terminal && cd splashdown-terminal
scripts/make-dmg.sh         # → dist/Splashdown-<version>.dmg
```

The disk image is also on the [Releases](https://github.com/splashdown-terminal/splashdown-terminal/releases)
page: open it and drag Splashdown to Applications.

Releases are signed with a Developer ID and notarised by Apple; `install.sh` and the app's updater
install nothing else. Splashdown is free and open source.

### Splashdown Dev: a build of your own beside the release

`scripts/update-local.sh` builds a checkout as **Splashdown Dev**, installs it in `/Applications` and starts it. It is
an app of its own, with a wrench on its icon: its own settings, sessions and background service
(`~/Library/Application Support/Splashdown Dev`), and its own permissions in macOS. So you can work in the released
Splashdown and try your changes in the other, and switch between them in the Dock. Run the script again, also from a
shell inside Splashdown, to put the next build in place: only Splashdown Dev restarts, and its sessions keep running.
⌃⌥Space shows the released app; it is off in Splashdown Dev unless you turn it on, and Splashdown Dev leaves
`~/.zshrc` alone.

## Updating

**Splashdown → Update Splashdown** (also in Search Everything) fetches the newest release,
replaces the app and restarts it, with nothing else to click. Your sessions are not
restarted: the background service swaps itself for the new version in the same
process, so every shell, agent and service keeps running with its scrollback, and the
window reopens onto them. `splashdownctl reload` does the service half on its own.

A copy run from a source checkout (`dist/Splashdown.app` or `.build/…`) pulls
that checkout's branch (when nothing is edited there) and rebuilds from it. Local builds need no Developer ID; one from the project's team is
used when the Mac has it. After an update made outside the app (Homebrew, `install.sh`), quit the window and open it
again. A service started by a copy from before this feature cannot hand over; the
first update from it restarts the sessions and restores them the usual way.

## First five minutes

| Do this | With |
|---|---|
| New shell | `⌘T` |
| New Claude Code session | `⌥⌘C` |
| New service, port forward or tool | `⌘N` |
| Split right / down | `⌘D` / `⇧⌘D` |
| Search everything | `⇧⇧` or `⌘P` |
| Inbox | `⇧⌘A` |
| Skills | `⇧⌘L` |
| Go to the next session that needs me | `⇧⌘U` |
| See every session at once | `⇧⌘O` |
| New context / switch context | `⇧⌘N` / `⌃1`–`⌃9`, `⌃⇥` |
| Aliases / environment variables | `⌥⌘A` / `⌥⌘E` |
| Show or hide Splashdown from anywhere | `⌃⌥Space` |

Every one of these can be changed, see [Keyboard shortcuts](#keyboard-shortcuts) below.

**Settings ▸ Toolbar** chooses which buttons the bar above the terminals shows. Inbox
and Todos are hidden until you switch them on there; their shortcuts work either way.

Coming from Ghostty: **Splashdown ▸ Import Settings from Ghostty** reads your font,
theme and cursor settings. The settings file uses Ghostty's `key = value` syntax
(`~/Library/Application Support/Splashdown/config`), and theme files from
`~/.config/ghostty/themes` are picked up.

## Keyboard shortcuts

Every shortcut can be changed. **Settings ▸ Keys** lists every action with its shortcut: search
the list, record a new shortcut, remove it or reset it, and it warns before a chord is taken from
another action. The same is done in the settings file
(`~/Library/Application Support/Splashdown/config`) with Ghostty's `keybind` syntax:

```
# One more shortcut for Usage
keybind = cmd+shift+j=toggle_usage
# Give ⇧⌘A back to the program in the terminal
keybind = cmd+shift+a=unbind
# Type into the focused session (\n, \r, \t, \e, \\, \xHH and \u{HHHH} are read)
keybind = ctrl+shift+g=text:git status\n
# A sequence: ⌃A, then C
keybind = ctrl+a>c=new_shell
# Forget every default and start from nothing
keybind = clear
```

- Modifiers are `cmd` (or `super`), `ctrl`, `alt` (or `opt`) and `shift`. Keys are a character
  (`a`, `1`, `ö`), a named character (`plus`, `minus`, `equal`, `comma`, `period`, `slash`…) or a
  named key (`enter`, `tab`, `space`, `escape`, `backspace`, `delete`, `up`, `down`, `left`,
  `right`, `home`, `end`, `page_up`, `page_down`, `f1`–`f20`).
- Besides the actions in the table (and those without a default shortcut, listed in Settings ▸
  Keys) there are `text:…`, `esc:…` and `csi:…`, which type into the focused session, `ignore`,
  which uses the key up and does nothing, and `unbind`.
- A bound key never reaches the program in the terminal; a key bound to nothing always does. So
  `keybind = ctrl+3=unbind` lets `⌃3` through to the shell.
- The file is read again when it changes; menus, tooltips and Search Everything follow at once.
  A line that cannot be used (unknown action, unreadable key, a chord bound twice) is named with
  its line number at the foot of the window and in Settings ▸ Keys, and the rest of the file
  still counts.
- **Keyboards that are not US ones:** a key is named by the character it types without
  modifiers on your layout, so on a Swedish keyboard `cmd+ö` is the Ö key and `cmd+plus` is the
  + key. With Shift held it is still the unshifted character (`cmd+shift+1`); the shifted
  character without `shift` is accepted too (`cmd+!`). Named keys are the same on every layout.
  A layout without Latin letters falls back to the key's US position.
- **Import Settings from Ghostty** also reads your `keybind` lines: actions Splashdown has an
  equivalent for are converted (`new_tab`, `new_split`, `goto_split`, `close_surface`,
  `toggle_fullscreen`, font size, copy and paste, and others); the rest are named, not dropped.
- Names from before 2026-11-29 are still read: `toggle_action_list` (now `toggle_inbox`),
  `toggle_token_stats` (now `toggle_usage`), `actions` and `tokens` in `toolbar-hidden` (now
  `inbox` and `usage`), and the setting `quick-terminal-hotkey` (now `show-hide-hotkey`).
- Not changeable: Shift twice for search and `⌃⌥Space` to show or hide Splashdown (each can be
  switched off in Settings ▸ General), and `⇧↩` for a new line in an agent prompt.

The defaults (this table is made from the same table the app uses):

<!-- shortcuts:begin (made from Sources/SplashdownCore/KeyBindings.swift) -->
| Do this | Default shortcut | Name for `keybind` |
|---|---|---|
| Search Everything | `⌘P` | `search_everything` |
| Inbox | `⇧⌘A` | `toggle_inbox` |
| Go to Next Session That Needs Me | `⇧⌘U` | `next_needs_me` |
| Usage | `⇧⌘K` | `toggle_usage` |
| Skills | `⇧⌘L` | `toggle_skills` |
| Improve My Workflow | `⇧⌘I` | `toggle_improve` |
| Todos | `⇧⌘T` | `toggle_todos` |
| Prompt Manager | `⇧⌘P` | `toggle_prompt_manager` |
| Dictate | `⇧⌘M` | `toggle_dictation` |
| Overview of All Sessions | `⇧⌘O` | `toggle_overview` |
| Compact View of Claude Sessions | `⇧⌘B` | `toggle_compact_view` |
| Toggle Sidebar | `⌃⌘S` | `toggle_sidebar` |
| New Shell | `⌘T` | `new_shell` |
| New Session… | `⌘N` | `new_session` |
| New Claude Code Session | `⌥⌘C` | `new_agent:claude` |
| Split Right | `⌘D` | `split_right` |
| Split Down | `⇧⌘D` | `split_down` |
| Close Pane | `⌘W` | `close_pane` |
| Zoom Pane | `⇧⌘↩` | `zoom_pane` |
| Next Pane | `⌥⌘→` | `next_pane` |
| Previous Pane | `⌥⌘←` | `previous_pane` |
| Next Session | `⌥⌘↓` | `next_session` |
| Previous Session | `⌥⌘↑` | `previous_session` |
| Go to Session 1–9 | `⌘1` – `⌘9` | `goto_session:1` … `goto_session:9` |
| Close Session | `⇧⌘W` | `close_session` |
| Restart Session | `⇧⌘R` | `restart_session` |
| New Context… | `⇧⌘N` | `new_context` |
| Next Context | `⌃⇥` | `next_context` |
| Previous Context | `⌃⇧⇥` | `previous_context` |
| Go to Context 1–9 | `⌃1` – `⌃9` | `goto_context:1` … `goto_context:9` |
| Copy | `⌘C` | `copy` |
| Paste | `⌘V` | `paste` |
| Cut | `⌘X` | `cut` |
| Select All | `⌘A` | `select_all` |
| Undo | `⌘Z` | `undo` |
| Redo | `⇧⌘Z` | `redo` |
| Find in Scrollback… | `⌘F` | `find` |
| Find Next | `⌘G` | `find_next` |
| Find Previous | `⇧⌘G` | `find_previous` |
| Clear Scrollback | `⌘K` | `clear_scrollback` |
| Bigger Text | `⌘+` or `⌘=` | `font_bigger` |
| Smaller Text | `⌘−` | `font_smaller` |
| Reset Text Size | `⌘0` | `font_reset` |
| Settings… | `⌘,` | `open_settings` |
| Edit Aliases… | `⌥⌘A` | `edit_aliases` |
| Edit Environment Variables… | `⌥⌘E` | `edit_env` |
| Edit Secrets… | `⌥⌘K` | `edit_secrets` |
| Keyboard Shortcuts… | `⌘/` | `edit_keys` |
| Full Screen | `⌃⌘F` | `toggle_fullscreen` |
| Minimize | `⌘M` | `minimize_window` |
| Hide Splashdown | `⌘H` | `hide_app` |
| Hide Others | `⌥⌘H` | `hide_others` |
| Quit Splashdown (sessions keep running) | `⌘Q` | `quit` |
| Stop All Sessions and Quit… | `⌥⌘Q` | `stop_all_and_quit` |
<!-- shortcuts:end -->

## From the command line

`splashdownctl` ships inside the app (`/Applications/Splashdown.app/Contents/MacOS/splashdownctl`).

```sh
splashdownctl list                                   # contexts (workspaces) and sessions
splashdownctl new --kind service --name api --port 8080 -- ./gradlew bootRun
splashdownctl new --agent claude --cwd ~/work/api   # or codex, gemini, grok, aider, opencode, or one of your own
splashdownctl notify "Deploy finished" "v1.4.2 is live"   # shows up in the Inbox
```


## Agents

| Agent | Verified with | Status comes from | Resume after a restart | Answer from the Inbox |
|---|---|---|---|---|
| Claude Code | 2.1.330, live | OSC 7501, then hooks passed for the run, then the screen | `claude --resume <id>`; Splashdown chooses the id | Yes |
| Codex | 0.172.0, live against a local stand-in for the model API (not signed in) | OSC 7501 from Codex itself; the screen for its sign-in and folder trust dialogs | `codex resume <id>`; the id is read from Codex's session file | Yes: approvals, trust, sign-in choices |
| OpenCode | 2.4.1, live with a free model | OSC 7501 from OpenCode itself | `opencode --session <id>`; the id comes with the status reports | Yes: Allow once / Always allow / Reject |
| aider | 0.86.2, live against a local stand-in for the model API | The screen: its "Waiting for …" line and its (Y)es/(N)o questions | `aider --restore-chat-history` | Yes |
| Gemini CLI | 0.71.1: start-up, trust and sign-in dialogs only (no account) | The window title Gemini sets, then the screen | `gemini --resume <id>`; Splashdown chooses the id (`--session-id`). Not verified | Dialogs yes; tool approvals not verified |
| Grok | Not installed, not verified | OSC 7501 if it sends it, then the screen | `grok -r <id>` when an id is known. Not verified | Not verified |
| Your own (Settings ▸ Agents) | – | OSC 7501 and the bell when the agent sends them; else your patterns for working, waiting and finished | Your resume command with `{id}`; the id from OSC 7501 or your pattern | Numbered, arrow-key and (Y)es/(N)o choices are recognised |

An agent of your own needs a name and a command. In the config file it is a group of lines:

```
agent.pilot.name = Pilot
agent.pilot.command = pilot --fast
agent.pilot.resume = pilot --resume {id}
agent.pilot.id-pattern = Session: ([0-9a-f-]+)
agent.pilot.icon = hare
agent.pilot.color = #FF8800
agent.pilot.env = PILOT_MODE=terminal
agent.pilot.waiting = Approve\? \[y/n\]
agent.pilot.finished = ^Done in \d+s
```

`working`, `waiting`, `finished`, `env` and `process` may be repeated. The patterns are regular
expressions tried against the last 30 rows of the screen; the one matching lowest counts. It then
appears in the New menu, in Search Everything and for `splashdownctl new --agent pilot`, and can be
given a shortcut like any other action: `keybind = cmd+alt+p=new_agent:pilot`.

## How it works

```
Splashdown.app  ── unix socket ──  splashdownctl daemon  ── PTYs ──  shells, agents, services
 (window)                        (owns the sessions)
```

The background service owns every terminal session, so the window can quit, crash
or be updated without ending anything. It keeps a scrollback log per session and
enough state to rebuild sessions after a reboot.

Agent status comes from the best signal available: the OSC 7501 program-status
protocol (Claude Code, Codex and OpenCode report it natively), then hooks passed to
`claude --settings` for that run (your own settings files are never edited), then
notifications and what is on screen.

| Package target | What it is |
|---|---|
| `SplashdownCore` | Models, search, config, agent status, shell integration, wire protocol |
| `SplashdownDaemonKit` | Session host, PTYs, persistence and restore, socket server and client |
| `SplashdownCLI` | `splashdownctl` |
| `SplashdownUI`, `SplashdownApp` | The app |

## Tests

```sh
scripts/test.sh            # everything, the three test bundles side by side (about 15 s)
scripts/test.sh --filter X # part of it
scripts/coverage.sh        # with line coverage per target
```

`scripts/test.sh` lets one run at a time happen on the Mac, so runs started from several
terminals or agents queue instead of slowing each other into timeouts.

To look at the app while working on it, `scripts/bf up --demo` starts a private copy built from
the checkout and `scripts/bf shot` takes its picture. [AGENTS.md](AGENTS.md) is the guide for AI
agents (and people) changing the code; [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) says where things are.

Three layers, all run in parallel:

- **Core**: pure logic.
- **Service**: a real background service on a private socket, real zsh, bash and sh
  sessions, commands typed into them, the real `splashdownctl`.
- **App**: each test launches the real app against a private home and drives it
  with key and mouse events dispatched through AppKit, then checks what the terminal
  view shows.

## Status and known gaps

Splashdown is young. Known problems and plans are in the
[issues](https://github.com/splashdown-terminal/splashdown-terminal/issues); see
[CONTRIBUTING.md](CONTRIBUTING.md) to help and [SECURITY.md](SECURITY.md) to report a security problem.

## Licence

MIT, see [LICENSE](LICENSE). Splashdown includes SwiftTerm, also under the MIT licence; see [NOTICE](NOTICE).
