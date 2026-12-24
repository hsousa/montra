# Design

Status: agreed, 2026-12-24. Only a throwaway prototype exists (`prototype/`). Points marked **(test)** are assumptions the first milestones must prove.

## Goal

One tool that takes an app from "it builds" to "its store screenshots are uploaded", for every device and locale, reused by every app instead of rebuilt in each.

First users:
- **Table for Four**: an iPhone, iPad and iPhone Duo game, 11 locales, most screens reachable with launch arguments. The pilot.
- **Snout**: iPhone, iPad and iPhone Duo, 11 locales, light and dark, 29 UI-test scenarios. Its working pipeline is where most of the code comes from.

### In version one
Table for Four from start to finish, in all 11 locales: iOS capture by launch arguments (iPhone, iPad, iPhone Duo with folding), flat device frames, composed marketing images, layout and copy checks, a review sheet, App Store upload.

The Duo is in because Table for Four needs its screenshots; everything else that only Snout needs waits for Snout's move.

### Later, allowed for but not built
Snout's move (the `uitest` driver, landscape), 3D renders, video, a visual editor, macOS and Android capture, Google Play upload.

### Not planned
Writing or translating copy, App Store text metadata, submitting for review. Snout's widget captures, promo videos and social posts stay in Snout until a second app needs them.

## Agent-first

Most runs will be by coding agents, so the command line is the product and a person reads the same output.

- **Every command takes `--json`**: one result object on stdout, progress on stderr.
- **Exit codes are part of the interface**: one each for success, a failed check, bad config, a missing tool or file, and a failed run. They never change meaning.
- **An error names the file, the field and the fix**, never just what went wrong.
- **`compose` writes a layout report** beside the images: each layer's box, line count, text shrink and overlaps, per slide and locale. An agent reads numbers first.
- **Then one cheap image**: a small contact sheet per set, so nobody opens 110 full-size images to find one bad slide.
- **The schema is published**, and `--dry-run` works on everything slow or irreversible.
- **A skill ships with the tool**, versioned with it.

No MCP server: the command line already does the job, and it would be a second interface to keep in step.

## Shape

```
        raw/                 out/                  review/
capture ────▶ compose ────▶ check ────▶ review ────▶ upload
                 ▲
render3d ────────┘ renders/
```

Each stage is a command that reads folders and writes folders. That is the whole interface between them, so any stage can be replaced or run alone.

| Command | Does |
|---|---|
| `montra doctor` | Checks Xcode, simulators, packs and `asc`; says how to fix what is missing |
| `montra capture` | Builds once, then captures devices × locales × appearances |
| `montra compose` | Renders each slide to a PNG at the store's exact size |
| `montra check` | Config, copy and geometry checks; the ones that need no captures also run before `capture` |
| `montra preview` | Re-renders on save, for designing slides |
| `montra review` | Contact sheet of every image by locale, for a person to approve |
| `montra upload` | Shows the plan; uploads only with `--confirm` |
| `montra run` | check → capture → compose → review. Never uploads |
| `montra pose <udid> outer\|inner` | Folds or unfolds an iPhone Duo simulator |
| `montra packs` | Lists, installs and verifies frames and 3D models |

`--locales`, `--devices`, `--screens` and `--sets` narrow any stage.

## In the app's repo

```
screenshots/
  montra.json          app, locales, devices, screens
  sets/<set>.json      the slides for one store slot
  strings/<locale>.json
  templates/<name>.json   optional: reusable layer groups
  assets/                 optional: art, fonts
.montra/                  generated, gitignored
  raw/<locale>/<device>/<appearance>/<screen>.png
  raw/manifest.json
  renders/<locale>/<shot>.png
  out/<locale>/<set>/<NN>-<slide>.png
  out/<locale>/<set>/layout.json
  review/index.html
```

Config is JSON with a published JSON Schema: editors complete it, agents edit it safely, and running the tool on someone's repo doesn't execute their config.

```jsonc
// montra.json
{
  "app": {
    "bundleId": "com.example.app",
    "build": ["scripts/build-for-screenshots.sh"],   // or "path": a built .app
    "product": "build/Products/Debug-iphonesimulator/Example.app"
  },
  "locales": [
    { "id": "en", "store": ["en-US", "en-GB"] },
    { "id": "de", "store": ["de-DE"] }
  ],
  "devices": {
    "iphone":    { "simulator": "iPhone 17 Pro Max", "frame": "iphone-17-pro-max/silver" },
    "duo-inner": { "simulator": "iPhone Duo", "pose": "inner", "frame": "iphone-duo/night-sky-inner" }
  },
  "appearances": ["light"],
  "statusBar": { "time": "9:41" },
  "capture": { "driver": "launch", "arguments": ["-example"], "settle": { "stableFor": 1, "timeout": 15 } },
  "screens": {
    "home":   { "arguments": [] },
    "result": { "arguments": ["-case", "1-4"] }
  }
}
```

- **A device is a capture target, not a model.** The Duo's two screens are two devices sharing a simulator, and an iPad in landscape is another. Nothing downstream needs to know about folding or rotation.
- **`store` lists the store locales an app locale fills**, so one capture can serve `en-US` and `en-GB`.
- **The app owns its build command.** Projects differ too much (XcodeGen, build queues, schemes) for the tool to guess.

## Capture

A scheduler hands jobs (device × locale) to simulators, creating temporary ones when asked for more lanes and deleting only those. The default is conservative; Snout measured about 8 simulators at once as the ceiling on an 18-core Mac.

Drivers do the app-specific part:

- **`launch`**: `simctl launch` with the locale's `-AppleLanguages`/`-AppleLocale` and the screen's arguments, wait until settled, screenshot from the host. No test target needed.
- **`uitest`**: `build-for-testing` once, then `test-without-building` per job. A small Swift package gives tests one call, `capture("name")`. It asks the host to take the screenshot and waits, as Snout already does for the Duo, which gives exact pixels on every device. **(test)** the extra delay across a full run.
- **Later**: `macos` (window capture) and `android` (`adb`). A driver implements `prepare`, `captureJob` and `cleanup`.

**Settled** means the screen has been identical for `stableFor` seconds. A screen that never stops moving sets a fixed `delay` instead. **(test)** on Table for Four's animated scenes.

**Launch driver limits:** `simctl` can't rotate a device, so landscape needs `uitest` in version one.

**The Duo** is folded by Snout's helper, which sends the simulator the same event as Xcode's hinge slider. The result is checked by the live screen's pixel size. It is undocumented and labelled experimental; [AXe](https://github.com/cameroncooke/AXe) is the fallback if an Xcode update breaks it.

**A run fails** when a job produced no images, a screen is missing for one locale, an image has the wrong size, or light and dark are identical. `manifest.json` records the app build, runtime, arguments and time of each image, so later stages can warn about captures from an older build.

Apps whose screens depend on the time of day can set `capture.window`; the run refuses to start outside it.

## Compose

A slide is a **scene**: a list of layers, bottom to top, stored as data. SwiftUI draws it at the store's pixel size without an app window, and the result is written as RGB, because App Store Connect rejects transparency.

```jsonc
// sets/iphone.json — field names are a sketch
{
  "canvas": [1320, 2868],
  "store": { "provider": "app-store", "deviceType": "IPHONE_69" },
  "slides": [
    {
      "id": "hero",
      "background": "#2F706C",
      "layers": [
        { "type": "device", "device": "iphone", "screen": "home", "x": 15, "y": -405, "width": 1289,
          "shadow": { "y": 80, "blur": 120, "color": "#06201E8C" } },
        { "type": "text", "copy": "hero", "x": 100, "y": 2400, "width": 1120, "size": 104, "maxLines": 3 }
      ]
    }
  ]
}
```

- **Layers:** text, image, device, shape, gradient, group and 3D model. Each can take a stroke, shadow, rotation, mask, opacity and blend mode.
- **No built-in look.** The tool must not make two apps look alike: soft glows and blurred shadows, or paper, serif titles, hard ink edges and rotated stamps, are both just layer settings. An app reuses its own look through templates, which are named groups of layers, also data.
- **The limit:** an effect no layer offers, such as a hand-drawn texture or text on a curve, comes in as an image the app supplies, or becomes a new layer type here. There is no custom code or HTML in a scene. In return, agents and a later editor can change a slide without compiling, and every slide can be checked.
- **Drawing is a function of time.** Any number may be keyframes, and a frame depends only on the scene and the time. Still images are time zero. SwiftUI's own animations can't be exported frame by frame, so nothing uses them.
- **Copy** lives only in `strings/<locale>.json`, keyed by set and slide. A missing key is an error, never a silent English fallback.
- **Text is laid out by us with Core Text**, then drawn. That gives balanced lines, fitting, and measured numbers for the report. Type shrinks in steps to a floor so that long locales fit; every shrink is reported, and copy that still doesn't fit fails. Japanese breaks come from the system tokenizer, because SwiftUI and Core Text split inside words.
- **Several sets can share one store slot** (the Duo's outer and inner sets); `store.order` interleaves them and the ten-image limit is checked.

### Checks
The checks read the layout report, so they measure what was actually laid out and work on any design.

- Always on: copy never overlaps a device or leaves the canvas; exact output size; no alpha; copy complete in every locale; store limits.
- Opt-in: Snout's art-direction rules (a device is either inside the canvas or clearly cropped, no more than two similar layouts in a row, allowed backgrounds).

## Packs: frames and 3D models

A pack is a folder with a `pack.json`: id, source URL, licence, credit, checksum, and per variant the image size, screen position and corner mask. Packs are installed once per Mac in `~/Library/Application Support/montra/packs`, shared by every app.

| Install type | For |
|---|---|
| `bundled` | Simple frames drawn for this project, so a fresh clone works. Also the start of Android and Mac support |
| `download` | Files whose licence allows redistribution; the checksum is verified |
| `manual` | Apple's frames: the tool prints where to get them, the person accepts the licence, `montra packs install <file>` verifies and unpacks |

## 3D

After version one. RealityKit renders a device model offscreen, straight from the command line, and a slide uses it as a layer.

What the prototype settled:
- **GLB files load directly.** A small reader turns them into RealityKit meshes; no USDZ conversion.
- **Screen colours are exact** with an unlit material, tone mapping off and `applyPostProcessToneMap: true`. The other value brightens the capture to suit a tone map that isn't running. RealityKit's output is linear Display P3 and must be converted to sRGB, or strong colours come out dull.
- **Lighting is painted.** RealityKit has no area lights, so the studio's softboxes are bright rectangles in the environment map. The camera and lights stay put and the device turns.
- **Soft shadows are averaged** from many hard ones, each lit from another point of a softbox. The same averaging gives smooth edges.
- **Glass can catch a light** at some angles and wash out the bezel, so camera and light presets are chosen together.

A model's pack describes it: which part is the screen, which parts take the finish (the Camera Control's glass too), which animation frame is the folded pose, which parts to hide.

- iPhone 17 Pro by Ranguel is CC BY 4.0: it may be shared with credit, and the tool prints the credit line to publish.
- The Duo model's Sketchfab terms are **unreviewed**. Treat it as `manual` until someone reads them.
- Blender is not part of montra, not even as an optional export: RealityKit's lighting was preferred side by side, and one renderer is less to maintain. Snout keeps its own Blender script until it moves.
- The soft shadow takes most of the render time, so it is the first thing to speed up.

## Upload

Through [`asc`](https://github.com/rorkai/App-Store-Connect-CLI), behind a provider interface so that Google Play can follow. `montra upload` prints what would change; `--confirm` applies it, then lists what the store holds and compares. It never submits for review. Credentials stay in `asc`; montra neither reads nor stores them.

## Choices

| Choice | Why | Rejected |
|---|---|---|
| Our own tool | Nothing found covers Duo capture, custom layouts, 3D and a path to Android | fastlane (Snout already replaced its capture; framing is inflexible); app-store-screenshots (an editor app per project, exports from its UI) |
| Swift: a library with a command line on top | One base for slides, 3D, video and a later Mac editor; system fonts and text layout; no browser to install | JavaScript with Chromium and Blender: works today, but video, 3D and an editor would each be a separate stack |
| Rewrite Snout's compositor, using its rules and tests as the guide | It is about 1,200 lines, tied to HTML | Porting it as is |
| Slides as data | Agents and an editor can change them without compiling, and they can be checked | SwiftUI code per app: needs compiling; HTML templates: need a browser |
| RealityKit for 3D | Seconds rather than more than a minute per image, so video is practical | Hand-written Metal: far more code; Blender only: too slow for video |
| `simctl` and our fold helper | Works today, no extra dependency | AXe: a fallback only |
| JSON config | Safe to run, checked by a schema | A config that is code |

It needs a Mac. iOS capture does anyway.

## Going public

Private until both apps use it, but built as if public: fresh history, no app-specific code, `montra` naming in environment variables. Intended licence: MIT. Before publishing: read the terms of every pack, write the capture package from scratch rather than from fastlane's `SnapshotHelper` (or keep its MIT notice), and add an example app.

## Milestones

1. **Capture.** Config, `doctor`, the `launch` driver, Duo folding. *Done when* Table for Four has 3 screens in English, German and Japanese, on iPhone, iPad and both Duo screens, and a second run gives the same images.
2. **Compose.** Scenes, built-in frames, `manual` packs, templates, layout report, checks, preview, review sheet. *Done when* those captures become finished store images in a design made for the game.
3. **Upload.** *Done when* Table for Four's full set, 11 locales, is in App Store Connect ([its #87](https://github.com/hsousa/table-for-four/issues/87)). This is version one.
4. **Snout's compositor.** *Done when* its slides, rebuilt as scenes, pass a side-by-side review by eye against today's.
5. **Snout's capture.** The `uitest` driver, landscape. *Done when* Snout deletes its own capture and compose code.
6. **3D and video.** *Done when* Snout's current renders are matched by eye and Table for Four has one.

Then, when needed: the editor, macOS, Android, open-sourcing.

## Testing

- Unit tests for config, geometry, text fitting, scheduling (against a fake `simctl`) and store limits; Snout's existing tests are the guide.
- Reference images for the compositor, compared with a small tolerance, because system fonts change with macOS.
- One real-simulator smoke test, run locally.
