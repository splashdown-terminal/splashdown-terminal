# Recorded agent output

Raw terminal output of the real agent CLIs, recorded on 2026-11-28 by running them in a dev copy of
Splashdown (132 × 49 cells) and copying the session's log. `AgentReplayTests` plays each folder back
part by part (`01.bin`, `02.bin`, …), so the tests need neither the CLIs nor an account.

| Folder | Agent | What the parts are |
|---|---|---|
| `codex-turn` | Codex 0.172.0 | started · prompt sent · approval asked · approved · done · idle after focus · prompt · stopped with Esc · prompt · API error |
| `codex-trust` | Codex 0.172.0 | the folder trust dialog |
| `codex-signin` | Codex 0.172.0 | the sign-in screen of a Codex that is not signed in |
| `opencode-turn` | OpenCode 2.4.1 | started · prompt sent · answered |
| `opencode-permission` | OpenCode 2.4.1 | started · prompt sent · permission asked |
| `gemini-start` | Gemini CLI 0.71.1 | folder trust dialog · sign-in dialog |
| `aider-questions` | aider 0.86.2 | its three start-up questions, one per part |
| `aider-turn` | aider 0.86.2 | started · waiting for the model · answered |

Codex and aider talked to a local stand-in for the model API (no account), OpenCode to one of its
free models. The parts are cut where the agent's next status report begins; nothing inside them was
changed.
