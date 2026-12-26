# montra

Store screenshot tool shared by several apps. `docs/design.md` is the design: read the section you're touching, and update it in the same change when a decision changes. This file is for agents only: keep it to what an agent needs and can't quickly find in the code. Open work is in GitHub issues (`gh issue list`): file what you find and don't fix, and say whether you reproduced it.

## Rules
- Nothing app-specific in the tool: no app names in code, copy, colours, captures or credentials. An app's needs go in its own config folder. Docs may name the first apps, but never include unreleased plans, credentials, personal data or links to private repos.
- Written to be open-sourced. Apple's device frames are in `frames/` by the owner's decision. A 3D model goes in `models/` only if its licence lets it be passed on; otherwise only its description does. Never commit Apple's fonts. Never copy git history from a private repo.
- Stages talk only through the folder layout and manifests in the design. A stage never imports another stage.
- Undocumented simulator behaviour (folding, turning) stays behind `montra pose`.
- Uploads go through `asc`, only with `--confirm`, and never submit for review.
- The first apps' repos (`../snout`, `../table-for-four`) are read-only from here: other sessions work there.

## Working here
- `swift test` covers everything against a fake `simctl` and a fake `asc`. Changing `Config` means changing `schema/montra.schema.json` too, and `Layer` or `SlideSet` means `schema/set.schema.json` (tests compare them).
- `Example/` is the app to try things on: `montra run --project Example --simulator <device>=<udid>`.
- A pilot app's config and build live in `.montra/dev/` (ignored), never in the app's own repo. Try captures there with `--project` and `--simulator <device>=<udid>`; use a release build, since pixel comparison is slow in debug.
- Two real runs must give the same `pixels` in `raw/manifest.json`, and any `retake` there is one that differed too little to see. That, not a green run, is what shows capture works.
- Every real run on a simulator names one of its own with `--simulator`: a name in the config can be the user's. Watch its CPU after touching the clock: a wrong deadline makes every process spin.
- `montra upload` without `--confirm` only reads, so it is safe to try. `--confirm` changes a real app's store page: only when the user asks for that upload.
- Look at `.montra/review/<set>.png` after composing: checks measure layout, not whether a slide looks right.
- `Sources/MontraTesting/MontraTesting.swift` and `Sources/MontraCapture/Resources/*.txt` are built by Xcode when a run needs them, not by `swift build`: after touching them, capture a screen with `steps` or `parts` for real, on the Duo's inner screen too.

## Prototype
`prototype/` is throwaway: take findings from it, don't build on it. App-derived inputs and outputs live in `prototype/local/` (ignored, so absent from a fresh clone).

- Builds queue machine-wide, so type-check first: `swiftc -typecheck prototype/Sources/proto/*.swift`. Then `swift build -c release --package-path prototype`.
- `proto still <scene.json> <out.png> [time]`, `proto clip <scene.json> <out.mp4>`, `proto phone <config.json> <out.png>`. Don't pipe them to `head`: it kills the run before the file is saved, leaving the old image.

## Traps
- Check render colours on saturated patches, not near-white ones: a missing Display P3 to sRGB conversion is invisible on whites.
- Japanese lines: SwiftUI's own breaking splits words. Break with `CFStringTokenizer` and keep single-character particles with the previous word.
- A simulator shut down right after `simctl uninstall` can still have the app at next boot.
- On a Mac short on memory, simulators die mid-run and `simctl` hangs. Check `uptime` and swap before blaming the code.
- `simctl launch <udid> com.apple.springboard` goes to the home screen. An app launched over another one shows a "◂ Settings" link in the status bar.
- `simctl status_bar --time` with a full date writes that date in English whatever the system language; with a plain time the day comes from the system's clock and language. Either way the time is rewritten in the system's region (`9:41` or `09:41`). Changing language or region needs a full simulator restart: restarting SpringBoard keeps the first one's 12/24-hour style.
- Booting a simulator breaks timers in every other one 10 s later (they share memory), which leaves the home indicator on. montra's own boots are protected; one you boot with `simctl` or Xcode isn't.
- Never draw slides with SwiftUI's `ImageRenderer`: it uses the GPU, and under heavy load it returned an all-black image with no error.
- On the Duo's inner screen `XCUIApplication().frame` is upright while its elements' frames are not. Use the window's, and drag from an element.
- macOS draws nothing for `var(--x, #abc)` in an SVG; compose swaps in the fallback.
