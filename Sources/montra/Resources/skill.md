---
name: montra
description: Makes an app's App Store page with the montra command line, both the screenshots and the listing's texts. Use for App Store listing or metadata work - name, subtitle, keywords, description, promotional text, What's New, ASO, localization - to write, translate, check, compare with App Store Connect or upload them. Use also to capture an app's screens in every language and device, design or change store screenshots, app previews and short videos, and upload those.
---

<!-- Copied in by `montra skill`, which replaces this file. Keep what is the app's own in another skill. -->

# montra

Makes an app's App Store page from files in its repo, checks it and uploads it:
- **Screenshots and videos**, in `screenshots/`: captures the app's screens in simulators and composes slides from them.
- **The listing's texts** (metadata), in `store/app-store/`: name, subtitle, keywords, description, promotional text, What's New, addresses. See [The App Store listing's texts](#the-app-store-listings-texts); they need no captures or slides.

Everything generated is in `.montra/`, which git ignores.

## Rules
- `montra upload` without `--confirm` only reads. **Never pass `--confirm` unless the person asked for that upload**: it replaces the images and texts on the app's store page.
- The slides' copy lives only in `screenshots/strings/<locale>.json`, and the listing's texts only in `store/app-store/`. A missing text is an error. Don't invent translations silently: say which ones you wrote.
- After `compose`, look at `.montra/review/<set>.png`. The checks measure the layout, not whether a slide looks right.
- Use a simulator kept for captures: `--simulator <device>=<udid>`. montra refuses to erase an app that was already installed; `--replace-app` allows it, so check whose app it is first. `screenshots/montra.local.json` (`{ "simulators": { "iphone": ["<udid>"] } }`) sets it for this checkout. Give each checkout or worktree simulators of its own: two runs on one simulator erase each other's app.

## Starting in a repo
When there is no `screenshots/montra.json` yet (for the listing's texts alone, step 2 is enough, with `--bundle-id` when the app isn't built; then set `app.appStoreId`):
1. Have a command that builds the app for the simulator and leaves the `.app` inside the repo, in a folder git ignores: `xcodebuild build -scheme <scheme> -destination 'generic/platform=iOS Simulator' -derivedDataPath build`, for example, in `scripts/build.sh`. Use the repo's own if it has one. Run it.
2. `montra init --product build/Build/Products/Debug-iphonesimulator/<App>.app --build scripts/build.sh` writes a config with one screen, one slide and its copy.
3. Make a simulator of its own, of the model in the config's `devices`: `xcrun simctl create "<App> screenshots" "<model>"`. Put the udid it prints in `screenshots/montra.local.json`, as above.
4. `montra doctor`, and fix what it finds.
5. `montra run`, then look at `.montra/review/iphone.png`. The slide has made-up colours and copy.
6. Ask the person, all at once, for what the repo doesn't tell you: which screens and in what order, what each slide should say, the look, the languages and devices. Suggest an answer to each.
7. Finish one slide in one language and show it before making the rest.

## Commands
Every command takes `--json` (one object on stdout, progress on stderr) and `--help`. Exit codes: 0 fine, 1 the run failed, 2 a check failed, 3 bad config, 4 something is missing, 64 wrong usage. An error names the file, the field and the fix.

| Command | Use it to |
|---|---|
| `montra check` | find every gap in config, sets, copy and the listing's texts in a second. Run it after each edit |
| `montra doctor` | find what a capture needs |
| `montra capture --locales en --devices iphone --screens home` | retake some screens. Filters keep the others |
| `montra compose --sets iphone --locales en` | draw slides. Unchanged ones are reused |
| `montra video --sets <set> --locales en` | draw a whole video, which takes minutes. `compose` draws only a few of its frames |
| `montra export` | write captures as plain files, per `exports` in `montra.json`: bare, framed, a part, or on a 3D device with a transparent background (`model`, `width`); recordings as MP4, or as see-through clips, where a 3D device can move (`motion`, and `canvas` for one that travels) |
| `montra review` | build the contact sheets |
| `montra run` | all of it, stopping at the first stage with a problem. Never uploads |
| `montra preview` | redraw on every save, for a person designing slides |
| `montra upload --version 1.2` | show how the store differs, images and texts. `--only images`, `--only previews`, `--only pages`, `--only text` or `--only whatsNew` for less |
| `montra text import <folder>` | write `store/app-store/` from fastlane's `metadata` folder |
| `montra models list` | 3D devices for `model` layers, their finishes, and the credit the person has to show with the pictures: tell them |
| `montra motions list` | what a video's layer can name as its `motion`. `montra motions add <file or folder>` keeps one on this Mac for every app |
| `montra publish <folder>` | write the finished slides as plain files, `<locale>/<set>/<slide>.png` or `<set>.mp4`, to a new or empty folder |
| `montra schema config`, `montra schema set`, `montra schema motion`, `montra schema text` | every field of `montra.json`, of a set, of a motion and of the store's texts, with what it does. Read this before editing |

## Where things are
```
screenshots/montra.json            app, locales, devices, screens
screenshots/sets/<set>.json        the slides for one store slot
screenshots/strings/<locale>.json  { "<set>": { "<slide>": "text" } }, or { "<key>": "text" } per slide
screenshots/motions/<name>.json    how layers of a video come in
store/app-store/<language>.json    the App Store listing's texts
.montra/raw/<locale>/<device>/<appearance>/<screen>.png   .mp4 and .wav for a recording
.montra/out/<locale>/<set>/layout.json   every layer's box, lines and shrink: read it before opening an image
.montra/review/<set>.png           one small sheet per set
```

Source files over about 1 MB (photos, footage, hand-edited images) go in a folder Git LFS tracks, such as `screenshots/assets/large/`. When `check` says one hasn't been downloaded, run `git lfs pull`.

## Reaching a screen
- **Launch arguments** (`"arguments"`) when the app can open the screen directly.
- **A URL** (`"url": "myapp://settings"`) in the app's own scheme, opened in the running app. Screens with the same arguments share a launch, which is faster, so the app must show the screen whatever it showed before.
- **Steps** (`"steps"`, after the arguments) when it takes more: `{ "tap": id }`, `{ "type": text }`, `{ "scrollTo": id }`, `{ "waitFor": id }`, `{ "choose": 1 }`; a tap can be `"optional": true`, or a long one with `"press": 1` (seconds), which opens a context menu. `choose` takes an item of the menu that the step before opened (`Menu`, menu-style `Picker`, context menu): its place from the top as it shows, from 1, without titles and lines. For a menu in a menu, choose twice. A menu that opens upward shows its items from the bottom up, unless the app gives it `.menuOrder(.fixed)`. Items that aren't in a `Section` or in another menu keep their identifier: `tap` those. `scrollTo` leaves the element at the bottom of the screen after scrolling down, at the top after scrolling up, and where it is if it shows already. `id` is an `accessibilityIdentifier`, never a label, which changes with the language. montra's own UI test does them: add no test target or package to the app.
- **The app's own UI test** (`"test": "Target/Class/testName"`) only for what steps can't do, such as a loop. Import `MontraTesting`, call `app.prepareForCapture()` before `app.launch()` (it turns the device too, and the test runs once for each orientation), and `capture("<screen>")` once it shows. One test may capture several screens. `app.build` must run `xcodebuild build-for-testing`.
- **A Home Screen** (`"home"`) for widgets: `items` in order (`{ "widget": "<kind>", "size": "medium" }` or `{ "app": "<bundle id>" }`, `"app"` for this one), `dock`, `wallpaper`. The app is launched once with `home.arguments` and must save the data its widgets read, then reload their timelines. montra makes and deletes a simulator for it. A widget with a `"name"` is a `part` by that name, without its label or the wallpaper. `"settings": { "<parameter>": value }` sets what a person can edit in it, by the names in its `WidgetConfigurationIntent`: text, a number, true or false, an enum's raw value, or an `AppEntity`'s id, which the app must keep the same in every run. A widget that never gets past its placeholder, or never gets its glass background, is an error.
- **A recording** (`"record"`, after `arguments` and `steps`) is a video of the app in motion, with its sound. Besides the steps above it takes `{ "wait": 1.5 }` (seconds the video stays there) and `{ "swipe": "up", "on": id }` (the way the finger moves; `on` is optional) and `{ "drag": id, "to": id }` (from middle to middle, both on the screen, with a short hold before it lets go; `"duration"` is optional, in seconds). What only moves after a long press (reordering a list, `.draggable`, `.onDrag`) needs `"press": 0.5` on the drag: without it the page scrolls or nothing happens, and no error says so, so look at the recording. Much longer opens a context menu. If a drag looks choppy, record a Release build: a Debug one can skip most frames. List `locales`, `devices` and `appearances` on the screen. montra cuts still waits by itself, so add a `wait` only where a person needs time to see something. A video set shows it, or an export writes it, with `"to": "….mp4"`, and optionally `taps`, `sound` and `poster`. With a `frame`, `model` and `width`, or `radius`, the export is a see-through clip: `.webm` for Chrome, Firefox and Remotion (needs `ffmpeg`), `.mov` with `"codec": "hevc"` for Safari, plain `.mov` (ProRes, about 60 MB a second: don't commit it) for video editors. A web page needs the first two. On a `model` it takes minutes.
- **A file** (`"file": "captures/{locale}/{device}-{appearance}.png"`) for what montra can't capture.

Only captures that a slide shows are taken. Pass `--screens <name>` for one that isn't on a slide yet, or `--all`.

A recording is kept until its steps, its settings or the simulator's model change, whatever the app's build: after a change in the app, take it again with `montra capture --screens <name> --retake`. Then look at `.montra/review/recording-<locale>-<device>-<appearance>-<screen>.png`, six frames of it, and ask the person to play it: you can't judge the motion or the sound.

Screens that depend on the date use `"clock"`. Two runs must give the same images: remove whatever changes between them.

## Runs
- **Try one language first**: `montra run --locales en`, look at its review sheets, then run the rest. The first run of every language can take hours; after that unchanged slides are reused, and with `--cached` captures are too.
- **A run that was stopped** goes on with the same command and `--cached --skip-build`. `--cached` reuses captures whatever build they come from, so leave it out once the app changed. When the store has every capture, it doesn't build the app at all.
- **A failed capture** keeps the other images and prints the `--screens` and `--devices` that take only the rest. After `montra capture` with those, go on with `montra compose`, `montra export` and `montra review`: no need to run it all again.
- **A busy Mac**: a launch screen, or widgets drawn before the app saved their data, can hold still long enough to look finished. Set `"capture": { "settle": { "after": 5, "timeout": 40 } }`; a screen can have its own `settle`. montra refuses blank screens and warns when one language's Home Screen looks unlike the others, but look at every language's row on the review page.
- `"capture": { "freshInstall": false }` skips the reinstall before each launch. Set it only after checking in the code that nothing the app saves (one-time tips, badges, last open tab) changes a screen: it makes images depend on what ran before, and no check notices.
- `--parallel` (2) is how many simulators run at once, each taking several GB. Use 1 on a Mac short on memory, above all with Home Screens, which make a simulator each.

## The App Store listing's texts
For a request about the listing, its metadata, keywords or ASO, in one language or many. `montra schema text` has the fields and their limits.
1. **Where**: `store/app-store/`. A field is looked up in the store language's file (`en-GB.json`), then the app locale's (`en.json`), then `default.json`, which alone holds `copyright`. Write what differs, not copies. Which languages there are is `locales` and their `store` in `montra.json`.
2. **Start** from what the app has: `montra text import fastlane/metadata` takes in fastlane's folder. It doesn't read `asc`'s (`metadata/app-info/<language>.json`, `metadata/version/<version>/<language>.json`): copy those fields, which have the same names, into one file for each language. With texts only in the store, `asc metadata pull --app <id> --dir <new folder>` writes them in that layout, and changes nothing there.
3. **Write** for that language's people, not word for word: keywords are what they search for. Show the person the texts you wrote or translated, and say which claims they should confirm.
4. `montra check`, which needs no slides when there are texts, then `montra upload --version 1.2 --only text`, which shows each line that would change, and sends nothing without `--confirm`.
- **Keywords** are at most 100 characters, separated by commas without spaces beside them. No term twice, and none from the name or subtitle, which the store searches too. `check` finds these in every language. Other apps' names, and words that would mislead, go in `"avoidKeywords": ["…"]` in `montra.json`, so that nobody adds them later: suggest some to the person.
- A field no file has is left alone in the store, and nothing is ever cleared.
- **Another language**: add its store code to a locale's `store` in `montra.json`, or a locale of its own, and write its texts. The plan says "a new language, to add to the app and to version 1.2", and `--confirm` adds it before it sends the rest. It needs a `name`. Point these lines out to the person: people in more countries then see the app in that language. None is ever removed.
- **A language with texts and no slides**: `check` asks for its copy and images unless each set in `screenshots/sets/` lists the languages it is made in, `"locales": ["en", "de"]`. Without that list a set is made in all of them.
- A version on sale takes only `--only promotionalText`, and people see it right away.

## Upload
1. `montra upload --version 1.2` and show the person the plan: what is sent, and what is deleted, since each place in the store ends up with exactly these slides.
2. Only when they ask for it, the same with `--confirm`. It then reads the store back and compares; an image that isn't `COMPLETE` is a problem. A few minutes later run the plan again: a stray image can show up late.
3. If it fails or stops, run it again: only what differs is sent. App previews, and header and search videos, are processed by the store for minutes or hours, and montra waits up to half an hour. When it says they are still being processed, run the same command later; never send them another way. The version is never submitted for review.
4. **Custom Product Pages** are `"pages"` in `montra.json`: `{ "name": "Vet visits", "slides": ["vet-visit", "today"], "header": "header", "search": "pages/visits" }`. `name` is the one in App Store Connect, `slides` are ids of the version's own slides in the page's order, and `header` and `search` name a set or `set/slide`, which needs no `store`. What is left out stays as it is. `--only pages` sends just them, for a version on sale too. When the plan says that an approved page gets a new version, tell the person that they have to submit it. A page in review is skipped. montra makes no pages, and doesn't touch their keywords or texts.
5. montra doesn't keep what was shipped. If the person wants a copy, `montra publish <folder>` writes it: ask them where, outside the repo and `.montra/`.

## Slides
- One card of a screen: name it in the screen's `"parts": { "visits": "<accessibilityIdentifier>" }`, scroll to it in `steps`, and the layer takes `"part": "visits"` instead of `crop`. Better than a crop when languages differ.
- A part as a see-through PNG, in `exports`: `"part": "visits"` with `"radius"` (in the capture's pixels) and `"corners": "continuous"`, the shape iOS draws; for a named widget, `"radius": "own"` alone. `"margin": 40`, or `{ "top": 24, "bottom": 40 }`, keeps some of the page around it. Look at the corners over a strong colour.
- Positions are pixels from the canvas's top left. Crops are in the capture's own pixels.
- The header of the app's page and the image in search results are sets of one slide: `"store": { "provider": "app-store", "placement": "header" }` with canvas 3840 x 1646, or `"search"` with 3840 x 2560. Either can be a video instead, see below.
- An icon beside a word: a group with `"row": 24` (the gap) and `"align": "center"` puts its layers side by side, centred whatever the word's length. A text in it takes only the width of its words. Leave out `x` and `y` there, also in styles: they move a layer from its place in the row.
- A headline with a subtitle or art under it: a group with `"stack": 90` (the gap) puts its layers one below the other, each from the real height of the one above, so they stay together in every language. Prefer it to a `y` for each layer or language. `"gap": 24` on a layer changes the space above it, `"align": "center"` centres layers and their words, and `"anchor": "middle"` or `"bottom"` says where the stack goes in the group's `height`. Without a `height` the group is as high as its contents, and can go in another stack or a row. Leave out `x` and `y` in it, and `width` where the group's will do.
- A `stroke` is outside the layer's size, or `"position": "center"` or `"inside"`. A group cuts what is inside to its size, shadows too, unless `"clip": false`, a `stack` or no `height`.
- Put repeated looks in `styles`. Give a layer `locales` for a language that needs another size, position or crop.
- `**lead** rest` in a text, with `strong` on the layer, sets the lead apart. `\n` forces a line break; otherwise lines break after punctuation and around the lead when they can.
- A long language: shorten the copy first, then change `size` for that locale. A warning says when type was shrunk.

## Videos
A set whose slides all have a `duration` is one video, `.montra/out/<locale>/<set>/<set>.mp4`. `montra schema set` has every field.

1. Record what it shows (`"record"` above) in every language in the set's `locales`, which it has to list.
2. `montra compose --sets <set>` draws three frames of each slide, or those in its `"stills": [0.5, 2]`. Look at `.montra/review/<set>.png` in every language, and read the warnings: copy gone too soon, a recording or music that ends early.
3. Then `montra video --sets <set>`. It draws nothing that fails a check, and `compose` takes away a video that is out of date.
4. Look at a few frames of the video, and ask the person to play it: you can't judge the motion or the sound.

- A slide cuts in, or takes `"fade": 0.5` seconds to appear over the one before, which shortens the video by as much. Times on a slide count from when it first shows.
- `"y": [[0, 2000], [1.2, 470, "easeOut"]]` moves a number: seconds, value, easing (`linear`, `easeIn`, `easeOut`, `easeInOut`). For x, y, width, height, rotate, scale, opacity, radius, turn, tilt, ground and volume. A text grows with `scale`, never with its size or width.
- `"motion": "swoop"` on a layer plays `screenshots/motions/swoop.json` from when it shows; `{ "name": "swoop", "duration": 0.8, "direction": "left", "repeat": 2 }` changes its settings. Its keyframes go on top of the layer's own, in shares of the duration and the canvas, and end where the layer is placed. `"delay"` waits, `"leave": true` plays it backwards until the layer goes, `"each": 0.1` on a group moves the layers inside one after another, and a list of motions adds up. For an effect montra lacks, write a motion with formulas and `settings` of its own: `montra schema motion`. The file works in another app as it is. Say what each setting does, `{ "default": 1, "about": "Times around." }`, for `montra motions list`. What several motions on a slide share goes once in the slide's `"settings"`; a layer's own wins. In a set, a setting can be a formula of numbers, `"tau / 3"`.
- **There, away and back**: `"play": [[3, 1.2], [4, 0], [8, 0], [9.2, 1.2]]` in a layer's `motion` says how many seconds into the motion it is at seconds of the slide: in place until 3 s, gone at 4 s, back at 9.2 s. It has to get to the motion's `duration` plus `delay`. For several layers, put it on the slide, and `"play": true` in their motions; `delay` or `each` staggers them, and the last to come is the first to go. In formulas `t` and `seconds` go back with it, and `now` is the second of the slide. Not with `leave` or `"repeat": true`.
- `start`, `end` and `fade` on a layer say when it shows. A layer may come from outside the slide.
- A 3D device's `width` is, in a video, that of the device facing the viewer.
- A recording is silent and without dots unless the layer has `volume` and `taps`. `from` skips its first seconds.
- **An app preview** for the App Store is a video set with `"store": { "provider": "app-store", "deviceType": "IPHONE_69", "poster": 6.5 }`: canvas 886 x 1920 on iPhones and the Duo, 1200 x 1600 on the 11 and 13-inch iPads, 15 to 30 seconds, `rate` 30. Show recordings in `capture` layers over the whole canvas, not in a device, since Apple wants only what is in the app; captions and `taps` are fine. At most three for each device size and language, each with its place, `"order": [2]`. `poster` is the second shown until it plays.
- **A header or search video** is a video set with `"store": { "provider": "app-store", "placement": "header", "poster": 0 }` and canvas 3840 x 1646, or `"search"` with 3840 x 2560: 5 to 30 seconds, `rate` 30 or 60. It takes the place of the image, so keep only one set for each place. It plays muted, so montra leaves sound out. `poster` is the second shown until it plays: give one, since without it that is 5, in the middle of most animations. `montra upload` sends it with the images (`--only images`).
- `music` must be a file the person may publish: ask where it is from.
