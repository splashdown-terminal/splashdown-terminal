# Working on Splashdown (for AI agents, and people in a hurry)

Splashdown is a macOS terminal for many sessions and several AI agents at once: a SwiftUI/AppKit app, a
background service that owns the sessions, and a CLI. Swift package, no Xcode project.

This file is the short version. Details: `docs/AGENT-TOOLS.md` (looking at the app),
`docs/ARCHITECTURE.md` (where things are), `docs/SECURITY.md`. What was built and verified, one file
per piece of work, is in the private notes at `../splashdown-internal/status/`
(`grep -ril "word" ../splashdown-internal/status`, then read that file), when you have that checkout.

**This repository is public.** Never commit notes, research, plans, personal paths, machine details,
tokens or anything about the owner here; internal notes go in `../splashdown-internal`.
The history was rewritten on 2026-11-30: a branch started before that is moved over with
`git rebase --onto origin/main <old main commit it started from> <branch>`, never merged.

## Seeing what you changed

You cannot see the owner's screen, and you do not need to. One command builds this checkout and
starts a private copy of the app, off screen:

```sh
scripts/bf up --demo        # build + start, with stand-in agents, a service and shells (about 6 s after a build)
scripts/bf shot             # a picture of the window; prints a PNG path: open it with your image reader
scripts/bf ui               # the same window as text: every label, button and field, with names you can click
scripts/bf state            # what the app thinks: sessions, panels, focus, inbox
scripts/bf click toolbar.actions && scripts/bf shot inbox
scripts/bf key cmd+shift+o    scripts/bf type "git status" --enter    scripts/bf screen
scripts/bf settings appearance && scripts/bf shot --window settings
scripts/bf down             # stop it (it also stops by itself after 30 minutes without use)
```

After every code change run `scripts/bf up` again: it rebuilds and restarts, so you never look at an
old build. `scripts/bf help` lists everything. Look before you say a UI change works: take the
picture, read it, and check the thing you changed at full size (`scripts/bf shot --crop NAME`).

What the copy is: its own folder under `/tmp/splashdown-dev-<uid>/`, its own HOME, a file instead of
the Keychain, no Dock icon, never takes the keyboard. It cannot reach the installed Splashdown or its
sessions. Real agents (Claude Code and others) are not signed in there; `scripts/demo/agent.sh`
plays them. What only a person can check (a real microphone, a real drag, the look on a real
display) goes in your report as "not verified", never as done.

## Rules that have cost hours when broken

- **Other sessions share this Mac.** Several agents work on this repository at once, and the owner
  runs the installed app (`/Applications/Splashdown.app`) with those sessions inside it.
  Work in a git worktree of your own (`git worktree add ../splashdown-wt-<topic> -b <branch> origin/main`),
  not in the main checkout.
- **Never touch the live app or its service.** Do not run `scripts/build-app.sh`, `scripts/make-dmg.sh`
  or `scripts/demo/stage.sh` to try something out, do not `pkill Splashdown`, and do not call a
  `splashdownctl` with `SPLASHDOWN_SOCKET`/`SPLASHDOWN_SESSION_ID` set (a shell inside Splashdown has them; the
  scripts here unset them). `scripts/bf` is the safe way to run the app.
  Do not start or restart the owner's app from a terminal inside Splashdown either (`open`, the binary):
  ask the owner to open it from the Dock. Started from a session it inherits that session's variables;
  the app now drops them at launch, but older builds come up with every terminal empty.
- **Tests: `scripts/test.sh`, never a bare `swift test` in a loop or in the background.**
  The script takes a lock for the whole Mac, so runs from different sessions queue instead of
  starving each other into timeouts. `scripts/test.sh --filter Name` runs part of it. Wait for a run
  to finish before starting another.
- **A failed UI test leaves a picture.** The failure message ends with `picture: /tmp/splashdown-test-failures-<uid>/…png`. Look at it first.
- **Installing a build for the owner** is `scripts/update-local.sh`: it builds and restarts only Splashdown Dev, an app of its
  own beside the released one (`AppVariant`). Only
  when asked. Releases (`gh workflow run release.yml`, or `scripts/release-local.sh` when GitHub's Mac
  runners do not come) are started by the owner only.
- **Push to main only when the owner says so** ("main" or "push to main"). Then: commit, merge
  `origin/main`, run the tests, push, fast-forward the main checkout, remove your worktree and branch.

## Where things are

| Target | What | Tests |
|---|---|---|
| `Sources/SplashdownCore` | Models, settings file, key bindings, agents' status rules, git, prompts, protocol. No AppKit. | `Tests/SplashdownCoreTests`: plain logic, under a second |
| `Sources/SplashdownDaemonKit` | The background service: PTYs, sessions, hooks, secrets, the socket and who may do what on it | `Tests/SplashdownDaemonTests`: a real service on a private socket |
| `Sources/SplashdownUI` | The app: `AppModel` (state and commands), views, terminal view, the automation socket | `Tests/SplashdownUITests`: the real app, driven through the automation socket |
| `Sources/SplashdownCLI` | `splashdownctl` | in the service and app tests |
| `Vendor/SwiftTerm` | The terminal emulator, vendored with our patches (`patches/` records them) | upstream's |

How a change reaches the screen: service (`SessionHost`) → `Snapshot` over the socket → `AppModel.receive`
→ SwiftUI views. Something a user can do is a `KeyAction` in `Sources/SplashdownCore/KeyBindings.swift`
(menu, shortcut, Search Everything and README table all come from that one table) carried out in
`AppModel`. `docs/ARCHITECTURE.md` has the file-by-file map and the recipes (add a setting, an
action, a panel, a named control).

## Conventions

- **Name what a test must click**: `.autoID("area.thing")` on the view. It then shows in `scripts/bf ui`
  and can be clicked by name. Give accessibility labels to icon-only controls; `bf ui` reads those too.
- **Expose state, not pixels, to tests**: add a key to `AutomationServer.state()` (`Sources/SplashdownUI/App.swift`).
- **Every bug fixed gets a test** that fails without the fix. UI tests are sentences:
  `aSnapshotShowsTheTerminalsTextOnItsBackground`.
- **Record what was and was not verified** in a new file `../splashdown-internal/status/YYYY-MM-DD-what-it-is.md`
  (commit and push it there, not here), with the names of the tests. Say plainly what nobody has
  looked at. Never edit another session's entry. No internal checkout? Put it in the pull request.
- Comments say why, in plain words. No new dependencies without asking. `workspace.json` and the
  protocol keep old names readable (a context was once called a realm).
- Environment switches (`SPLASHDOWN_*`) are listed in `docs/AGENT-TOOLS.md`.
