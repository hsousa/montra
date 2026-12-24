# montra

Store screenshot tool shared by several apps. `docs/design.md` is the design: read the section you're touching, and update it in the same change when a decision changes. This file is for agents only: keep it to what an agent needs and can't quickly find in the code.

## Rules
- Nothing app-specific in the tool: no app names in code, copy, colours, captures or credentials. An app's needs go in its own config folder. Docs may name the first apps, but never include unreleased plans, credentials, personal data or links to private repos.
- Written to be open-sourced. Never commit Apple's frames or fonts, or a 3D model whose licence doesn't allow redistribution. Never copy git history from a private repo.
- Stages talk only through the folder layout and manifests in the design. A stage never imports another stage.
- Undocumented simulator behaviour (the Duo's hinge) stays behind `montra pose`.
- Uploads go through `asc`, only with `--confirm`, and never submit for review.
- The first apps' repos (`../snout`, `../table-for-four`) are read-only from here: other sessions work there.

## Prototype
`prototype/` is throwaway: take findings from it, don't build on it. App-derived inputs and outputs live in `prototype/local/` (ignored, so absent from a fresh clone).

- Builds queue machine-wide, so type-check first: `swiftc -typecheck prototype/Sources/proto/*.swift`. Then `swift build -c release --package-path prototype`.
- `proto still <scene.json> <out.png> [time]`, `proto clip <scene.json> <out.mp4>`, `proto phone <config.json> <out.png>`. Don't pipe them to `head`: it kills the run before the file is saved, leaving the old image.

## Traps
- Check render colours on saturated patches, not near-white ones: a missing Display P3 to sRGB conversion is invisible on whites.
- Japanese lines: SwiftUI's own breaking splits words. Break with `CFStringTokenizer` and keep single-character particles with the previous word.
