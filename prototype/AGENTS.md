Throwaway: take findings from it, don't build on it. App-derived inputs and outputs are in `prototype/local/` (ignored, so absent from a fresh clone).
- Type-check first, it is faster: `swiftc -typecheck prototype/Sources/proto/*.swift`. Then `swift build -c release --package-path prototype`.
- `proto still <scene.json> <out.png> [time]`, `proto clip <scene.json> <out.mp4>`, `proto phone <config.json> <out.png>`. Don't pipe them to `head`: it kills the run before the file is saved, leaving the old image.
