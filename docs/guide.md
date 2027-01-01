# From an app to its store slides

Working with a coding agent? [Get started](../README.md#with-an-agent) in the README is all you need: the skill it installs is the short version of this page. Read on to do it yourself, or to know what your agent can do.

## 1. Install

[The README](../README.md#get-started) says what you need. `brew install hsousa/tap/montra` installs montra, and `brew upgrade montra` updates it.

To work on montra itself, or to use what isn't released yet, build it from source:

```bash
git clone https://github.com/hsousa/montra && cd montra
scripts/install.sh            # builds it into ~/.local/bin
```

To update that one, pull and run it again; `scripts/install.sh --back` returns to the build before. `montra --version` says which commit it is. With both installed, the first in your `PATH` runs: `which -a montra` lists them.

`montra skill --install` writes the skill to `.claude/skills` and `.agents/skills` in your app's repo, for everyone who works on it. With `--global` it goes to those folders in your home folder, for every repo on this Mac. `--into <folder>` writes it to one folder only. One place is enough: where both have it, Claude Code uses the one in your home folder. Without any, `montra check` and `montra doctor` give a hint, except where `CI` is set. Those are copies: `montra check` tells you when an update of montra left one behind, and the same command replaces them. So keep notes about your own app in a skill of their own.

## 2. Start

In your app's repo, once the app is built for the simulator:

```bash
montra init --product build/Build/Products/Debug-iphonesimulator/App.app --build scripts/build.sh
montra doctor                 # says what is missing, and how to fix it
montra run                    # check, capture, compose, review
```

`--product` is where your build leaves the app, and `--build` is the command that makes it. `montra run` prints the path of a page with every slide. You now have one screen on one slide:

| File | Holds |
|---|---|
| `screenshots/montra.json` | the app, languages, devices and screens |
| `screenshots/sets/iphone.json` | the slides for one place in the store |
| `screenshots/strings/en.json` | their copy |

Commit those. `.montra/` is generated and ignored by git.

montra reinstalls the app for every launch, which erases its data in that simulator. It refuses when the app was already there. Best is a simulator of its own: create one in Xcode and name it in `devices`, or pass `--simulator iphone=<udid>`. To save typing it, put `{ "simulators": { "iphone": ["<udid>"] } }` in `screenshots/montra.local.json`, which git ignores: each worktree can then have its own.

Editors complete the fields, from the `$schema` address in each file. `montra schema config`, `montra schema set` and `montra schema text` print them.

## 3. Add screens

A screen is reached by launch arguments:

```jsonc
"screens": {
  "home": {},
  "result": { "arguments": ["-open", "result/4"] }
}
```

In the app, `UserDefaults.standard.string(forKey: "open")` reads that argument.

If the app has a URL scheme, a screen can be a URL instead. Screens with the same arguments are then opened one after another in the running app, which is faster:

```jsonc
"settings": { "url": "myapp://settings" }
```

The app must show that screen whatever it showed before: close sheets, and go there without an animation if you can.

When it takes more than that, add the steps. Elements are named by their `accessibilityIdentifier`, so they work in every language:

```jsonc
"rename": {
  "arguments": ["-open", "result/4"],
  "steps": [
    { "tap": "whats-new.close", "optional": true },  // only if it shows up
    { "tap": "rename" },
    { "type": "Lisbon" },
    { "waitFor": "rename.save" }
  ]
}
```

`tap`, `choose`, `type`, `scrollTo` and `waitFor` are all there is. montra has a UI test of its own that follows them: your project needs no test target and no package. It is built the first time a screen needs it, which takes seconds.

`scrollTo` leaves the element at the bottom of the screen after scrolling down, and at the top after scrolling up, clear of the bars. One that shows already stays where it is.

`choose` takes an item of an open menu by its place, because iOS drops the identifiers of many items:

```jsonc
"steps": [
  { "tap": "log" },                  // a Menu, or a Picker that opens as one
  { "choose": 3 },                   // the third item from the top; titles and lines don't count
  { "choose": 1 },                   // the third opened another menu: the first item of that one
  { "tap": "plant", "press": 1 },    // seconds: a long press opens a context menu
  { "choose": 2 }
]
```

A menu that opens upward shows its items from the bottom up. If it does so on some devices only, give it `.menuOrder(.fixed)` in the app. An item that isn't in a `Section` or in another menu keeps its `accessibilityIdentifier`, so `tap` can name it instead.

A slide can show one element of a screen, wherever it is in each language. Name it under `parts`, and write `"part": "visits"` on the layer instead of a `crop`:

```jsonc
"visits": {
  "steps": [{ "scrollTo": "today.visits" }],
  "parts": { "visits": "today.visits" }
}
```

All of it has to be on the screen, so scroll to it first. The part is the element's accessibility frame: in SwiftUI, put `.accessibilityElement(children: .contain)` and then the identifier on the card, after its padding, because a combined element is only as big as its text.

For what steps can't do, such as a loop or a decision, a UI test of your app can take the image. Add this package to its target, with the `MontraTesting` library, and have your build command run `xcodebuild build-for-testing`. Releases are tagged with their version, so the package can be pinned to the montra you use:

```swift
import MontraTesting

func testEmptyList() {
    let app = XCUIApplication()
    app.prepareForCapture()   // language, clock, arguments and orientation
    app.launch()
    while app.buttons["delete"].firstMatch.exists { app.buttons["delete"].firstMatch.tap() }
    capture("empty")          // waits until the image is taken
}
```

```jsonc
"empty": { "test": "AppUITests/ScreenshotTests/testEmptyList" }
```

It names parts with `capture("today", parts: ["visits": element])`. Without montra those calls do nothing, so the test runs with your others.

For your widgets, describe a Home Screen, in order from the top left:

```jsonc
"widgets": {
  "home": {
    "items": [
      { "widget": "Week", "size": "medium" },   // the widget's kind in your code
      { "widget": "Next", "size": "small" },
      { "app": "app" },                          // your app; others by bundle id
      { "app": "com.apple.mobilecal" }
    ],
    "dock": ["com.apple.mobilesafari", "com.apple.MobileSMS"],
    "wallpaper": "screenshots/assets/wallpaper.jpg",
    "arguments": ["-demo", "YES"]
  }
}
```

montra launches the app once with `arguments`: there it has to save the data its widgets read, and call `WidgetCenter.shared.reloadAllTimelines()`. It does all this on a new simulator, which it deletes afterwards, so yours keep their Home Screen. A device that needs another arrangement gets a screen of its own. In `wallpaper`, `{appearance}`, `{locale}` and `{device}` are filled in.

To show a widget **by itself**, without its label or the wallpaper, give it a `name` in `items` (`{ "widget": "Next", "size": "small", "name": "next" }`) and use that as the `part` of a layer or an export. Two widgets of one kind get two names. One that isn't entirely on the page is an error.

A widget that people can edit shows its defaults. `settings` gives it other values, by the names of the parameters in its `WidgetConfigurationIntent`, so that two of one kind can show different things:

```jsonc
{ "widget": "Trip", "size": "small", "name": "lisbon", "settings": { "trip": "lisbon", "style": "map", "days": 3 } },
{ "widget": "Trip", "size": "small", "name": "porto", "settings": { "trip": "porto" } }
```

A value is text, a number, `true` or `false`, the raw value of an enum's case, or the `id` of one of your app's records (an `AppEntity`), which should be the same in every run. A name, value or record that the widget doesn't know is an error. It works for this app's widgets with an `AppIntentConfiguration`.

montra waits until every widget has drawn its content, on its glass. One that still shows a placeholder or a plain background at the end of the screen's `settle.timeout` (90 seconds for a Home Screen) is an error with its name.

What montra can't capture can be a PNG you made another way. `{locale}`, `{device}` and `{appearance}` in its path are filled in:

```jsonc
"watch": { "file": "captures/{locale}/watch-{device}-{appearance}.png" }
```

`montra capture` takes only the screens your slides show, on the devices and in the appearances they use. Name a screen that isn't on a slide yet with `--screens`, or pass `--all`.

### Recordings

A screen with `record` is a video instead of an image. Its `steps` lead there, then those in `record` are taken while montra records, with the app's sound:

```jsonc
"adding": {
  "arguments": ["-open", "trips"],
  "steps": [{ "tap": "lisbon" }],               // not in the video
  "record": [
    { "tap": "add" },
    { "waitFor": "form" },
    { "wait": 1.5 },                            // seconds to stay here
    { "swipe": "up", "on": "form" },            // the way the finger moves; "on" can be left out
    { "drag": "ticket", "to": "day-2" },        // from the middle of one element to the middle of another
    { "drag": "day-2", "to": "day-1", "press": 0.5 } // the same, after a long press
  ],
  "locales": ["en"], "devices": ["iphone"], "appearances": ["light"]
}
```

Recording takes long, so it lists its own languages, devices and appearances. Left out, that is the first language, the first appearance, and the device if there is only one.

A [video](#videos) shows it, or an export writes it for a website or another tool:

```jsonc
"exports": {
  "clip": { "to": "website/adding.mp4", "poster": "website/adding.png", "screens": ["adding"], "taps": true, "sound": true }
}
```

For a clip with **nothing behind it**, put the recording in a `frame`, on a 3D `model` (with its `width`) or give it a `radius`, as for [images](#6-use-the-captures-elsewhere), and end `to` in one of these:

| `to` | Plays in | |
|---|---|---|
| `.webm` | Chrome, Firefox, Remotion | small; needs `brew install ffmpeg` |
| `.mov` with `"codec": "hevc"` | Safari | small |
| `.mov` | Remotion, video editors | ProRes, very large: about 60 MB a second. Keep it out of git |

```jsonc
"exports": {
  "chrome": { "to": "website/adding.webm", "poster": "website/adding.png", "screens": ["adding"], "frame": "own" },
  "safari": { "to": "website/adding.mov", "screens": ["adding"], "frame": "own", "codec": "hevc" }
}
```

```html
<video autoplay loop muted playsinline poster="adding.png">
  <source src="adding.mov" type='video/quicktime; codecs="hvc1"'>
  <source src="adding.webm" type="video/webm">
</video>
```

In Remotion use the `.webm`: `<Video src={staticFile("adding.webm")} />` from `@remotion/media`, or `<OffthreadVideo transparent … />`. A clip on a 3D device takes minutes to draw.

**A 3D device can move in its clip.** Name a motion, as a layer of a video does:

```jsonc
"exports": {
  "spin":  { "to": "website/spin.webm", "screens": ["adding"], "model": "iphone-17-pro", "width": 600, "motion": { "name": "spin", "repeat": true } },
  "enter": { "to": "website/enter.webm", "screens": ["adding"], "model": "iphone-17-pro", "width": 600, "motion": "swoop", "canvas": [1080, 1920] }
}
```

- `canvas` is the size of the clip, in even pixels. The motion's `x` and `y` are shares of it, and the device ends in its middle. What goes past its edge is cut off.
- Without a `canvas` the clip is just large enough for every frame. That is for motions that turn, grow or fade in place; one with `x` or `y` needs a canvas.
- `width` is then that of the device facing the camera, so it keeps its size as it turns.
- A motion's `duration`, `direction`, `repeat`, `delay` and `settings` can be changed, and a list of motions adds up. It has to fit in the recording.
- For a clip that repeats without a jump, let the recording last a whole number of rounds. `montra check` says when it doesn't.
- `poster` is still the first frame, so it is empty when the device comes in from outside.

- **Waits are cut.** Looking for the next element takes a second or two, so wherever the picture is still and nothing can be heard, half a second is left, or as long as a `wait` there says. What changes too faintly to see counts as still. An app that never stops moving isn't cut: that would show.
- **A drag moves like a hand**: in a slight curve, slower towards its end, and it stays over the target for half a second before it lets go. `"duration": 1.2` sets the seconds on the way; left out, it goes by the length. Both elements have to be on the screen.
- **What needs a long press first** takes `"press": 0.5`, the seconds the finger rests before it moves: a list being reordered (`.onMove`), system drag and drop (`.draggable`, `.onDrag`), or a long-press gesture of your own. Left out, it is 0.15, and such a drag scrolls the page or does nothing, without an error. Don't make it much longer: from about 0.7 seconds an element's context menu opens.
- **Record a Release build** if a drag or an animation looks choppy: a Debug build can skip most frames of a busy screen. So can a Mac that is busy with something else.
- **`taps`** draws a dot where the app is tapped, and one that follows a drag. Swipes get none. **`sound`** puts the sound in the file. Both can be changed without recording again.
- **Sound** is what the app plays with `AVAudioEngine`. `AVAudioPlayer` and system sounds aren't recorded; `montra export` says when there is none.
- **A tap or a drag that something covers stops the run**, as does a drag to something covered, instead of recording the wrong thing.
- **A recording is kept** until its steps, its settings or the simulator's model change, since no two are the same. For a new one: `montra capture --screens adding --retake`.

The review page plays the recordings, and `.montra/review/recording-….png` has a few frames of each.

**Every run should give the same images.** montra waits for the screen to hold still, turns on Reduce Motion and fixes the status bar. The rest is up to the app: use fixed sample data, and set `"clock": "2026-05-15T14:10"` if a screen shows the date.

## 4. More languages, devices and looks

```jsonc
"locales": [{ "id": "en", "store": ["en-US", "en-GB"] }, { "id": "de", "store": ["de-DE"] }],
"devices": {
  "iphone":    { "simulator": "iPhone 17 Pro Max" },
  "ipad":      { "simulator": "iPad Pro 13-inch (M5)", "orientation": "portrait" },
  "duo-outer": { "simulator": "iPhone Duo", "pose": "outer" },
  "duo-inner": { "simulator": "iPhone Duo", "pose": "inner" }
},
"appearances": ["light", "dark"]
```

With many languages, let several simulators share a device's: `montra run --simulator iphone=<udid> --simulator iphone=<udid> --parallel 2`. Each takes several GB of memory.

Each language needs a `strings/<locale>.json`; `montra check` lists every text that is missing. `montra schema config` prints all the fields.

Try one language first, `montra run --locales en`, and look at its page before taking the rest: the first run of many languages can take hours.

- **Stopped halfway?** The same command with `--cached --skip-build` goes on from there. `--cached` reuses captures whatever build they come from, so leave it out once the app changed. When the store has them all, a new checkout needs no built app.
- **A capture failed?** The other images are kept, and montra prints the options that take only the rest. Then `montra compose`, `montra export` and `montra review` finish the job.
- **An app that saves nothing** between launches, or nothing that shows, can skip the reinstall with `"capture": { "freshInstall": false }`: a second or two less for each launch. Don't use it if the app has tips, badges or an intro that show once: they would depend on which screens were captured before.
- **A launch screen or empty widgets in a picture?** On a busy Mac they can hold still long enough to look finished. Give the app more time, for all screens or in one screen's own `settle`: `"capture": { "settle": { "after": 5, "timeout": 40 } }`.
- **Short on memory?** `--parallel 1` runs one simulator at a time. Home Screens make one each.

## 5. Design the slides

`montra preview` redraws on every save, on a page that reloads itself. Click a piece of a capture there to change its crop.

A slide is a list of layers, bottom to top: `text`, `capture` (a screen or part of one), `device` (a screen in a frame), `model` (a screen on a 3D device), `image`, `shape` and `group`. Positions are pixels. `montra schema set` prints every field, and [`Example/screenshots`](../Example/screenshots) is a complete app to copy from.

- **Frames.** montra brings a set, by name: `montra frames list`. `simple` is one it draws for any size. For another, put a PNG that is transparent around the device and where the screen goes in `screenshots/frames/`, and use its file name without `.png`. It travels with your repo. `montra frames add <file or folder>` keeps one on your Mac instead, for all your apps. A website that puts its own screen behind an empty frame gets it with `montra frames export <name> --to <folder>`. A device layer's `width` is the device's own: the empty margin of the PNG is cut off.
- **3D devices.** `{ "type": "model", "model": "iphone-17-pro", "finish": "sage", "screen": "today", "turn": 24, "tilt": 6, "width": 980 }` draws the screen on a device seen from an angle, with a soft shadow on the ground when `tilt` is above 0 (`ground` sets how strong). `fill` gives it a colour of your own. `montra models list` shows the models and their finishes, and **the credit you have to show** where you publish the pictures. A folding phone opens or closes to suit the capture. `montra models add <file.glb>` adds one to this Mac, with its description beside it.
  For another model, put `<name>.glb` and `<name>.json` in `screenshots/models/`. The `.json` says which material is the screen (`poses`), which take the finish's colour (`materials`, with a `role`), and what to leave out (`hide`); copy one from [`models`](../models).
- **A language that doesn't fit.** A text shrinks a little by itself, and a warning says so. `"tighten": 0.95` on a layer or style also lets it shrink that much to save a line, and `1` never does and stops the hint. Give the layer a `locales` entry to change its size, place or crop for one language.
- **Line breaks.** montra prefers to break after punctuation and around the `**lead**`. To choose one yourself, write `\n` in the copy.
- **Large files.** Photos, footage and hand-edited images over about 1 MB belong in [Git LFS](https://git-lfs.com), or every clone gets every version of them. Install it (`brew install git-lfs`), then in your repo:

  ```bash
  git lfs install                                # once per Mac
  git lfs track "screenshots/assets/large/**"    # adds the line below to .gitattributes
  git add .gitattributes
  ```

  ```
  screenshots/assets/large/** filter=lfs diff=lfs merge=lfs -text
  ```

  Put the files in `screenshots/assets/large/` and commit as usual; slides name them like any other, `"src": "assets/large/beach.jpg"`. `montra check` warns about a large file outside LFS, and names one a slide uses that isn't downloaded yet: `git lfs pull` gets it. A file that was already committed stays in the old history when you move it. On CI, every download counts towards GitHub's LFS quota, so fetch them (`lfs: true` in `actions/checkout`) only in jobs that make slides.
- **Rules.** `"rules": { "edge": 40, "bleed": { "bottom": 150, "left": 40, "right": 40 }, "copyGap": 30 }` in a set keeps devices clear of the edges and copy clear of pictures. `"exempt": true` on a layer takes it out of them.
- **An icon beside a word**, centred together whatever the word's length in each language: `{ "type": "group", "x": 80, "y": 200, "width": 1160, "height": 160, "row": 24, "align": "center", "layers": [ … ] }` puts the layers inside side by side, 24 pixels apart, each in the middle of the group's height. A text takes only the width of its words there; its own `width` is the most it may take. `x` and `y` move a layer from its place in the row, so leave them out, also in a style it uses. A row that is wider than its group fails the check. Without a `height`, the group is as high as its highest layer.
- **A headline, its subtitle and a picture that stay together**, however many lines each language needs: a group with a `stack` puts its layers one below the other, each starting where the one above really ends.

  ```jsonc
  { "type": "group", "x": 100, "y": 170, "width": 1120, "height": 1400, "stack": 90, "align": "center", "anchor": "middle",
    "layers": [
      { "type": "text", "copy": "headline", "size": 120, "color": "#FFFFFF" },
      { "type": "text", "copy": "subtitle", "size": 60, "color": "#E9F5E1", "gap": 24 },   // 24 under the headline, not 90
      { "type": "image", "src": "assets/leaf.svg", "width": 500 } ] }                      // follows the subtitle
  ```

  A `gap` is the space above that layer. A layer without a `width` is as wide as the group, and a text without an `align` takes the group's. `anchor` says where the stack goes in the group's height: `top`, `middle` or `bottom`. Without a `height`, the group is as high as what is in it, so it can go in another stack or a row; `y` then places the part that `anchor` says. A stack that is higher than its group fails the check, with by how much. `x` and `y` move one layer and not the others, so leave them out, also in a style it uses; `rotate` and `scale` don't change the room it takes. A stack doesn't cut what reaches outside, unless it has `"clip": true`.
- **Strokes and shadows.** A `stroke` goes around the layer, outside its size; `"position": "center"` puts it on the edge, as for a ring on a given radius, and `"inside"` within the size. A shape can have a stroke alone. A group cuts what is inside to its size, shadows too, unless it has `"clip": false`, a `stack` or no `height`.
- **Coming from HTML.** A `shadow.blur` is twice the blur of a CSS `drop-shadow`, and a CSS `border` is a stroke with `"position": "inside"`. Japanese comes out about 8% narrower than in a browser at the same size. Text sits where Chrome puts `font-family: system-ui` with the same `line-height`. The SF Pro fonts downloaded from Apple sit higher there, by 2% of the size: 3 px at 152, 5 px at 208. If the page used one of those, or a fallback, take the difference off `y`.

- **Other copy for the same slides**, as an A/B test needs: a set with only `{ "extends": "iphone" }`, and under its name in the strings only the texts that differ. It isn't uploaded; use the files in `.montra/out`.
- **Symbols.** `{ "type": "symbol", "symbol": "heart.fill", "color": "#FF375F", "width": 120 }` draws an SF Symbol.
- **Your own rules.** `"check": ["scripts/check-copy.sh"]` in `montra.json` is run by `montra check`. When it fails, each line it prints is a problem.
- **Header and search images.** A set with `"store": { "provider": "app-store", "placement": "header" }`, a `canvas` of `[3840, 1646]` and one slide is the image across the top of the app's page. `"placement": "search"` with `[3840, 2560]` is the one in search results. `montra upload` sends them with the rest. Either can be [a video](#videos) instead.
- **Other sizes.** A set's `canvas` can be any size, such as for social images. One without `store` is never uploaded, unless a [Custom Product Page](#custom-product-pages) names it.

### Videos

Give every slide of a set a `duration`, and it comes out as one video instead of images:

```jsonc
{
  "canvas": [1080, 1920], "device": "iphone",
  "locales": ["en", "de"],                      // needed: each takes minutes to draw
  "music": { "src": "assets/tune.m4a", "volume": 0.5 },
  "slides": [
    { "id": "open", "duration": 3, "background": "#1F5C3C", "layers": [
      { "type": "model", "model": "iphone-17-pro", "screen": "home", "x": 200, "width": 680, "tilt": 6,
        "y": [[0, 2000], [1.2, 470, "easeOut"]], "turn": [[0, -70], [1.2, 18, "easeOut"]] } ] },
    { "id": "add", "duration": 6, "fade": 0.5, "background": "#2D7A6B", "layers": [
      { "type": "device", "screen": "adding", "x": 200, "y": 470, "width": 680, "volume": 0.9, "taps": true },
      { "type": "text", "x": 80, "y": 110, "width": 920, "size": 84, "color": "#FFFFFF", "start": 0.5, "end": 5.5, "fade": 0.3 } ] }
  ]
}
```

`montra compose`, `run` and `preview` draw a few frames of it. Once those look right, `montra video` draws the whole, into `.montra/out/<locale>/<set>/<set>.mp4`. [`Example/screenshots/sets/video.json`](../Example/screenshots/sets/video.json) is a complete one.

- **Slides** cut from one to the next, or the next one appears over `fade` seconds. The two overlap meanwhile, so the video above lasts 8.5 seconds. Every time on a slide counts from when it first shows.
- **Movement.** Instead of a number, write keyframes: `[[0, 2000], [1.2, 470, "easeOut"]]` is 2000 at the start and 470 after 1.2 seconds. The third part is how it gets there: `linear`, `easeIn`, `easeOut` or `easeInOut`. It works for `x`, `y`, `width`, `height`, `rotate`, `scale`, `opacity`, `radius`, `turn`, `tilt`, `ground` and `volume`. A layer may come from outside the slide.
- **Motions.** To move several layers in the same way, or the same way in several apps, put the keyframes in a file and name it: `"motion": "swoop"`. See below.
- **3D devices.** `turn` goes around, `tilt` looks from above or below, `rotate` leans, and they can move together. `width` is the device's when it faces you, so that it keeps its size as it turns.
- **Captions.** `start` and `end` say when a layer shows, and `fade` how long it takes to come and go. `montra compose` warns about copy that is gone too soon.
- **Recordings.** `from` skips its first seconds, `volume` lets its sound be heard, `taps` draws the dots. Record it in every language of the set. One that is too short stays on its last frame, and a warning says so.
- **Music** is one file, with `volume`, `from`, `fadeIn` and `fadeOut`. It isn't repeated when it is too short. Use one you may publish.
- **Which frames to look at**: `"stills": [0.5, 2]` on a slide, in seconds. Without it, three.

**A motion** is a file in `screenshots/motions/` that says how a layer comes to its place. This is [`swoop.json`](../Example/screenshots/motions/swoop.json), which brings a phone up from below as it turns:

```jsonc
{
  "duration": 1.2,
  "direction": "up",
  "keys": {
    "y": [[0, 0.8], [1, 0, "easeOut"]],       // from 0.8 of the canvas's height below
    "turn": [[0, -88], [1, 0, "easeOut"]]     // and 88 degrees further round
  }
}
```

- Times go from 0 to 1, the whole `duration`. Values are on top of the layer's own: `x` and `y` in shares of the canvas, `rotate`, `turn` and `tilt` in degrees, and `scale` and `opacity` as times the layer's. Each ends at 0, or 1 for the last two, so the layer ends up where the slide puts it. That is why one file fits every layer and canvas.
- `"repeat": 3` plays it three times, and `true` for as long as the layer shows. For a phone that floats: `"y": [[0, 0], [0.5, -0.01, "easeInOut"], [1, 0, "easeInOut"]]`.
- It starts when the layer does. A layer can change its settings: `"motion": { "name": "swoop", "duration": 0.8, "direction": "left" }`. From the left and from the right are mirror images.
- `"delay": 0.3` waits after the layer shows, and `"leave": true` plays it backwards, done when the layer goes. A layer can have several, as a list: `["swoop", { "name": "swoop", "leave": true }]`.
- **To go away and come back**, say with `play` how many seconds into its motion the layer is, at seconds of the slide:

  ```jsonc
  "motion": { "name": "swoop", "play": [[3, 1.2], [4, 0], [8, 0], [9.2, 1.2]] }
  ```

  `swoop` takes 1.2 seconds. So the phone is in place until 3 s, has gone the way it came at 4 s, stays away, and is back at 9.2 s. Add as many as you like; start with `[0, 0], [1.2, 1.2]` to have it come in first. The less time between two, the faster.
- **Several layers on one timeline**: put `"play"` on the slide, and `"play": true` on the motions that follow it. `delay` and `duration` still work, so `{ "name": "swoop", "delay": 0.4, "play": true }` comes 0.4 seconds after the others, and leaves before them. `play` then has to get to 1.6, the end of the last one.
- On a group, `"motion": { "name": "swoop", "each": 0.1 }` moves the layers inside one after another, 0.1 seconds apart.
- `montra schema motion` lists every field. To perfect one, edit the file while `montra preview` runs, with `stills` at the moments that matter, then `montra video`.

**For an effect of your own**, write a formula instead of keyframes, and settings that a layer can change. This moves the layers of a group around the middle of the canvas:

```jsonc
{
  "duration": 6,
  "settings": { "turns": 1, "across": 0.3, "down": 0.2 },
  "let": { "angle": "tau * (i / n + turns * easeInOut(t))" },
  "keys": {
    "x": "0.5 + across * cos(angle) - x",     // where it should be, less where it is
    "y": "0.5 + down * sin(angle) - y"
  }
}
```

A layer uses it with `"motion": { "name": "orbit", "each": 0, "settings": { "turns": 2 } }`. Formulas know `t`, the share of the duration from 0 to 1; `seconds`; `now`, the second of the slide, which goes on when `play` stops the others or turns them back; `x` and `y`, the layer's centre in shares of the canvas (`y` needs a layer with a `height`, such as a group); and `i` of `n`, which layer of the group it is, from 0. `let` gives names to steps. `montra schema motion` lists the functions, with the formulas of the easings. They are only arithmetic, so a file from somebody else can't do anything but move a layer.

- **Settings that several motions share** go on the slide, once: `{ "id": "one", "duration": 6, "settings": { "across": 0.4 }, … }` is for every motion on it that has a setting of that name. A layer's own wins. `montra check` finds one that no motion has.
- **A setting can be worked out**: `"across": "1200 / 1080"`, `"from": "tau / 3"`. Only from numbers, `pi`, `tau` and the functions.
- **Say what a setting does** for whoever gets the file: `"turns": { "default": 1, "about": "Times around, clockwise." }` instead of `"turns": 1`. `montra motions list` shows it.

**To share one**, copy the file to the other app's `screenshots/motions/`: it needs no change. `montra motions add <file or folder>` keeps it on your Mac instead, for all your apps, but then it doesn't travel with a repo. `montra motions list` shows the ones you can use. Of the same name the app's own is used, then the one on your Mac. montra brings none, so that apps don't look alike. **To offer one to everybody**, move the file to a `motions/` folder in montra's own repo, with an `about` that says what it looks like.

**App previews** are videos in the App Store, before the screenshots. Give a video set a `store` like that of screenshots:

```jsonc
"canvas": [886, 1920],   // iPhones and the Duo; 1200 x 1600 for the 11 and 13-inch iPads. Or either on its side
"store": { "provider": "app-store", "deviceType": "IPHONE_69", "poster": 6.5 }
```

- It lasts 15 to 30 seconds, at 30 frames a second. There can be three for each device size and language; when several sets share a size, each says its place, such as `"order": [2]`.
- `poster` is the second whose frame people see until it plays, 5 if you leave it out. The store doesn't let it change once approved, so another one sends the video again.
- Apple wants only what is in the app: use a `capture` layer 886 wide, not a device around it. Captions and tap dots are fine. Previews start muted, so say what matters in the captions.

**Header and search videos** go where the [header and search images](#5-design-the-slides) would, and each place holds one or the other. Give a video set one of these:

```json
"canvas": [3840, 1646],
"store": { "provider": "app-store", "placement": "header", "poster": 0 }
```
```json
"canvas": [3840, 2560],
"store": { "provider": "app-store", "placement": "search", "poster": 0 }
```

- 5 to 30 seconds, `rate` 30 or 60. `montra check` says what the store wouldn't take.
- They play muted, so montra writes them without sound.
- `poster` is the second whose frame people see until it plays, 5 if you leave it out, which is often in the middle of an animation.
- One without text that is the same in every language is drawn once, and sent once.

## 6. Use the captures elsewhere

For a website or a press kit, have montra write plain files. `montra run` keeps them up to date, and `montra export` writes them again:

```jsonc
"exports": {
  "website": { "to": "website/shots/{locale}/{screen}-{appearance}.png", "screens": ["home"], "devices": ["iphone"], "frame": "own" },
  "card":    { "to": "website/cards/{locale}/visits.png", "screens": ["today"], "devices": ["iphone"], "appearances": ["light"], "part": "visits", "radius": 72 },
  "hero":    { "to": "website/hero/{locale}{-dark}.png", "screens": ["home"], "devices": ["iphone"], "model": "iphone-17-pro", "finish": "sage", "turn": 27, "tilt": 7, "width": 1100 }
}
```

Without `frame` or `part` it is the bare capture. `own` is the frame set on the device. `model` puts it on a 3D device with a transparent background; `finish`, `turn`, `tilt` and `ground` mean what they do on a slide, and `width` is the device's without its shadow.

A `part` is cut exactly at its element. If a tab bar or another bar covers some of it, you get a warning: scroll it clear first. Three more fields help it look right on a page of yours:

```jsonc
"card":   { …, "part": "visits", "radius": 72, "corners": "continuous" },
"chart":  { …, "part": "chart", "margin": { "top": 24, "left": 40, "bottom": 40, "right": 40 }, "radius": 60 },
"widget": { …, "screens": ["widgets"], "part": "next", "radius": "own" }
```

- `"corners": "continuous"` is the shape iOS and SwiftUI give round corners. With the element's own radius (its points times the pixels in a point: 24 on a 3x iPhone is 72) nothing of what is behind it shows, on any background. Without it corners are parts of a circle, which leaves a sliver. Layers with a `radius` can have it too.
- `margin` keeps some of the page around the part, for one that sits flat on it. It is one number or one for each side, in the capture's pixels, and has to be on the capture. `radius` rounds the larger box.
- `"radius": "own"` is for a widget of a Home Screen: the corners iOS gives it, which are different on each device.

## 7. Upload

Install [`asc`](https://github.com/rorkai/App-Store-Connect-CLI) and sign in with it; montra never sees your credentials. Add the app's Apple ID as `app.appStoreId`.

```bash
montra upload --version 1.2            # only shows the plan
montra upload --version 1.2 --confirm  # changes the store page
montra publish ~/Desktop/slides-1.2    # writes the slides as plain files
```

Each place in the store ends up with exactly your slides, so anything else there is deleted; the plan names it. (A header or search image, or a preview, that is replaced stays in the app's Asset Library, and so does a video.) Run the plan again a few minutes after an upload: a stray image can show up late. montra never submits for review.

**App previews, and header and search videos,** need `ffprobe` (`brew install ffmpeg`), and to have been drawn with `montra video`. The store takes 10 to 15 minutes, sometimes hours, to process one, and montra puts it on the page only then. It waits half an hour. If that isn't enough it says so: run the same command again later, and it carries on without sending them again. A video that is the same in several languages is sent once, and drawing one again doesn't send it again unless something in it changed. The store can't swap an image for a video, or back, so montra takes the old one off first; the plan says where.

<a id="custom-product-pages"></a>**Custom Product Pages** get their images from `pages` in `montra.json`:

```jsonc
"pages": [
  {
    "name": "Vet visits",                      // as in App Store Connect
    "slides": ["vet-visit", "export", "today"], // slides of the version, in this page's order
    "header": "header",                         // a set
    "search": "pages/visits"                    // one slide of a set
  }
]
```

- `slides` are ids, and every set with a `deviceType` counts: iPhone, iPad and Duo each show those they have. They are the screenshots of the version in `--version`, already in the store, so nothing is sent again.
- `header` and `search` name a set with one slide, a video set, or `set/slide`. Such a set needs no `store`; with one, it goes on the version's own page too. A video's poster is the `poster` in that `store`, or else second 5.
- What you leave out stays as it is on the page, and so do device sizes and languages montra has nothing for.
- **An approved page can't be changed, so it gets a new version**, only when something differs, and the plan says so. The approved one stays in the store until you submit the new one. A page in review is left alone, with a warning.
- Plain `montra upload` includes the pages. `--only pages` sends just them, also for a version on sale, which isn't changed.

montra doesn't create pages or add languages, keywords and promotional text to them, and never submits them.

<a id="listing-texts"></a>**The App Store listing's texts** (its metadata) can go the same way: name, subtitle, description, keywords, promotional text, What's New, addresses and copyright. Write one JSON per language in `store/app-store/`:

```jsonc
// default.json: what every language shares, and the copyright
{ "supportUrl": "https://example.com/help", "copyright": "2026 Example Ltd" }
// en.json: an app locale, for all the store languages it fills
{ "name": "Sprout: Plant Care", "whatsNew": "- Pick the color of each plant" }
// en-GB.json: a store language, only where it differs
{ "whatsNew": "- Pick the colour of each plant" }
```

`montra schema text` lists the fields, and `montra text import fastlane/metadata` writes these files from fastlane's. While there is no `store/app-store/`, `montra check` gives a hint that it could be there; if your texts are kept elsewhere, an empty folder (with a `.gitkeep`) ends that. An app can keep only these texts in montra, with no sets: `montra check` then checks them alone. It finds texts that are missing or too long, and keywords that waste some of their 100 characters: a term twice, a space beside a comma, an empty term, or, as a warning, one that the name or subtitle in that language has already, since the store searches those too. Words you never want there, such as other apps' names, go in `montra.json` as `"avoidKeywords": ["otherapp"]`. `montra upload` shows the lines that would change, together with the images; `--only text`, `--only images` (header and search videos too), `--only previews`, `--only pages` or `--only whatsNew,promotionalText` sends less. A field you don't write is left alone in the store, and nothing is ever cleared. The version must exist there. A language in a locale's `store` list that the app or the version lacks is added, and the plan says so first: it needs a `name`, and it is added only when something is sent to it, so `--locales` and `--only` leave it out. montra never removes a language. One that has texts here and no slides needs each set to list the languages it is made in, such as `"locales": ["en", "de"]`: without the list a set is made in all of them. Once a version is on sale, only `--only promotionalText` can change it (`--only pages` changes the pages, not the version), and people see that right away.

montra doesn't keep what you shipped: its store is a cache. For an archive or a press kit, `montra publish <folder>` writes the finished slides as `<locale>/<set>/<slide>.png`, and videos as `<set>.mp4`, to a new or empty folder, which is yours to store. `--sets` and `--locales` pick some of them. It refuses slides that failed a check or are older than what they are made from.
