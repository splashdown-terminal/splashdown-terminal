# Contributing

Bug reports, ideas and pull requests are welcome.

- **Bugs and ideas**: open an [issue](https://github.com/splashdown-terminal/splashdown-terminal/issues).
  For a bug, say what you did, what happened and which version (`splashdownctl --version`).
- **Security problems**: never in a public issue; see [SECURITY.md](SECURITY.md).
- **Code**: Splashdown is a Swift package (no Xcode project) for macOS 14 or later, built with
  Xcode 16 or later. [AGENTS.md](AGENTS.md) is the short guide to working on it, for people and
  AI agents alike; [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) says where things are.

```sh
scripts/bf up --demo   # build and start a private copy of the app, with a demo workspace
scripts/test.sh        # all tests
```

Every fixed bug gets a test that fails without the fix. Keep a pull request to one change, and
say in it what you tested and what you could not.

By contributing you agree that your contribution is licensed under the [MIT licence](LICENSE).
