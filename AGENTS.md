# montra
Command line tool that makes an app's store screenshots and videos, and keeps its App Store listing's texts; several apps use it. For agents only: keep here what an agent needs and can't quickly find in the code, and delete what stops being true.

This holds for everyone, except [the last section](#the-owners-agents): that is for agents of the owner, who can push here (`gh api repos/hsousa/montra -q .permissions.push` says `true`). Everyone else's work ends in a pull request, as `CONTRIBUTING.md` says.

Where things are written down:
- `docs/design.md`: how it works now, why, what was measured and what was rejected. Read the section you're touching before proposing a change to it.
- `docs/guide.md`: for people using montra. `Sources/montra/Resources/skill.md`: the same for their agents, copied into their repos.
- GitHub issues (`gh issue list`): all open work. File what you find and don't fix, and say whether you reproduced it.

## Never
- Put anything app-specific in the tool: no app names in code, copy, colours, captures or credentials. An app's needs go in its own config folder.
- Commit what can't be public, since this repo is, and write none of it in issues either: unreleased plans, credentials, personal data, links to private repos, git history from a private repo, Apple's fonts, or a 3D model whose licence doesn't let it be passed on (its description alone may go in `models/`). Docs may name the first apps, Snout and Table for Four. Apple's device frames in `frames/` are the owner's decision.
- Import one stage from another. Stages talk only through folders and manifests.
- Use undocumented simulator calls for folding or turning outside `montra pose`.
- Upload other than through `asc` and `--confirm`, or submit for review. Run `montra upload --confirm` only when the user asks for that upload: it changes a real store page. Without `--confirm` it only reads.
- Change the repos of apps that use montra. An app's trial config and build go in `.montra/dev/` here (ignored).
- Raise the version for a feature: `Tool.version` is the next release's, and `scripts/release.sh` raises it right after a release.
- Capture on a simulator that may be the user's. Name one of your own with `--simulator <device>=<udid>` on every real run: a name in the config can be theirs.

## Doing a piece of work
1. Read the issue with its comments. If it depends on an open issue, say so and wait. Look facts up yourself; ask the user only for decisions, all the open ones at once, each with a recommendation.
2. Go straight on when the issue settles the approach. Get a yes first when something is left to decide, or the change touches a config, set or manifest format, a decision in the design, or what `upload --confirm` does. Record the decision in an issue comment, and in the design if it changes. Split work too big for one issue into several and hand over the list.
3. Bugs and new logic start with a test that fails on its assertion, not on a compile error; so do fixes found later. Reproduce a bug and find its cause before fixing it. After three failed fixes, stop and tell the user. Copy, docs and looks need no test.
4. Check it (next section), then review your own diff against the issue and this file: every changed behaviour has a test or a stated reason, failure paths and files written by older versions still work, and the design, guide and skill are updated in the same change. Fix what you caused; file what was there before.
5. A change to what people get (`Sources`, `schema`, `frames`, `models`, `motions`) brings a release note, `release-notes/next/<issue>.txt`, or a file with a short name when there is no issue:
   - `NEW: `, `FIXED: ` or `BREAKS: `, then one plain sentence in the present tense, about 60 characters: what someone using montra can now do, or what no longer goes wrong. No internals, no lists of cases. `BREAKS` is for a config, set or manifest that stops working, and also says what to write instead.
   - A fix or addition to something not released yet changes that thing's note instead of adding one.
   - Nobody would notice? End the commit message with `No-Release-Note: <reason>`, next to the other last lines.
6. One commit per issue. Subject: a plain sentence saying what changes, no `feat:` prefix, then an empty line. Body: why, and what wasn't tried for real. Last line `Fixes #N` (bug) or `Closes #N`, or `Refs #N` when part of it is left, which you then say in an issue comment. Small work needs no issue.
7. Rebase on `origin/main`, the main branch of `hsousa/montra` (`upstream/main` in a fork), run `scripts/release-notes.sh check && swift test` (`check upstream/main` in a fork), and open a pull request. The owner's agents land instead.

## Checking it
Always: all of `swift test` after the last edit (`--filter <Suite>` while working). It uses a fake `simctl` and a fake `asc`, so it says nothing about real simulators, stores or looks. Say what you didn't try for real. A suite that writes video needs `.ownThreads`, or it can hang on a Mac with few cores.

| Touched | Also |
|---|---|
| `Config` | `schema/montra.schema.json` (a test compares them) |
| `Layer`, `SlideSet` | `schema/set.schema.json` (same) |
| `Motion`, `Formula` | `schema/motion.schema.json` (same). A function's meaning is in files others have: add functions, don't change them |
| capture | two real runs give the same `pixels` in `raw/manifest.json`; a `retake` there differed too little to see. A green run alone proves nothing. `scripts/smoke.sh` does this for the iPhone, on a simulator it makes and deletes |
| `Sources/MontraTesting/MontraTesting.swift`, `Sources/MontraCapture/Resources/*.txt` | Xcode builds these during a run, `swift build` doesn't: really capture a screen with `steps` or `parts`, on the Duo's inner screen too |
| recording: `Recording.swift`, `recorder.m.txt`, `Movie.swift` | record a screen with sound on a real simulator: `swift test` has a stand-in for `simctl`'s movie and for the library. Look at `.montra/review/recording-*.png`; motion and sound are for the user to judge |
| video sets: `Video.swift`, `Moving.swift`, `Motion.swift`, `Sound.swift` | `montra video` on the example app's `video` set, then look at frames of the MP4 in each language; motion and sound are for the user to judge |
| see-through clips: `Clip.swift`, `Movie.Kind` | export a real recording as `.webm` and look at it over a pattern in a browser: edges, shadow, colours |
| `scripts/release.sh` | `swift test` has stand-ins for Apple, GitHub, the Homebrew tap and signing: say what you didn't try for real. After a change to the formula, `brew style` and `brew install` it from a tap in a Homebrew of its own (a clone of Homebrew/brew, not under `/tmp`), not the user's |
| the clock | watch the simulator's CPU: a wrong deadline makes every process spin |
| compose | look at `.montra/review/<set>.png`: checks measure layout, not looks. When `ReferenceTests` fails and the change is meant: `MONTRA_RECORD=1 swift test --filter ReferenceTests`, then look at every image in `Tests/MontraTests/References` that changed |
| render colours | compare saturated patches: a missing Display P3 to sRGB conversion doesn't show on near-whites. `ReferenceTests` covers the ones it draws |

Real runs: `swift run -c release montra run --project Example --simulator <device>=<udid>`. Use release, since comparing pixels is slow in debug.

## Simulator traps
- Short on memory, simulators die mid-run and `simctl` hangs. Check `uptime` and swap before blaming the code.
- Booting a simulator breaks timers in every other one 10 s later, which leaves the home indicator on. montra's own boots are protected; one booted with `simctl` or Xcode isn't.
- One shut down right after `simctl uninstall` can still have the app at next boot.
- An app's own `DYLD_INSERT_LIBRARIES` does nothing on a simulator montra booted: the one it was booted with wins. `MONTRA_LOAD` loads a library instead (`attention.c`).
- XCTest's `isHittable` is true for elements under a card or a sheet.
- Changing language or region needs a full restart: restarting SpringBoard keeps the first 12/24-hour style.
- `simctl status_bar --time` with a full date writes the date in English whatever the language; with a plain time, the day follows the system's clock and language. The time is rewritten in the system's region either way (`9:41` or `09:41`).
- `simctl launch <udid> com.apple.springboard` goes to the home screen. An app launched over another shows a "◂ Settings" link in the status bar.
- On the Duo's inner screen `XCUIApplication().frame` is upright while its elements' frames are not. Use the window's, and drag from an element.

## The owner's agents
Only for who can push to `hsousa/montra`; see the top.
- Land finished, tested work on `main` without asking, and without a pull request: after step 7's checks, push without force. If your environment has its own way to land, use that instead. Don't land what the user still has to judge, such as how a slide looks: say what to look at.
- Before landing someone's pull request, read all of it before running it: building and testing run its code on this Mac. Keep their name as the commit's author.
- Never install a branch: `~/.local/bin/montra` is `main`, for every app on this Mac, and the merge queue installs each landing. To try a branch in an app, call its `.build/release/montra` by full path. If `montra --version` there is wrong after a landing, run `scripts/install.sh` on `main`; `--back` returns to the build before.
- Never run `scripts/release.sh --confirm` unless the user asks for that release: it publishes. Without `--confirm` it shows the plan and the notes.
