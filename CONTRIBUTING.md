# Contributing

Bugs, ideas and pull requests are welcome.

- **A bug**: open an issue with what you ran, what you expected and what happened, plus `montra --version`, your macOS and Xcode versions. Leave out anything of your app that isn't public.
- **A small fix**: open a pull request.
- **Anything larger**, or a change to the config, set or manifest format: open an issue first, so we agree on the approach before you spend time on it. [The design](docs/design.md) says why things are as they are and what was rejected.

## Setting up

You need a Mac with macOS 26 or newer and Xcode with Swift 6.2 or newer.

```bash
git clone https://github.com/<you>/montra && cd montra      # your fork
git remote add upstream https://github.com/hsousa/montra
git fetch upstream
swift test
swift run -c release montra run --project Example --simulator iphone=<udid>   # a real run
```

`swift test` needs no simulator and no store account: it has stand-ins for both. Give a real run a simulator of its own (`xcrun simctl create`), since montra changes its settings.

## A pull request

- One change each, with a test that fails without it. Copy, docs and looks need none.
- `swift test` passes on your Mac. Say so in the pull request, and say what you didn't try on a real simulator. GitHub runs it too, without `ReferenceTests`, once the owner approves the run.
- If `ReferenceTests` fails and you didn't change how slides are drawn, don't record the images anew: say which one failed, by how much, and on which macOS. They were drawn on macOS 27; on macOS 26 `cards-en`, `rows-en` and `rows-ja` are known to differ, because Apple's star symbol does.
- A change that people using montra would notice brings a note in `release-notes/next/`. `scripts/release-notes.sh check upstream/main` says whether one is missing.
- Nothing specific to one app, and nothing that can't be public: credentials, personal data, fonts, or images and models whose licence doesn't let them be passed on.
- Changes to `frames/` are the owner's to make, because of Apple's terms.

[AGENTS.md](AGENTS.md) has the details: which checks go with which part, how to write a release note and a commit message, and the traps of simulators. It is written for coding agents, and most of it helps people too. You may use an agent; read what it wrote before you send it.

What you contribute comes under the [MIT licence](LICENSE). If you add something made by others, say what it is and under which licence.
