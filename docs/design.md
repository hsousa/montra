# Design

How montra works now, why, what was measured and what was rejected. Open work is in [GitHub issues](https://github.com/hsousa/montra/issues). Points marked **(test)** are assumptions still to prove.

## Goal

One tool that takes an app from "it builds" to "its store page is uploaded", screenshots, videos and texts, for every device and locale, reused by every app instead of rebuilt in each.

The first users are **Table for Four** and **Snout**, both on iPhone, iPad and iPhone Duo in 11 languages. An app's own part (its slides, copy, translations, store languages) is tracked in that app's repo, and never decides when montra is done.

### Not planned
Writing or translating copy or store text, submitting for review. Editing video beyond cuts, fades, captions and one music track: stock footage, voiceover and animated type stay with the app's own tools, which can use montra's clips ([Video](#video)).

## Agent-first

Most runs will be by coding agents, so the command line is the product and a person reads the same output.

- **Every command takes `--json`**: one result object on stdout, progress on stderr.
- **Exit codes are part of the interface** and never change meaning: 0 success, 1 a failed run, 2 a failed check, 3 bad config, 4 a missing tool or file, 64 wrong usage.
- **An error names the file, the field and the fix**, never just what went wrong.
- **`compose` writes a layout report** beside the images: each layer's box, line count, text shrink and overlaps, per slide and locale. An agent reads numbers first.
- **Then one cheap image**: a small contact sheet per set, so nobody opens 110 full-size images to find one bad slide.
- **The schemas are published**, and `montra schema` prints them. What can't be undone only shows its plan until given `--confirm`.
- **A skill ships with the tool**, inside it: `montra skill --install`, or `--into <folder>`. An app's repo holds copies, so that agents find it without montra: one in `.claude/skills` for Claude Code, one in `.agents/skills` for Codex and others. `--install` writes both, so they are the same. The repo is the default, as with other tools: it reaches everyone who works on the app, and nothing is written to a home folder unasked. `--global` is for one person with several apps. `check` and `doctor` look there too, since Claude Code takes a personal skill over the repo's, and an old one would hide a new one. Rejected: a link between them, which each repo would have to keep, and a short skill that has the agent run `montra skill`, which is one more step it can skip. `check` and `doctor` warn when a copy isn't the one this montra brings. What is the app's own goes in a skill of its own.
- **A hint says what montra could do here besides** (#100): that no agent's folder has the skill, and that the listing's texts could be in `store/app-store/`, with the folder that has them now. An agent in a repo with montra once built the whole listing with another tool, since nothing told it. It is a kind of its own, below a warning: nothing is wrong, no exit code changes, and there is none where `CI` is set. One copy of the skill anywhere an agent looks is enough. `asc`'s folder is named without `montra text import`, which can't read it.

No MCP server: the command line already does the job, and it would be a second interface to keep in step.

## Shape

```
             raw/          out/          review/
check ────▶ capture ────▶ compose ────▶ review ────▶ upload
```

Each stage is a command that reads folders and writes folders. That is the whole interface between them, so any stage can be replaced or run alone.

`montra run` goes from check to review, stopping at the first stage with a problem, and never uploads. `montra --help` lists every command.

`--locales`, `--devices`, `--screens` and `--sets` narrow any stage.

## In the app's repo

```
screenshots/
  montra.json          app, locales, devices, screens
  sets/<set>.json      the slides for one store slot
  strings/<locale>.json
  assets/                 optional: art, fonts, photos and footage; large files in Git LFS
  frames/                 optional: device frames only this app uses
  motions/<name>.json     optional: how layers of a video come in
  montra.local.json       optional, gitignored: this checkout's own simulators
.montra/                  gitignored, safe to delete: copies cloned from the store
  raw/<locale>/<device>/<appearance>/<screen>.png
  raw/<locale>/<device>/<appearance>/<screen>.mp4, .wav   a recording and its sound
  raw/manifest.json
  out/<locale>/<set>/<NN>-<slide>.png
  out/<locale>/<set>/<set>.mp4   a video set's, whose images are named <NN>-<slide>-<seconds>s.png
  out/<locale>/<set>/layout.json
  review/index.html
store/app-store/          optional: the store page's texts
  <language>.json, default.json
```

Config is JSON with a published JSON Schema: editors complete it, agents edit it safely, and running the tool on someone's repo doesn't execute their config.

- **A device is a capture target, not a model.** The Duo's two screens are two devices sharing a simulator, and an iPad in portrait and landscape is two more. Nothing downstream needs to know about folding or rotation.
- **`orientation` is how the image comes out**, `portrait` or `landscape`. Without it the device is held naturally (landscape for the Duo's inner screen) and the app decides.
- **`store` lists the store locales an app locale fills**, so one capture can serve `en-US` and `en-GB`.
- **`ios` picks the version** of the simulators found by name; without it the newest of each name is used, and a mix gives a warning.
- **A checkout can have its own simulators**, in `montra.local.json`, because worktrees of one app shouldn't share them. The command line wins over it, and it over the config.
- **The app owns its build command.** Projects differ too much (XcodeGen, build queues, schemes) for the tool to guess.

## Capture

Each simulator is a lane, and its shots run one after another; `--parallel` says how many lanes run at once. The default is 2, because each simulator takes several GB and a Mac short on memory kills them.

**Many languages go faster over more simulators, not faster shots.** On a busy Mac a launched image takes 5 to 10 seconds: 3 waiting for the screen to hold still, the rest `simctl` calls. Sharing launches (below) helps only screens that can do so. So a device can be given several simulators (`--simulator iphone=<udid> --simulator iphone=<udid>`), which share its languages, with `--parallel` raised to match. montra doesn't create those itself: each takes several GB of memory, and only the person knows what the Mac has to spare.

**Each launch starts from a fresh install**, so nothing one screen saves shows up in the next one or the next run. That would erase the data of an app someone uses on that simulator, so montra refuses one it didn't install itself unless given `--replace-app`. Everything else it changes on a simulator is put back.

`"capture": { "freshInstall": false }` installs the app once per simulator and run, and only relaunches it. **The fresh install stays the default because what goes wrong without it doesn't show**: on Table for Four, tips that appear once were missing from 6 of 12 screens, and one of those screens captured by itself had its tip again. So the images depend on which screens ran before, and nothing fails: two full runs agree with each other. Against that it saves 1 to 2 seconds of 7 for each launch (measured twice: 7.1 to 6.0 and 7.5 to 5.2). It is for an app that looks the same whatever was opened before.

**Shots share a launch when they can**, with a fresh install for each launch:

- **Light and dark** of a screen, always: the appearance is switched while the app runs, as UI tests already did. On the example app that took an image from 5.5 seconds to 4.5, with the same pixels. The first time an app doesn't follow, which costs one `settle.timeout`, the rest of the run launches it for each appearance. What an app draws once and keeps, it keeps from the first appearance: in dark, the icons of Snout's PDF preview are a little stronger after a light launch than after a dark one. Nothing reports that.
- **Screens with a `url`** and the same arguments: `simctl openurl` moves the running app from one to the next. About 2 seconds an image on the example app. On Snout, whose launch takes 5 seconds more, 40 images (20 screens, light and dark) took 243 seconds instead of 298, and 299 instead of 349 on a busier Mac: an opened screen takes 3 to 4 seconds against about 10 for a launched one, but light and dark already shared a launch, and each new launch before a `url` costs 17. The images were the same but for the glass in some sheets' toolbars, which varies as much between two runs with launch arguments, and the case below. Without a launch screen or a home indicator to outlast, `stableFor` is 1 unless the config sets it, and `after` 0 unless the screen itself does: `capture.settle.after` is as long as the app's launch takes, which would cost each screen most of what sharing saves.

A running app that is slow still shows the previous screen, which holds still too, so a shared shot must also look different from the one before. One that fails gets a launch of its own before the usual retry. With `clock` set, a launch is shared for 40 seconds at most, or the app's own clock would reach the next minute. iOS asks before it opens another app's URL, and the alert would be in the picture, so montra approves the app's scheme in the simulator's settings first and puts them back; that key is undocumented. `https` links are refused: without the app's web domain they open Safari.

**A shot that fails is set up again and retried once**, booting the simulator if it died. What worked is kept when something else fails.

**A retake that looks the same keeps the earlier file.** The simulator's rendering varies slightly between runs (measured: a level or two of 255, up to 15 on a few hundred edge pixels), so "the same" allows that and no more, except in the status bar, where the iPad's Wi-Fi symbol can sit a fraction of a pixel to the side. Later stages then have nothing to redo. The manifest notes such a take as `retake`, so that comparing two runs still says whether they drew the same.

**Only what the slides show is captured.** The command line reads the sets and passes the capture stage a list of images, so the two stages still don't know each other. In the first trial on a real app every screen on every device in both appearances was 104 images per language, for slides that used 32. `--all` takes everything, and a screen no slide shows yet is taken when named.

**`scripts/smoke.sh` captures the example app on a real simulator**, which `swift test` never does. It makes a simulator and a store of its own, takes a screen by launch arguments, one with a named part and one by steps, in two languages and both appearances, and one language a second time to see that the pixels agree. It is run by hand: it takes minutes and a few GB of memory. It doesn't cover the Duo, iPads, Home Screens, an app's own UI test or URLs.

A screen comes from one of six places, and an app can mix them:

- **By launch arguments**: `simctl launch` with the locale's `-AppleLanguages`/`-AppleLocale` and the screen's arguments, wait until settled, screenshot from the host. No test target needed.
- **By URL** (`url`), in the app's own scheme, once it runs with the screen's arguments. Not together with steps or a test.
- **By steps** (`steps`), when launch arguments aren't enough: tap, type, scroll to and wait for elements, named by accessibility identifier, and choose from a menu by place. **montra's own UI test does them**, so the app's project holds nothing of montra. A UI test can drive any installed app by its bundle id; montra builds this one in its store, once per source and Xcode (6 seconds, 2 MB). It installs the app anew for each screen, as a launch does, unless `freshInstall` is off. Steps have no conditions but `optional` and no loops: a config that grows into a programming language is worse than a test. Rejected: a package in the app's project, which every machine that opens it must then resolve, cloud builds included, even though only a test uses it; and copying a source file into the app's tests, which goes stale.
- **`{ "choose": 1 }` takes an item of the open menu by its place** (#98), from the top as it shows, without titles and lines. iOS drops the identifiers of items in a `Section`, a menu in a menu, or a `Picker` or `ControlGroup` inside a `Menu`; those directly in a `Menu`, a `Picker` or a context menu keep theirs, and `tap` takes them (seen on iOS 27.3). A place is the same in every language, but not wherever the menu opens: upward, iOS shows the items from the bottom up, unless the app has `.menuOrder(.fixed)`, and nothing in the accessibility tree says so. Rejected: a label for each language, which repeats the app's translations and breaks when one is reworded; and only identifiers, since a section is common and the app can't get them back. The menu is found by its shape: a collection narrower than the screen whose cells are each one button. A long menu has elements only for what is near, so it is scrolled, and what goes out of sight is counted by the labels before and after. XCTest's own scroll to an item isn't used: it then tapped another one, 16 further down. `press` on a tap came with it, because nothing else opened a context menu.
- **By the app's own UI test** (`test`), for what steps can't express. `app.build` makes the tests with `build-for-testing`, and montra finds them next to the built app. The test calls `app.prepareForCapture()` before `launch()` and `capture("name")` on the screen, both from the `MontraTesting` library in this package; run without montra, they do nothing.
- **How a UI test gets its image.** Either test asks the host for it and waits, which gives exact pixels on every device (a test can't read the Duo's inner screen). The two sides talk through files in a shared folder. montra's own test is built with MontraTesting's source, so there is one protocol.
- **A part of a screen by name** (`parts`, or `capture("today", parts: ["visits": element])` in the app's own test) also tells montra where an element is. It is measured again for each appearance and orientation, which can move it. The manifest keeps it in pixels, and a layer or an export asks for `part` where it would give a `crop`. So a card that is taller in one language, or moved in a redesign, is still cut right. One that isn't all on the screen has an empty box in the manifest, and is an error only for a layer or export that asks for it: a device that no slide cuts it from needn't show it. One that a tab bar, a toolbar or something in the navigation bar covers in some places is on the screen as far as its frame says, so the test compares it with the bars; the manifest says which bar, and the layer or export that uses it gives a warning. Not an error, because a bar can be see-through just there and montra can't tell. It takes a UI test, because from outside the app nobody knows where its elements are. Rejected: having the app draw its cards itself at a larger size, which shows something no user sees and needs code in every app.
- **From the Home Screen** (`home`), for widgets: the widgets and apps on it, the dock and the wallpaper. See below.
- **From a file** (`file`), for what montra can't capture: a PNG in the project, with `{locale}`, `{device}` and `{appearance}` in its path. `capture` copies it in beside the others, so slides, frames and checks treat it the same. Rejected: an import command, which every new checkout would have to repeat.
- **Later**: Mac apps (window capture) and Android (`adb`).

**One test run takes everything it can**: all the tests for a language and a fold, and for each `capture` every appearance in the config, before the test goes on. For a simulator held both ways, montra's own test takes a screen's steps again for each orientation, and the app's own runs once for each. Starting a test run costs about 30 seconds on a busy Mac, an extra image about 7. The app is installed fresh for the run, not for each test, so a test that depends on saved data sets it up itself. A run that misses images is repeated once, for those only.

**A Home Screen gets a simulator of its own**, made like the device's, and deleted at the end of the run. Its wallpaper and layout can't be put back, and a widget keeps what it drew before the clock was set, so a used simulator shows the wrong date. The next run removes one that a killed run left. In order: install the app, launch it once with `home.arguments` so that it saves the data its widgets read, shut down, write SpringBoard's layout file, start, set the wallpaper, and photograph each appearance; later languages only relaunch the app. That is about 80 seconds for the first image on a busy Mac and 12 for the next. The layout file and the wallpaper call are undocumented, so what SpringBoard made of the layout is read back: a widget it left out is an error. Whether that page is the one on the screen is a separate question: iOS goes back to the page with the icon of the app that was open, and in one trial eleven languages showed a page without widgets while the run reported success. So each language is compared from afar with the first (measured: under 2% of the image differs when it is right, 32% when it was another page), and other apps stay in the App Library, which leaves one page. A widget drawn before the app had saved its data also looks finished (seen on a busy Mac: widgets still locked in one language), so after a run all languages on disk are compared and one that differs from most by over 3% is a warning (measured: up to 1.9% between good ones, 4.7% and more with locked widgets). `capture.arguments` aren't passed, because arguments that fake an app's data usually keep it from saving any. Rejected: tapping through the widget gallery in a UI test, which is slow and in the system's language.

**Settled** means the screen has been identical for `stableFor` seconds and isn't blank: on a busy Mac, a launch screen stays still long enough to look finished. Blank means one flat colour in the middle three fifths of the width, because the Duo's outer screen has its status bar in a column on the right. Two seconds also outlasts the home indicator as it fades. The system's Reduce Motion is on during captures, which held Table for Four's idle characters still; its scenes also needed one launch argument. A screen that still never stops sets a fixed `delay`.

**The Dynamic Island is left out of every capture**, since a frame draws its own. `simctl` has SpringBoard hide it for each screenshot, but doesn't wait for it: when SpringBoard is slow, or another program's screenshot of the same simulator ends just then, the picture has a black pill. So montra looks for the pill where each device has it and takes another picture, until `settle.timeout`. An app's own black pill there isn't mistaken for it: a hidden island leaves a black point, 3 pixels wide, in a corner of the screen, and one that shows doesn't. An island on a black background isn't noticed, and can't be seen. Rejected: turning on the setting `simctl` uses (`SBSuppressDynamicIslandCompletely`) for the whole run, because each screenshot turns it off again.

**The home indicator is left out too.** iOS shows it after a launch and hides it about 1.5 seconds later, but now and then it stayed for good on one simulator. Simulators are not as separate as they look: `backboardd` keeps the timer that hides it in shared memory, `com.apple.AttentionAwareness`, which is one table for the whole Mac. A simulator that boots frees, 10 seconds later, the entries of processes it doesn't know, so those of every other simulator; an entry then gets two owners, and only one hears its timer. So montra boots a simulator with a small library that gives the table a name of its own (measured on a Duo, with another simulator booting in between: the bar stayed after 8 of 18 launches without it, and none of 18 with it). It can't help one that montra didn't boot, or an iOS that renames the table, so montra also looks for the bar where each device has it and waits for it to go; at `settle.timeout` the screen fails, and is tried again on a restarted simulator like any other. Rejected: SpringBoard's own setting to hide it (`autoHideOverride`), which only Apple's internal builds read; and deleting the shared table after each boot, which changes something the user's other simulators use.

**`scrollTo` ends against an edge**, the bottom one after scrolling down and the top one after scrolling up, so that each run stops in the same place. It used to stop wherever the element first showed, up to 164 points apart between runs on the Duo, because a short drag at 300 points a second flings the page (40 points of drag moved it 178). At 100 or less a drag moves it by its length minus a steady loss, 10 points on an iPhone and up to 12.5 on an iPad, so the last drags are that slow, and both the loss and what is missing are measured after each. An element that shows from the start isn't moved. Where the page ends, or after eight corrections (bars that shrink as the page scrolls move the edge), it is enough that all of it shows. Drags start 8 points from the left edge, where a chart or a map doesn't take them, but 76 on a phone in landscape: nothing takes one that starts in the strip beside the page (measured on iOS 27.3: about 42 points wide on an iPhone 17, 66 on the Duo's outer screen). A drag there also moves the page only 130 to 150 points, so short screens get more than the usual 25. Rejected: slow drags all the way, which move the page at a third of the speed; and dragging from the right edge, where a drag now and then took hold of the scroll indicator and sent the page back to the top.

**Turning** happens after the app launches, because the app in front decides whether the screen follows, and before a screen's `steps`, because turning keeps the scroll position but lays the page out anew: what `scrollTo` had brought into view was off the screen in landscape. A screen wanted both ways up is therefore opened, and its steps taken, once for each. Rejected: scrolling again after each turn, which isn't enough when a tap follows the scroll. An app's own test turns the device itself, in `prepareForCapture()`, with XCTest's public `XCUIDevice.orientation`: set before the launch, the app opens that way up (seen on an iPhone, an iPad and both screens of the Duo). It runs once for each orientation, because one scroll can't suit both. Rejected: a call of its own after `launch()`, which a test can forget without anything failing. The result is checked by the image's shape, so an app that doesn't support the orientation is an error, not a wrong image. The device is turned back afterwards.

**iPads capture in full-screen mode**, not windowed: windows add the app's name to the status bar and a resize handle to the corner.

**A simulator speaks the language being captured.** It is restarted once per locale with that language and region, about 6 seconds on a free Mac, and gets its own back afterwards. The status bar needs it: `simctl` rewrites the time it is given in the system's style, so without this `9:41` came out as `09:41` on one Mac and not on another, and an iPad adds the day in the system's language. System screens such as the share sheet follow too. Restarting only the home screen was tried: it kept the first language's 12/24-hour style and sometimes left apps without a status bar.

**Folding and turning** use a small helper that runs inside the simulator and sends the events Xcode's own controls send; `simctl` can do neither. The Duo and other devices listen to different orientation events. Folding is checked by the live screen's pixel size. All of it is undocumented and labelled experimental; [AXe](https://github.com/cameroncooke/AXe) is the fallback if an Xcode update breaks it.

**A run fails** when a job produced no images, a screen is missing for one locale, a device's images differ in size, or two images of one device and locale are identical (a stuck app, or dark mode not applied). Two screens that differ only by steps that may have nothing to do (`scrollTo`, `waitFor`, an optional tap) only get a warning, because a large device can show both at once. Two that differ only by `parts` get nothing: parts are measured and take the app nowhere, so their images are always the same. What was taken is kept, and the output ends with the `--screens` and `--devices` that take only the rest. `manifest.json` records the app build, runtime, arguments and time of each image, so later stages can warn about captures from an older build.

**Stopping a run** (Ctrl-C, SIGTERM) puts the simulators back and keeps the images already taken; the second Ctrl-C quits at once. A run that is killed can't put anything back, so each one first notes in the store what the simulator was like; the next run on that simulator puts that back, and `montra doctor` says when there is something to. Images whose screen, locale or device left the config are removed from `raw/` by the next run, partial or not.

**`clock` sets the date and time the app sees**, as `2026-10-30T12:41` or only `12:41` (that time today), for screens that depend on it. A small library loaded into the app at launch answers its clock calls; the app needs no change, and its clock still runs from that moment. The status bar, and an iPad's day, show the same unless `statusBar.time` says otherwise. It works in the simulator only. Deadlines a process gives the kernel are turned back into real time: without that, every wall-clock timer in a simulator set back in time fires at once and forever, which took some 19 cores. Rejected: a time window outside which the run refuses to start, which makes captures impossible for part of the day.

**`capture.permissions`** lists what the app is granted before it launches (`calendar`, `photos`, …, the names `simctl privacy` takes), so that no system alert covers a screen.

**A named widget is a part** (`"name"` on an item), so a layer or an export cuts it out like any other, and nothing new has to be learnt. The name, not the kind or the place, tells two of the same kind and size apart. SpringBoard itself says where they are: montra writes the name into the layout as the widget's identifier, and a small library loaded into SpringBoard finds the view with it and answers with its box and corner radius. The box is the widget's own, to the pixel (seen on an iPhone, an iPad and both screens of the Duo, on iOS 27.3). It is asked for each image, and one that isn't all on the page gets an empty box, like a part that is off the screen. Undocumented, like the rest of the Home Screen. Rejected: a UI test of SpringBoard, whose elements include the label and which puts another app on the Home Screen; the known sizes of widgets, which change with the device, the iOS version and the icons' size; and looking for the edge in the picture, which a widget and a wallpaper of like colours don't have.

**The names under named widgets lose the part of their shadow that lies on a widget.** iOS gives each name a soft shadow three lines high, and draws it over the bottom of the widget above (measured: white down to 238 of 255), and in some starts over the top of the one below. In a widget by itself that is a grey smudge from nowhere. The same library cuts the shadow off there and leaves the names and the rest of the Home Screen as they are, so one capture serves both a slide of the whole screen and the widgets alone. A Home Screen without named widgets is as iOS draws it.

**No picture is taken while a widget shows its placeholder.** Until a widget's first timeline arrives, iOS draws its layout with grey bars, which hold still and so look settled: on a busy Mac they ended up in an export. The widget's process says which of the two it shows, in the settings of its scene (`entryContentType`: 0 nothing, 1 a placeholder, 2 its content; measured with a widget that takes 25 s and one that never answers), and the same library passes that on. montra waits for every widget on the page, with a name or not, until the screen's `settle.timeout`, asks once more after the picture, and otherwise fails with the widget's name. An iOS that doesn't say it gives a warning. Rejected: a longer wait, which is a guess on a busy Mac, and looking for grey bars, which a widget can have.

**Nor while a widget lacks its glass.** iOS 26 and later put a widget on glass: a bright rim, which SpringBoard draws, and a gradient over the background, which the widget's process draws. Both follow from the tint parameters SpringBoard gives the widget. It works those out once, from the app extension the widget is in, and when it doesn't know that extension yet, right after a start on a busy Mac, it comes to none and leaves it at that until something like a change of appearance. The widget then has its content on a flat background for good, which ended up in an export. So the library works out what SpringBoard would want now (`SBHWidgetIconStyleConfiguration`), compares that with what the widget and its scene have, and where they differ has SpringBoard do its own work again (`updateStyleConfiguration`). A widget counts as ready once they have been the same for 2 s, since its process doesn't say when it has redrawn; the picture must hold still after that, as always. The small picture of an earlier time that SpringBoard first keeps in front of a widget counts as not drawn either. Tried by keeping the extension from SpringBoard: for the first 60 s it gave flat pictures without this and right ones with it, and for good it fails with the widgets' names. Rejected: looking at colours, since a widget can be flat by its own choice and iOS then says so too, and waiting longer, since it never comes by itself.

**A widget's `settings`** are given by the same library, as the edit screen does it: it takes the widget's App Intent from SpringBoard, puts the values in, has SpringBoard save it and the widget draw it. The build says which parameters there are, of which type, and the cases of an enum (`Metadata.appintents` in the extension), so a wrong name or value is an error before anything is drawn. Whether the app knows a record can only be asked of the widget, which montra does with its own `EntityQuery`: for an unknown id iOS would show the widget without one, and not say so. The same silence met a decimal in German, which iOS reads as the region writes it (`0,75`), so montra writes it that way. Only text, numbers, true or false, enums and one record; no lists or dates, and no SiriKit intents (`IntentConfiguration`), whose settings are kept another way. Rejected: writing them into the layout file, which doesn't hold them, and tapping through the edit screen, whose labels change with the language.

## Exports

A website, press kit or 3D render needs the same captures under names of its own. `exports` in the config lists them, bare, framed, only a `part`, or on a 3D device; they count as used, so `capture` takes them, and `run` writes them after the slides. They go inside the project only, replace the files they name and never delete others. They aren't resized: whatever uses them knows the sizes it needs.

**`corners` says which shape `radius` cuts**, on an export or a layer: `circular`, a part of a circle, stays the default so that existing files don't change, and `continuous` is what iOS draws. The path is SwiftUI's own. An export goes further, since it has nothing behind it: iOS has already mixed the pixels of an element's edge with the page or the wallpaper, so a right outline alone still leaves a fringe on another colour. Those pixels take the colour of the nearest one inside, and keep only the transparency. A pixel beside them is changed only when its colour lies between those on its two sides, so that a thin line around a card stays. iOS also draws the curve a fraction of a pixel further in than the path (`Cutout.tighter`). Not done for layers, which are drawn at another size anyway, or for clips, which are whole screens. Measured on a green wallpaper, small and medium widgets in light and dark, on an iPhone, an iPad and both screens of the Duo: no pixel at the corners is greener than it should be by more than 3 of 255; with circular corners of the same radius some 1,000 of a small widget are.

**`radius: "own"`** is the widget's radius as SpringBoard says it: 83.8 pixels on an iPhone 17 Pro, and another number on each device, which nobody can look up. Only for widgets: XCTest doesn't tell an element's corners.

**`margin` widens a part by what the capture has around it**, a number or one for each side: equal margins don't look equal beside a symbol with empty space of its own. Left and right are the picture's, as in a `crop`, also in a right-to-left language. One that goes past the edge of the capture is an error with the sides and the pixels there are, never a smaller image: files made to go beside each other would differ in size without a word. Rejected: filling what is missing with the page's colour, which is a guess. Only on exports: on a slide a shape behind the part does it.

A recording is written as an `.mp4`, bare, with the dots and the sound if asked. `poster` is its first frame, so that nothing jumps when a page starts the video. In a frame, on a 3D device or with round corners it is a [see-through clip](#see-through-clips).

On a 3D device (`model`, with the fields of a `model` layer) the picture is see-through around the device, its shadow included, and cut to what is drawn. That is for pages that move devices separately or put them on their own background, which a slide, always opaque, can't serve. It has a `width`, because it is drawn at a size rather than cut from a capture. These take seconds each, so the store keeps them as it keeps slides. No wall shadow and no lean: both are one line of CSS or an image script on a see-through picture.

## Storage

**montra is the logic, not the place where files live.** An app's repo says where its files are, so one Mac can work for several teams. What montra stores itself is a cache. The files are of three kinds:

| Kind | Examples | Treatment |
|---|---|---|
| **Sources**: can't be made again | Stock photos and footage, music, hand-edited images | In the app's repo; large ones through Git LFS |
| **Working files**: can be made again | Raw captures, renders, composed images | In the store; reused; cleaned up when unused |
| **Finished slides** | A store set, a press kit, social posts | Written to a folder; storing them is up to the user |

**Large sources are normal files in `screenshots/assets/`, tracked by Git LFS.** Slides name them by path like any other, and access follows the repo. LFS picks files by path or type, not by size, so a folder such as `screenshots/assets/large/` in `.gitattributes` is simplest, and about 1 MB is a guide for what goes there. Its server is the repo's choice too (`.lfsconfig`). `check` names a file a slide uses that LFS hasn't downloaded (so do the stages that read it), by its first bytes, and warns about one over 1 MB in `screenshots/assets/` that isn't in LFS, which git's attributes tell. Neither needs LFS installed, and without git or a repo there is only no warning. Never in LFS: what montra makes, because LFS keeps every version. Rejected: `montra assets`, a list in git with the files in montra's own store and a backup set on each Mac. It repeats LFS, and ties a repo's files to how one Mac is set up.

**`montra publish <folder>`** writes the finished slides as plain files (`<locale>/<set>/<slide>.png`), for a press kit or an archive. It refuses slides that failed a check or are older than their sources, and a folder that isn't empty. No public links and no backups: a NAS, a synced folder or a release page does that already. Rejected: keeping sets under a name, listed in git, which left the repo pointing to images only one Mac had.

**One store per Mac**, a cache outside every repo (`~/Library/Application Support/montra/store`, or `MONTRA_STORE`). Safe to delete.

- **Files are stored by content (SHA-256).** Identical files are kept once, and two branches can't overwrite each other's images, as they can when worktrees link to one shared folder.
- **`.montra/` holds clones, not links.** An APFS clone is instant and takes no space until edited, and editing it can't damage the store.
- **Renders are reused** when their inputs are unchanged. **Captures are reused only when asked** (`capture --cached`), when the recipe (screen, arguments, locale, device, appearance, runtime) matches and they were taken on the same model of simulator, with a warning if the app build differs. When all are there, neither the built app nor the named simulators are needed, only one with the same iOS. The model is Apple's identifier, kept with each image, because a simulator's name can be anything and `--simulator` can pass another model. It is compared rather than put in the recipe, since nobody knows the model of a simulator that isn't there: then any will do, with a warning when it came from one by another name. So the store has one model's capture at a time. The build isn't part of the recipe because it changes with every commit.
- **The store keeps itself small.** After a run, at most once a day, montra deletes images that were replaced, working files unused for 30 days, and above 10 GB the least recently used. Everything there can be made again, and every new build of montra draws all slides anew, so without this it only grows. Whatever is less than a day old stays, because a run in progress may need it. `montra store settings` changes the numbers for a Mac or turns it off, and `montra store prune` does it now, only with `--confirm`.

**No account is needed**, and montra has no backup of its own: nothing it stores is meant to be the only copy.

## Compose

A slide is a **scene**: a list of layers, bottom to top, stored as data. Core Graphics draws it on the CPU at the store's pixel size, and the result is written as RGB, because App Store Connect rejects transparency. The same input gives the same bytes.

```jsonc
// sets/iphone.json, described by schema/set.schema.json
{
  "canvas": [1320, 2868],
  "device": "iphone",
  "store": { "provider": "app-store", "deviceType": "IPHONE_69" },
  "styles": {
    "headline": { "type": "text", "x": 80, "y": 140, "width": 1180, "design": "serif", "color": "#FFF4E4" },
    "card": { "type": "capture", "radius": 42, "shadow": { "y": 18, "color": "#3B1F26" } }
  },
  "slides": [
    {
      "id": "hero",
      "background": "#C2392D",
      "layers": [
        { "style": "headline", "size": 330, "locales": { "ja": { "size": 230 } } },
        { "style": "card", "screen": "result", "crop": [36, 1526, 1249, 218], "x": 60, "y": 2330, "width": 1200, "rotate": -2 }
      ]
    }
  ]
}
```

- **Layers today:** text, capture (all of a screen or a crop of it), device (a whole capture in a frame), image (PNG, JPEG, HEIC, SVG), shape and group. Each can take a fill (a colour, or a linear or radial gradient), corner radius, stroke, shadow, rotation and opacity. A model layer is a capture on a 3D device ([3D](#3d)). Blend modes are still to come.
- **No built-in look.** The tool must not make two apps look alike: soft glows and blurred shadows, or paper, serif titles, hard ink edges and rotated stamps, are both just layer settings. An app shares its own look between layers with `styles`: named fields a layer starts from.
- **The limit:** an effect no layer offers, such as a hand-drawn texture or text on a curve, comes in as an image the app supplies, or becomes a new layer type here. There is no custom code or HTML in a scene. In return, agents and a later editor can change a slide without compiling, and every slide can be checked.
- **Any field can differ in a locale**, through a layer's `locales`: a smaller size, or another crop where the app's own layout moved. `{locale}` in an image's `src` picks a file per language, and a missing one is an error. A set can list the only `locales` it is made in.
- **Copy marks, the set styles.** `**A lead.** The rest` is one paragraph in two looks: a text layer's `strong` says how the marked part differs. Translators see only text and marks.
- **`anchor` says which part of a text `y` places.** Copy at the foot of a slide stays put however many lines a language needs.
- **A group with a `row` places its layers itself** (#76), side by side with that gap, because an icon can't be centred with a word whose width differs by language. A text counts as wide as its words. `x` and `y` are on top of the place in the row, so that motions work; a formula that asks where the layer is doesn't, and is an error. In a video a layer that isn't there keeps its place, or the others would jump. A row wider than its group is a problem, never shrunk without a word. The order is always from the left, as `align` is. Rejected: a symbol as part of a text, which leaves out images and rows of several things.
- **A group with a `stack` places its layers one below the other** (#104), each from the laid-out height of the one above, because a headline takes another line in one language and its subtitle has to stay with it. It is the `row` turned: the same gap, `align` across it, nudges, places kept in a video, and a problem when it doesn't fit.
  - **A nudge doesn't push.** `x` and `y` move one layer, or a motion would shake everything under it. Another distance is the layer's `gap`, which does push. Rejected: a list of gaps on the group, which goes wrong when a layer is added, and spacers, which are layers that show nothing.
  - **A layer takes the room of its height**, not turned or scaled, without its stroke and shadow. In a video, a changing `height` or `width` moves what is below; `scale` and motions don't.
  - **Left-over height goes by `anchor`**, and a row or stack without a `height` is as high as its contents, with `anchor` saying which part `y` places, as for a text. So one fits in another. A row with a height ignores `anchor`, as it did.
  - **A layer without a `width` gets the group's**, and a text without an `align` too, when the set is read, so nothing after that knows. It still wraps in its own width, unlike in a row.
  - **Heights count in whole pixels** in slides, so that a picture under a text isn't drawn between two. In a video only those of texts do, or what follows a growing layer would move in steps.
- **A group cuts what is inside to its size**, unless `"clip": false`: the default stayed, so that existing sets draw the same. Rejected: a margin around the cut, which has to be worked out from the shadow. One with a `stack` or without a height doesn't cut unless told: its edge is where its last text or picture ends, so the cut would take a part of a shadow or a letter.
- **`stroke.position`** is `outside` when absent, for the same reason. `center` and `inside` are drawn over the content. Under a solid one inside, the content stops a pixel short, or its colour would show in the soft edge.
- **Symbols and SVGs are drawn as shapes, at the size they end up**, so that `scale` and `rotate` leave them sharp. An `NSImage` of an SVG makes a small picture first; its representation doesn't.
- **Crops are in the capture's own pixels**, so they don't change with where the piece goes on the slide.
- **Drawing is a function of time**, for [video](#video-sets): a frame depends only on the scene and the time.
- **Copy** lives only in `strings/<locale>.json`, keyed by set and slide. A missing key is an error, never a silent English fallback.
- **Text is laid out by us with Core Text**, then drawn. That gives good line breaks, fitting, and measured numbers for the report. Breaks are chosen by a cost: lines of similar width, preferably ending after punctuation or around the marked lead, never at the price of another line. `\n` in the copy forces one. Type shrinks in steps to a floor so that long locales fit; every shrink is reported, and copy that still doesn't fit fails. Lines break only where the system tokenizer allows, because Core Text splits Japanese inside words, and long German words too.
- **Unchanged slides aren't redrawn**: a slide is found in the store by everything that decides how it looks, montra's own build included.
- **`montra preview`** redraws what changed on every save, on a page that reloads itself. Clicking a piece of a capture there opens the whole capture: dragging changes the crop, for every language or one, and only that value is rewritten in the set file. The page is served to this Mac alone, at an address holding a secret.
- **Several sets can share one store slot** (the Duo's outer and inner sets); `store.order` gives each slide its position among all of them, such as `[1, 3, 5]` and `[2, 4]`.

### Checks
The checks read the layout report, so they measure what was actually laid out and work on any design.

- Always on: copy never overlaps a picture (unless its layer says so) or leaves the canvas; crops stay inside the capture; exact output size; no alpha; copy complete in every locale; the store's sizes, number of images and order.
- A warning, not a failure: type that was shrunk, a text that would take a line less at a size up to 5% smaller, and a crop whose edge looks different than in the main language, which means longer text pushed the content across it. A locale's own crop is trusted.
- Opt-in, in the set's `rules`, in pixels: a device that is whole keeps `edge` from every edge, one that is cut has at least `bleed` outside, and copy keeps `copyGap` from pictures. `edge` and `bleed` can differ per side, and `"exempt": true` takes a layer out of the rules. `"whole": true` on a layer says it may never be cut. Rules about taste, such as how many similar layouts may follow each other, stay with the app.

### Reference images
`ReferenceTests` draws six slides that between them use every kind of layer, and compares them with the images in `Tests/MontraTests/References`. The other tests look at single things that are drawn, and would miss a change nobody thought of.

- **Compared by the average colour of cells of 6 by 6 pixels**, each at most 8 levels of 255 off. Edges drawn slightly otherwise average out. Measured: drawing twice on one Mac gives 0; a layer or a text moved by one pixel 35 to 42; an opacity of 0.55 instead of 0.6 9; a 3D device without its conversion from Display P3 87. A shadow's blur of 20 instead of 24 gives 4 and passes. **(test)** That another Mac or macOS stays within it: only one Mac with 27.3 has drawn them.
- **Text has slides of its own**, because system fonts change with macOS: when only those fail after an update, look at them and record them anew.
- **The capture is drawn by the test**, in Display P3 as a screenshot can be, so no app's images are kept and strong colours are covered.

## Device frames

A `device` layer is a whole capture in a frame. A frame is a transparent PNG of a device with an opening for the screen, and **montra measures everything from its transparency**: the opening, the outline that a capture's square corners must stay inside, and the empty margin, which it cuts off so that a layer's size is the device's. So a frame needs no description, and Apple's work as downloaded.

- **montra brings its frames**, in `frames/` in this repo, installed with each build, to `share/montra/frames` next to its `bin`. So a config names a frame and it works on every Mac and in a cloud build. They are beside the binary, not in it, so that one can be added or taken out without touching code. Apple's licence for its bezels doesn't allow redistributing them. The owner knows and accepts that risk (December 2026), as other tools do; if Apple objects, they come out of the repo and its history, and `frames add` still works.
- **An app can keep its own** in `screenshots/frames/`, by file name, so that it travels with the repo. montra downloads none: a build shouldn't depend on another site's files.
- **More can be added on a Mac**, for every app there, to `~/Library/Application Support/montra/frames` (or `MONTRA_FRAMES`), with `montra frames add <file or folder>`, which names each after its file.
- **Of the same name the app's wins**, then the added one, then montra's. A slide that needs a missing one says so.
- **`simple` is always there**, drawn by montra for a capture of any size, with the edge colour and corner radius a layer gives.
- **A frame must match the capture's shape**, or it is an error naming both sizes. One that matches on its side is turned.
- **A device in `montra.json` names its usual frame**; a layer can name another, for a second finish.

## 3D

A `model` layer is a capture on a 3D device, turned and tilted, with a soft shadow on the ground. RealityKit renders it offscreen, straight from the command line, at the size it has on the slide. The layer's box is the device's alone, so rules and placing don't depend on the shadow. One in a [video set](#video-sets) can move.

- **GLB files load directly.** A small reader turns them into RealityKit meshes, with their skin and one animation; no USDZ conversion. Textures are ignored: at a slide's size they only add noise.
- **Screen colours are exact** with an unlit material, tone mapping off and `applyPostProcessToneMap: true`. The other value brightens the capture to suit a tone map that isn't running. RealityKit's output is linear Display P3 and must be converted to sRGB, or strong colours come out dull.
- **Lighting is painted.** RealityKit has no area lights, so the studio's softboxes are bright rectangles in the environment map. The camera and lights stay put and the device turns.
- **Soft shadows are averaged** from many hard ones, each lit from another point of a softbox. The same averaging gives smooth edges. A pass that comes back empty, as a busy graphics processor can, stops the run.
- **No cover glass, and a bezel that reflects nothing.** At some angles the glass mirrored a light and washed out the screen, and any angle is allowed.
- **Two runs give the same pixels** on one Mac. Another Mac's or macOS's may differ slightly, so the system version is part of what a slide is found by.
- **Always the same lens and distance**: a long one, as in product photos. A layer sets only `turn` and `tilt`.

A model needs a description beside it, `<name>.json`: which part is the screen, which parts take the finish (the Camera Control's glass too), which moment of the animation is which pose, which parts to hide. The pose whose screen has the capture's shape is used, so a folding phone needs no setting.

- **montra brings its models** in `models/`, installed and looked for like frames: the app's `screenshots/models`, then those added on this Mac (or `MONTRA_MODELS`), then montra's. `scripts/slim-model.py` leaves only what is drawn: the iPhone went from 25 MB to 1.3 MB.
- iPhone 17 Pro by Ranguel is CC BY 4.0: it may be shared with credit, and `montra models list` prints the line to publish.
- **iPhone Duo by Pikkme Studio** is CC BY 4.0 too. `scripts/duo-model.py` makes it from the author's `.blend`: one of its four phones, with a closed pose, the front camera the file lacks, and the parts named for montra. Sizes, colours and shine were set beside the model used before; the side buttons and antenna lines are where its author put them. Rejected: that earlier model, which [Sketchfab's own licence](https://sketchfab.com/licenses) (2.2) forbids passing on, and CC BY uploads that look like copies of it.
- **A description goes with the model beside it.** A `.glb` alone, added to a Mac earlier, doesn't replace one that has its own description: its parts have other names.
- Blender is not part of montra, not even as an optional export: RealityKit's lighting was preferred side by side, and one renderer is less to maintain.
- A picture takes 2 to 3 seconds, most of it the soft shadow, so that is the first thing to speed up.

## Video

Decided in December 2026 (#47). Recordings (#63), video sets (#64), app previews (#65), motions (#66) and see-through clips (#67), of moving devices too (#74), are built, the rest isn't. Numbers are from trials with Table for Four and Snout on an iPhone 17 Pro simulator, and with a small app that shows the time in each frame.

**montra makes clips, and simple finished videos.** Clips are raw, framed or on a 3D device, still or moving, on a background or see-through. Finished videos have cuts, fades, captions and one music track, because store previews and social clips shouldn't need a second tool. Anything more is the app's own work, in two ways: its tools use montra's clips, and `upload` takes a finished file from anywhere. No code runs inside a scene.

### Recordings
A recording is a capture that moves, and can stand wherever a capture can in a video set. An export writes it too. A screen lists the steps to `record`, after the `steps` that lead there.

- **`simctl io recordVideo`, with montra's own UI test taking the steps.** Smooth enough: about 60 frames a second or more while something moves, in both apps, even on a busy Mac. The longest pauses were 0.2 s, and 0.24 s where Snout opens a page, which it did in both takes. It writes a frame only when the screen changes, so montra writes it again at a constant 60, in H.264, with its colours untouched. A screen in landscape (an iPad, the Duo's inner one) comes on its side with a note to turn it, so it is turned then. H.264 has even sizes only: the Duo's inner screen is 2852 x 2006, one pixel less each way than its images.
- **A recording lists its own `locales`, `devices` and `appearances`**, because it costs a test run each and seldom has to be in all: the first language and appearance unless it says so. `devices` has no first one, so it is asked for.
- **`wait`, `swipe` and `drag` are steps only of `record`.** A still has no use for a wait, and a swipe at a natural speed doesn't stop in the same place each time, which is why `scrollTo` is slow. A still of something half dragged has had no use yet.
- **`{ "drag": …, "to": … }` drags one element to another**, from middle to middle, and holds it there for half a second, so that the target's highlight shows (#71). Works with a SwiftUI `DragGesture` in Table for Four and the example app, on the iPhone and the Duo's inner screen. Its time goes by the length, 0.6 to 1.8 seconds, unless `duration` says otherwise.
- **`press` is how long the finger rests before it moves**, 0.15 seconds unless it says otherwise (#72). What needs a long press first scrolled the page or did nothing with 0.15. Measured on iOS 27.3, mostly one take each: 0.5 seconds was enough for `.draggable`, `.onDrag`, reordering a list (on the Duo's inner screen too) and a `LongPressGesture` of 0.5 before a `DragGesture`. An element that also has a context menu dragged cleanly with 0.5, opened the menu first with 0.7, and only opened it with 1. So the guide says 0.5. Rejected: always resting that long, which slows every drag and can open menus; and a yes or no instead of seconds, since an app can ask for a longer press. A drag that only scrolled is no error: montra can't tell what the app makes of it.
- **A drag moves like a hand**, in a slight curve and slower towards its end, the same for all of them. XCTest's own goes straight at an almost even speed, which the owner found unnatural, and nothing public changes it. So montra's UI test replaces one undocumented method of XCTest in its own process, `moveToPoint:atOffset:`, to add the places on the way. Without that method, a drag is straight. The simulator repeats a place at each joint of such a path, which left 30 new places a second and looked choppy; the runner says how it gets 60. In the example app no frame of a drag repeats then. A Debug build of Table for Four still skipped about 3 of 4 on the iPhone, an optimised one 1 of 3, mostly as the drag begins: that is the app's own.
- **Waits are cut by montra**, with no setting. Between steps the UI test looks for the next element, which takes a second or two. Where the picture is still and nothing is heard, half a second is left, or as long as a `wait` there says. Rejected: cutting by the times of the steps alone, which shows as a jump in an app that always moves, and is heard in one with music. So such an app keeps its pauses. The recording begins half a second before the first tap lands, and ends half a second after the last thing that moved or sounded within 3 seconds of the last step.
- **What changes too faintly to see counts as still** (#99). `simctl` goes on writing frames after an animation, and its encoder draws a few edges in each a little differently, mostly in the status bar. So a menu stayed on for a second or more longer than its `wait`. A frame counts as a change when a block of 16 by 16 pixels differs by more than 6 levels of 255 on average from the last one that counted, so a slow fade adds up. Measured on an iPhone 17 Pro Max with iOS 27.3, one take: about 5 at most on a still screen, and up to 67 while a menu opened or closed. Rejected: comparing with the frame before, which misses slow fades, and the largest difference of a single pixel, which reached 62 on a still screen.
- **A library in the app notes what `simctl` can't**: its sound, and when and where it is touched. The one that every simulator is booted with loads it, because the simulator's own `DYLD_INSERT_LIBRARIES` wins over an app's.
- **Taps can be drawn as a dot, afterwards**, so the app needs no code and one take serves with and without. A tap can land seconds after it was asked for, so the dot goes by the touch the app got. For one that something of the system's took, such as a share sheet, it goes by the first change of the screen. For a drag it follows the touches the app got, not a computed line, from when the app got each: a busy one gets them late, and what it drags moves only then. One frame is added for drawing. It stayed within 10 points of what was dragged, 6 on average (measured in the example app). While the system itself drags something (drag and drop, reordering a list), it takes the touch from the app within about 15 points, but sends it a `UIDragEvent` about 60 times a second until the finger lets go. The class isn't public, and the library only reads the place from it, so without it the dot would stop where the item was lifted. The last of them also stands for the drop, for the check below. The manifest keeps them as the tap's `path`, which older recordings don't have. Without a noted touch a drag has no dot. Swipes get none: the page shows the movement. An export asks for them, and for the sound.
- **A tap whose element is covered stops the run.** XCTest taps whatever is on top and reports nothing: in a trial a whole recording showed a tutorial card instead of the game. Its `isHittable` said yes to every covered button tried: under a card, under a sheet, under a dimmed layer. So the library looks, when the tap lands, whether anything there takes a tap, and whether a plain colour that reaches past the element was painted over it. When in doubt it passes, since a wrong error can't be got round: a cover exactly as large as the element that takes taps itself isn't noticed. What is chosen from a menu isn't checked: the menu lies over everything, and the UI test has just found the item in it. For a drag, anything there that takes one counts too, except a navigation controller's own swipe back, and the target is looked at as well. It is an error only when it was covered both before the drag and at the drop: before, it can still be hidden, and at the drop what is dragged lies over it.
- **Sound is recorded and kept beside the picture**; what uses the recording leaves it out or in. The library listens to whatever feeds the output of the app's `AVAudioEngine`, and shares the place if the app has a tap of its own there. `AVAudioPlayer` and system sounds aren't heard. Not tried: tapping the simulator's sound on the Mac, which would hear everything but needs a permission.
- **Picture and sound share one clock**, the Mac's time since it started. The picture starts within 6 ms of the moment `simctl` says so (two takes, by an app that writes the time in each frame); the 0.05 to 0.1 s measured before were the app drawing. A click and the change of colour it came with were at most 20 ms apart, six times. **(test)** That they agree to the ear.
- **Reduce Motion is off**, unlike for stills.
- **A recording is kept until its recipe or the simulator's model changes, or a new one is asked for** (`--retake`), since no two takes are the same. One from another build of the app gets a warning.
- **The Dynamic Island and the home indicator are in it**, because nothing hides them while `simctl` records. It starts once the indicator that a launch brings up is gone.
- Rejected: slowing the app's animations and speeding up the recording. It changes only some of them, and isn't needed.

### Video sets
A set whose slides have a `duration`. It comes out as one video, `out/<locale>/<set>/<set>.mp4`.

- **Slides follow each other with a cut, or a `fade`** on the one that comes in. A fade overlaps both slides, so the video is that much shorter, and no slide has a time when only a fade shows. All times on a slide count from when it first shows, so moving a slide or changing a fade changes nothing inside it.
- **Most numbers of a layer can be keyframes**, `[[0, -70], [1.2, 18, "easeOut"]]`: seconds, value and easing, which belongs to the key it arrives at. Not the size or width of a type: its lines would break differently on the way. `scale` is for that.
- **`start`, `end` and `fade` say when a layer shows.** Keyframes of `opacity` could too, but then montra wouldn't know how long copy can be read.
- **A recording plays from its layer's `start`**, `from` some seconds into it. Its sound and its tap dots are asked for, as in an export. When it ends early its last frame stays, with a warning and not an error: its length differs by language, and changes with every take.
- **The Dynamic Island needs nothing.** The one of Apple's iPhone 17 Pro frame covers the recording's to within a pixel (measured), and on the 3D model only one shows. `simple` has none, and shows the recording's. **(test)** The Duo's camera.
- **A device keeps its size as it turns.** A still's `width` is that of the turned device, which would make it grow and shrink. In a video set it is that of the device facing the camera, whose distance then stays the same. So the same number looks different in the two. The ground shadow comes in over the first 4 degrees of `tilt`, so that it doesn't pop up.
- **Checks look at what has settled.** Every tenth of a second is laid out without drawing. A layer on its way (more than 1% of the longer side in that time) may cross others and the edges, or wait outside; once it hardly moves, the rules of stills apply. A layer that never shows is an error.
- **Copy too quick to read is a warning**: under a second, or faster than 15 characters a second, 6 in Japanese, Chinese and Korean. That is near what subtitles use, and only a guide.
- **Drawn frame by frame with the same code as stills**, in 30 frames a second unless `rate` is 60. The numbers are written as sRGB, as `simctl` does, so a frame looks like its image. A frame in which nothing changed is used again, and so is a 3D device that only moves across the slide.
- **Encoded at quality 0.99** (#78). At 0.85, which recordings keep, Apple's encoder drops the differences of one level that make up a soft gradient, and leaves flat blocks of 16 pixels with edges one can see. Measured on a dark green radial gradient at 3840 by 2560, as the average jump in error between neighbouring cells of 8 pixels, in levels of 255: 0.18 at 0.85, 0.10 at 0.96, 0.08 at 1, and 0.10 from x264 at CRF 14. On the gradient that `VideoTests` draws, 0.99 and 1 come to the same.
  - **Not 1** (#65): from 0.999 up the encoder writes the profile High 4:4:4 Predictive, at level 5.2 for a preview's size. The store fails such a preview with `MOV_RESAVE_LOWER_LEVEL`. At 0.99 it is High, at level 4.0 for the sizes of iPhone and iPad previews at 30 frames a second, also with a lot of movement.
  - **It costs size**: 2.4 times as much with six screenshots turning over the gradient (8.4 to 20.8 MB for 2 seconds). 0.96 was both larger there and less smooth. That much movement for 30 seconds at 60 frames a second would come to about 580 MB, over the store's 500, which `upload` finds; at 30 frames it is about 310.
  - Rejected: noise before encoding, which the encoder removes at 0.85 and which costs size above it. A lower limit for its quantiser alone, which came to the same as a higher quality. 10-bit HEVC was smoother and smaller (0.07 at 0.85), but doesn't play everywhere an MP4 does, and whether the store takes it wasn't tried.
- **With no hardware encoder free, a video set waits for one**, five minutes at most, before anything is drawn, and then stops with an error (#80). macOS lends out 32 for H.264 at a time (measured), to all programs together, and then quietly gives the software one. That takes no quality, and AVFoundation throws an exception for it, which ended montra.
  - **Recordings take the software one** at once, with a fifth of a bit for each pixel, which looks about like their 0.85. A video set can't: on the gradient that `VideoTests` draws, the jump was 0.47 at any bit rate tried, up to 3 bits a pixel, against 0.20 from the hardware at 0.99. The store would then keep that file.
  - Rejected: asking `canApply` first, since another program took the last encoder in between in a trial. So montra catches the exception, in `MontraObjC`, because Swift can't.
- **It takes minutes for each language** (measured: just under 2 for the example's 9.8 seconds at 1080 by 1920, on a busy Mac, most of it the 3.8 with a 3D device at about a second a frame), so a set has to list its `locales`, and `montra compose`, `run` and `preview` draw only a few frames: three for each slide, or those in `stills`. `montra video` draws the whole, and not one that fails a check. A finished one is found in the store like a slide; `compose` takes away one that is out of date.
- **One music track**, which fades out over a second unless told otherwise. A short one ends early, with a warning. It is never repeated: the seam is heard. Everything is turned down together when it would be too loud for the file.
- **A scene that is the same in every language is drawn once**, and is then one file, which the store gets once. The language counts only where there is text, whose breaks and letters depend on it, or a recording.
- **`store` with a `deviceType`** makes it an app preview, and with a `placement` a header or search video, below.

### Motions
**A motion is a data file**, `motions/swoop.json`, described by `schema/motion.schema.json`: keyframes relative to where the layer ends up, so that it fits any layer, canvas and app, with a duration, a direction and repeats that a layer can change. A layer names it, `"motion": "swoop"`.

- **Times are shares of the duration, and `x` and `y` shares of the canvas.** So a distance of 1 always begins outside the slide, however large the layer is. Rejected: shares of the layer's own size, by which a small one may start in sight.
- **Values go on top of the layer's own**, its keyframes too: places and degrees are added, `scale` and `opacity` multiply. The last key has to leave them as they are, so that a layer always ends up where the set puts it. A slow zoom is written from 0.9 to 1.
- **`direction` turns the path.** Left is the mirror image of right, so `turn` and `rotate` change sides too: phones coming from both sides turn towards the viewer in the same way.
- **It plays from when the layer can be seen**, in a group too, and has to fit in that time, or the layer would never get there. `delay` waits, and `leave` plays it backwards so that it is done when the layer goes. A layer can have several, which add up, each going by the layer's own place and not by what the others do.
- **`play` takes a layer away and back** (#79), as often as wanted: keyframes that say how many seconds into its motion it is at each second of the slide. `[[3, 2.6], [5, 0], [10, 0], [12.6, 2.6]]` is there until 3 s, gone at 5 s, and back at 12.6 s. How steep it is is the speed, and an easing slows its ends. The motion's file knows nothing of it, so any entrance can do it.
  - **Seconds of the motion, not a share from 0 to 1.** `duration`, `delay`, `repeat` and `each` then mean what they always do, in the motion's seconds: they stagger the layers on the way in, and on the way out the last to come is the first to go, at whatever speed. A share needs a whole that all layers agree on, and one more layer that comes later would change the others. The cost: who writes it has to know how long the motion takes, and `check` says so when it is too short.
  - **Several layers share the one of their slide**, `"play"` there and `"play": true` on the motions that follow it. They have to ask, because a phone that floats goes on whatever the others do. Rejected: several timelines with names. A layer that goes at another time writes its own.
  - **`t` and `seconds` stay the motion's own time**, and go back when it does, as with `leave`. A formula that needs the time that always goes on has `now`, the second of the slide: an orbit that keeps turning while its layers fly out and home. A file from before that has a setting or step called `now` keeps its own.
  - **Errors**: with `leave`, which `play` already covers; with a motion that never stops, which has no end to come back to; one that never gets to the motion's end while the layer shows; `true` where the slide has none; and a slide's that nothing follows.
  - Snout's search video written with it, from files without its timeline, gave the same pixels in the 30 moments compared (December 2026).
- **A key can be a formula** (#75), so that others can add effects montra hasn't thought of: `"0.5 + across * cos(angle) - x"`. It knows the time, the layer's centre, which layer of a group it moves (`each`), and the `settings` the file declares, which a layer can change. `let` names steps on the way. Where a formula ends isn't checked: an orbit has no place to end.
- **Formulas are only arithmetic**, read by montra itself: a fixed list of functions, no loops, no clock, and chance that is always the same. So a file from elsewhere can do nothing but move a layer, always ends, and gives the same frame every time. Rejected: JavaScript, which can do all of that and would have to be kept from it; and `NSExpression`, which can call any method of the app.
- **Settings that several motions share are written once, on the slide** (#77): `"settings": { "far": 0.2 }` goes to every motion there that declares that name. A layer's own wins, then the slide's, then the file's. One that no motion declares is an error, since it is most likely misspelt. Rejected: a file of settings or formulas that motions can name, because a motion then needs a second file to travel with it.
- **A setting in a set can be a formula of numbers**, `"tau / 3"`, so that it says where it comes from. Nothing that changes: that is the file's work. An image goes by the number it gives, so writing it another way draws nothing again.
- **A setting can say what it does**, `{ "default": 1, "about": "Times around." }`, which `montra motions list` shows, because who copies a file has nothing else to go by. The unit goes in that text.
- **`check` tries every frame**, and names the first moment at which a formula gives no number, or a size or opacity that can't be.
- **What several layers have to agree on stays in the set.** A formula sees one layer. The order in which layers scattered over a slide should circle it is a setting for each, and what is the same for all a setting of the slide.
- **What it does is part of what an image is found by**, not its name, so an edit draws again.

- **Looked for like frames and models**: the app's `screenshots/motions`, then those added on this Mac, then montra's. Sharing one is copying a file, and promoting one to montra is moving it to `motions/` here. An added one keeps its file name, unlike a frame, because sets go by it.
- **montra starts with none**, so that apps don't look alike. The example app has one to copy.
- **Data, not code**: one from elsewhere can't run anything. What it can't say, such as a new way of drawing, is a video of the app's own.

### App previews
- **Full-screen recordings, cuts, captions and tap dots, without 3D or frames.** Apple asks for only content within the app. It says nothing about frames that we found, but a rejection isn't worth it.
- So a 3D device or a frame in one is a warning, not an error.
- **A video set with a `deviceType` in `store` is one preview.** `order` is one number, its place among the previews, and `poster` the second whose frame stands for it, 5 without it, as at Apple.
- What the store takes (`asc asset-library specs`): 886 by 1920 for iPhones and the Duo, 1200 by 1600 for the 11 and 13-inch iPads, or either on its side; 23 to 30 frames a second; at most 30 seconds and 500 MB; an audio track. Three for each device size and language. Anything else is an error, and montra has the sizes written in it, so `check` finds most of it without drawing.
- **5 to 15 seconds is a warning, not an error.** Apple's page says at least 15, its live specs 5, and `asc` goes by the specs. The store has processed and placed one of 8 seconds; whether review takes it wasn't tried.
- **There is always an audio track**, silent if nothing is heard. `asc`'s own check refuses a file without one, and the store has taken a silent one.
- They come before the screenshots and start by themselves, muted.

### See-through clips
A recording in a frame, on a 3D device or with round corners, with nothing behind it, for a web page or the app's own video tool. An export writes one when `to` ends in `.mov` or `.webm`. The other fields are those of the see-through pictures and of a bare recording.

- **Three formats, because none plays everywhere.** Tried with Remotion 4.0.551 and Chromium 158, in December 2026. The sizes are of 7 seconds of the example app in a frame, 1408 by 2956 at 60 frames a second.

| | Size | Remotion | Chromium | Safari | Needs |
|---|---|---|---|---|---|
| `.webm`, VP9 | 1.3 MB | yes | yes | no, not tried | `ffmpeg` |
| `.mov`, ProRes 4444 | 419 MB | yes, `<Video>` with a decoder to add | no | not tried | nothing |
| `.mov`, HEVC (`"codec": "hevc"`) | 2.4 MB | black instead of see-through | didn't play in the build tried, which has no HEVC | **(test)** Apple says so | nothing |

- **macOS writes no VP9**, so `ffmpeg` makes it from the ProRes. It is looked for before anything is drawn.
- **ProRes and VP9 have straight alpha**: a half see-through red is stored as full red. Other tools take it for that, and showed the premultiplied kind, which Core Graphics draws, too dark. HEVC keeps the premultiplied one, as Apple's players expect. The 8 pixels around what is drawn get its colour too, unseen, or VP9 would mix black into the edge.
- **The sound goes inside**, as in an MP4, if asked. A file beside it was the first idea, but any tool can mute a clip.
- **Sizes are made even** with a see-through row or column, since HEVC and VP9 need it.
- **A 3D device can move** (#74), by the `motion`s a layer names: a page can move, scale and fade a clip itself, but not turn the device in it.
  - **`canvas` is what `x` and `y` are shares of, and the size of the clip.** The device's own place is its middle, and what goes past the edge is cut off. So a motion's file works in a clip as it does on a slide. Rejected: shares of the device's size, which would give the same file two meanings.
  - **Without a canvas the clip is the smallest box with room for every frame**, worked out from the model before any is drawn. The room kept for the ground shadow is part of it, so with a `tilt` the empty edge is wider than around a device that stands still. A motion that goes by `x` or `y` is an error there.
  - **`width` is that of the device facing the camera**, as in video sets, or it would grow and shrink as it turns. Without a motion it stays that of the turned device.
  - **Its outline changes, so the colours around it are worked out for each frame**: 7 ms at 600 by 1300, 48 ms at 1408 by 2956 (measured), little beside drawing it.
  - **Every frame is drawn while it turns**, 60 a second, where one that stands still is drawn again only when its screen changes. One that only moves, and one outside the canvas, isn't. Measured: under a minute for 2 seconds, 360 wide, on a busy Mac.
  - An endless motion that isn't back at its beginning when the clip ends is a warning, because pages repeat clips.
  - `leave`, `play` and `each` aren't there: nobody needed them yet, and `each` is for groups.
- **A 3D device takes 4 minutes for 7 seconds** (measured, 600 wide, on a busy Mac), a frame under one. The store keeps the clip and its first frame.

### Header and search videos
A video set with a `placement` in `store` goes where an image with that `placement` would (#68).

- What the store takes (`asc asset-library specs`): 21:9 at 3840 by 1646, and 3:2 from 1920 by 1280 to 3840 by 2560, not the images' 5244 by 2950; 30 or 60 frames a second, 5 to 30 seconds, 500 MB, sound not required. `check` finds anything else without a connection, the file's size once it is drawn.
- **`poster` is the second whose frame stands for it**, 5 without it, as at Apple. That is in the middle of most animations, so a loop that starts with its finished layout wants 0.
- **It is written without sound**, since people see it muted. Music or a volume in the set is a warning.
- 3840 by 2560 is more than H.264's level 5.2 allows, so the file says level 6. The store has taken such files from Snout's own script.
- Left out until an app needs it: naming a finished file made by another tool.

## Upload

Through [`asc`](https://github.com/rorkai/App-Store-Connect-CLI), behind a provider interface so that Google Play can follow. `montra upload` prints what would change; `--confirm` applies it, then lists what the store holds and compares. It never submits for review. Credentials stay in `asc`; montra neither reads nor stores them.

- **A slot is one store language on one device size.** It ends up with exactly the composed slides, in order: what is already there isn't sent again, and anything else in it is deleted. The plan names what would be deleted. Slots and languages montra has no slides for are left alone.
- **One problem stops everything**, before anything is sent: slides older than what they are made from, a failed check, a size the store doesn't take, more than ten images, a language the store doesn't know, a new one without a name, or a version that is in review or released.
- **A failed upload is carried on by running it again**, since only what differs is sent.
- **A request `asc` sends again is a warning**, because App Store Connect can answer 500 to one that worked, and a second copy can show minutes later. montra doesn't wait for that: it says to run the plan again. The first real upload (450 images, 15 languages, 19 minutes) showed none, checked up to 32 minutes later.
- **montra adds the languages that the config names and the store lacks** (#102), and the plan lists them first. It used to refuse, because offering the app in one more language is the app's decision; a locale's `store` list is where the app says it. None is ever removed, and a Custom Product Page gets none.
  - **The app info and the version have separate languages** in App Store Connect: name, subtitle and privacy addresses in one, the rest in the other. The plan says which of them gets it.
  - **A language is added only when something is sent to it**, so `--locales` and `--only` limit that too. A new one needs a name; when there is none, or `--only` leaves it out, that is a problem before anything is written. Rejected: sending the name all the same, which `--only` said not to.
  - **The app's part goes first**, through `asc metadata push`, which creates a language when it has a name. App Store Connect then makes an empty one in the version, so `asc localizations create` runs with `--if-exists skip`. The other way round the store may take the main language's name. Then montra reads everything again, since images need the new ids, and a stopped run goes on from what is there.
  - **`asc localizations supported-locales`** says which languages the version really has, since `asc metadata pull` leaves out those without a text, and which codes the store knows. A misspelt one (`en`, `de`) would otherwise be tried. It is only asked when one seems to be missing.
  - A warning names what the store asks for before review and the new language doesn't get: description, keywords, support address.
  - **(test)** All that `--confirm` does here has only met the stand-in store. What `asc` does was read in its source (7.18.2).
- **Images, previews, Custom Product Pages and text go together or apart.** Plain `montra upload` covers all that the repo has. `--only images`, `--only previews`, `--only pages`, `--only text` or field names narrow it, since a hotfix often sends only What's New, and then a mistake in anything else doesn't stop it. `--version` is always given: after a submission the project is already on the next one.
- **Header and search images** are sets with `"placement": "header"` or `"search"` in `store`, instead of a `deviceType`. Each place holds one image, and only `placement` says so: the same rules apply otherwise. They live in the app's Asset Library in the store, and a placement puts one on a version's page in one language.
  - **montra knows its own images by their file name**, which ends in the file's MD5: the store keeps that name but tells no checksum. So an image is sent once, whatever languages and versions show it, and from any Mac. One without such a name is somebody else's, and is replaced.
  - **Replacing** swaps the placement, which never leaves the page empty. The store refuses to swap an image for a video or back, so then the old one is taken off first, and the place is empty for a moment. The plan says where. The old image or video stays in the library, where another page may use it; montra never deletes from there.
  - **`asc` waits until the store has processed an image**, but has been seen to give up first. The next run finds it in the library, and says so while it isn't ready instead of sending a copy. One that failed or was rejected is sent again.
  - The sizes are written in montra, because `asc` has them only from the store and `check` works without a connection. Smaller search images, which the store takes too, are refused.
  - Rejected: `asc asset-library manifest`, which plans several languages by itself, but knows what it sent only from a journal file that every Mac would need, and replaces an image only when told its ids.
  - Tried on a real app's draft version: two images sent in 23 seconds, nothing sent the second time, one swapped for another, and one put back from the library. **(test)** Taking a video off for an image has only met the stand-in store.
- **Header and search videos** go to the same places by the rules of images, and are sent like app previews, below: named by what was drawn and the poster, sent first, and placed once the store has processed them. Until then the page keeps what it has. `--only images` covers them, since they stand where an image would. Tried on a real app's draft version, in 15 languages: 13 search videos and one header sent, a search video shared by three languages, videos swapped for others, and nothing sent the second time. **(test)** A poster other than the first frame, and an image and a video taking each other's place, have only met the stand-in store.
- **App previews** go through the library too: `asc asset-library videos upload`, then a placement in the group of that device size.
  - **One upload serves every language that shows it**, known by its name, which ends in a hash of what was drawn and the poster's time. The time is in it because a poster can't be changed once the video is approved, and another page may show the same one. So another poster is another upload.
  - **What was drawn, not the file** (#81). Two files of the same frames differ: in the time they were made, in a number that Apple's encoder counts up by 20 with each video and puts in the first frame, and with sound in how picture and sound take turns, which depends on how busy the Mac is (13 drawings gave 3 different files). So `montra video` hashes every frame before it is encoded, the sound, and what the encoder is told, and keeps that as `drawn` in the layout and the store. Another build of montra draws the video again, but it is only sent when something in it changed. One drawn by an older version has no hash and goes by the MD5 of its file, as all did.
  - **(test)** That another Mac gives the same hash. The encoder no longer matters, but a 3D device is drawn by the GPU, a recording's colours are converted by the system, and another macOS may draw letters and symbols differently. Then it is sent again, which costs only time.
  - Rejected: writing the MP4 anew with fixed times and a fixed order, which works on one Mac but not where the encoder differs. A hash of the inputs and a version of the drawing code: whatever that version misses leaves an old video in the store, and nobody is told.
  - **The poster goes as a frame number**, `HH:MM:SS:FF` in the video's own frames a second. `asc` says that it takes `HH:MM:SS.mmm` too, but Apple refused `00:00:00.000` in the first real upload.
  - **They are sent first and without waiting**, so that the store processes them all at once, and while the images go. That commonly takes 10 to 15 minutes each, and up to 24 hours by Apple's page. montra then looks every 30 seconds for half an hour. If they aren't done it says so and ends with an error, and the next run carries on without sending again.
  - **Ready** means that the store gives the video a specification and a state beyond processing, and its poster frame is complete. A state montra doesn't know counts as not ready, since a wait costs less than a second copy.
  - **A page changes only once all of its previews are ready.** What else is in the slot is then taken off the page, and stays in the library.
  - It needs `ffprobe`, because `asc` looks into the file with it.
  - Rejected: `asc video-previews upload --asset-library`, which can't set the poster and only adds to what is there. The older preview sets, which send a file again for each language, and whose `--replace` empties the slot first. They were deprecated for a while and no longer are in Apple's API (4.6.1), whatever `asc` says; both show the same files: in a real draft a screenshot has the same id in each.
  - Tried on a real app's draft version, in one language, with drawn slides for an iPhone and an iPad: sent, processed in 6 and 9 minutes and placed, nothing sent the second time, a poster changed, and one added in front. A video went from `AWAITING_UPLOAD` to `PREPARE_FOR_SUBMISSION` within seconds, and then only its poster frame was `PROCESSING`, for the rest of the time. The store puts an added preview last, so montra sets the order. Not tried: a recording in one, several languages, and review.
- **Custom Product Pages** (#82) are a `pages` list in `montra.json`: a name, and what goes in the page's screenshots, header and search place. What is left out is left alone, and so is a language the page has and the repo doesn't. montra makes no pages or languages, touches no keywords or texts, and never submits one: those are marketing's decisions.
  - **In one list, not in each set's `store`**, which would repeat a page's order for every device size and spread one page over several files.
  - **Screenshots are those of the version in `--version`**, placed again from the library: a screenshot's id is also its library image's, seen in a real store, where the pages held the ids of an older version's screenshots. A slide is found by the checksum of its drawn file, then by the name montra gave it, so that `--only pages` works for a version on sale, without drawing anything. In a run that also sends the version's images only the checksum counts, since those are about to be replaced. Rejected: always the version on sale, which needs a second upload after each release.
  - **Header and search images and videos** go by the rules above, and share one upload with the version's own.
  - **An approved page gets a new version**, only when something differs, and the plan says so. The approved one stays on sale until the new one is submitted and approved. Only `PREPARE_FOR_SUBMISSION` and `REJECTED` are changed as they are; any other state, also one montra doesn't know, leaves the page alone with a warning.
  - **The pages go last**, after the version's screenshots. montra then reads everything again and compares anew, since a new version has other ids.
  - **(test)** That the store starts a new version with the languages and images of the approved one. If a language is missing montra stops and says so, because one it added would have no texts. Also that the images of an unreleased version can go on a page, and what a page keeps when the version's screenshots are replaced.
  - Tried on a real app with four approved pages: reading and the plan, for screenshots, a header video and search images. Everything `--confirm` does has only met the stand-in store.
- **Text** is one JSON per language in `store/app-store/`, outside `screenshots/` because it isn't about them, and because changing it doesn't make slides old. Another store gets a folder and fields of its own: Google Play has no subtitle or keywords, so there is no common list.
  - **A field is looked up** in the store language's file, then the app locale's, then `default.json`. So one text serves en-US, en-GB and en-AU, and only what differs is written again.
  - **The fields have App Store Connect's names.** Rejected: a text file per field, with fastlane's names. It is nicer for long descriptions, but it is many files, and unlike the slides' copy. `montra text import` takes fastlane's folder in, and only reads it.
  - **They can be all that an app keeps here** (#103): `check` needs a set only when there are no texts, or when `--sets` asks for one. `run` always needs one, and says so before it captures anything.
  - **A field no file has is left alone, and an empty one is an error**, so nothing is ever cleared. One that only some languages have is an error too: it is mostly a forgotten translation. Languages the store has and the repo doesn't are named, never deleted.
  - **The copyright** belongs to the version, so it is only in `default.json`, and goes through `asc versions update`.
  - **Limits are written in montra**, in characters as the store counts them: keywords of 99 Chinese characters, 235 bytes, are in a real store. Apple's reference says bytes and its search page says characters, so montra doesn't check bytes.
  - **Keywords are checked as each language gets them** (#101). A term twice, a space beside a comma and an empty term are problems, though the store takes them: they are never meant, there is one way to correct them, and they cost characters. So is a word from the config's `avoidKeywords`, since the app said so. A term that the name or subtitle has is a warning: Apple says not to repeat those, but what is the same word takes a judgement. Whole words count, except in Japanese, Chinese and Thai, which write no spaces: there the name has to have all of the term. Rejected: finding other forms of a word, such as plurals, which needs a dictionary for each language.
  - **`asc metadata push` gets every language**, read from the store just before, with montra's changes in them. It takes a language missing from its folder for one to delete, and then refuses it all.
  - **A version on sale takes only `--only promotionalText`**, which is all Apple lets change then, and people see it right away.
  - Rejected: `asc migrate import`, which reads fastlane's folders but also uploads the images it finds there.
  - Tried on a real app's 15 languages: reading, the import and the plan. Tried on a real app's draft version, with two languages: seven texts sent, special characters and line breaks kept, one language sent without touching the other, and nothing sent the second time. **(test)** Sending copyright has only met the stand-in store, and a version on sale only `asc`'s dry run.
- App Store Connect keeps 6.9-inch screenshots in its 6.7-inch slot (`APP_IPHONE_67`), so sets for either share it.

## Choices

| Choice | Why | Rejected |
|---|---|---|
| Our own tool | Nothing found covers Duo capture, custom layouts, 3D and a path to Android | fastlane (Snout already replaced its capture; framing is inflexible); app-store-screenshots (an editor app per project, exports from its UI) |
| Swift: a library with a command line on top | One base for slides, 3D, video and a later Mac editor; system fonts and text layout; no browser to install | JavaScript with Chromium and Blender: works today, but video, 3D and an editor would each be a separate stack |
| Rewrite Snout's compositor, using its rules and tests as the guide | It is about 1,200 lines, tied to HTML | Porting it as is |
| Slides as data | Agents and an editor can change them without compiling, and they can be checked | SwiftUI code per app: needs compiling; HTML templates: need a browser |
| Core Graphics for slides | Runs on the CPU, so it can't fail quietly, and two runs match byte for byte | SwiftUI's ImageRenderer: uses the GPU, and once returned a black slide without an error on an overloaded Mac |
| RealityKit for 3D | Seconds rather than more than a minute per image, so video is practical | Hand-written Metal: far more code; Blender only: too slow for video |
| Our own content store, for working files | Knows captures and slides; no extra dependency; APFS clones | Git LFS: keeps every version of files that are remade all the time (it is used for sources); DVC: needs Python and knows neither; symlinks to a shared folder: branches overwrite each other |
| `simctl` and our fold helper | Works today, no extra dependency | AXe: a fallback only |
| JSON config | Safe to run, checked by a schema | A config that is code |

It needs a Mac. iOS capture does anyway.

## Installing

Two ways to get montra: `main`, built on the Mac that uses it, and releases for everyone else, with Homebrew, since 0.12.0.

- **The merge queue installs every landing** with `scripts/install.sh` (`mergeQueue.landed` in `.percolator.json`), so the `montra` that apps call on that Mac is `main`. Before, sessions ran it when they thought of it, and apps used builds that lacked what had landed.
- **Each build has a folder of its own**, `share/montra/builds/<time>-<commit>`, with its frames and models, and the command is a link to one. A montra that is running keeps its files, a failed build changes nothing, and `--back` returns to the one before. The last five stay, and any that still runs. Rejected: replacing the files in place, as it was, which took the frames away from a run for a moment.
- **`main` carries the next release's version**, raised right after a release. So an app that needs something unreleased can say so in `"montra"`, and parallel branches don't fight over the number. Rejected: a new version for each feature.
- **What isn't a release says what it is**: `0.12.0-dev (97d47ce)`, or the folder it was built in. The commit is in a file next to the frames, not in the binary: slides are found by the binary's bytes, so a commit in it would draw every slide again after a change of the docs.

**`scripts/release.sh` makes a release**, on the owner's Mac. Without `--confirm` it shows the plan, the notes and all that is in the way.

- **It releases what `origin/main` is**, without changes, so what was tested can be found again. The tag comes with the GitHub release, as the last step after tests, signing, a smoke run and notarizing: a failure before it leaves nothing to undo. Then the version is raised, on top of what landed meanwhile. That commit goes to `main` directly, not through the merge queue. If it stops there, the next run only raises the version.
- **The smoke run captures with the signed file that people get**, not with another build of it.
- **Each change brings its own note**, a file in `release-notes/next/`, written when it lands, by who still knows what broke. `scripts/release-notes.sh check` runs before `swift test` in the merge queue and stops a change to what people get that has neither a note nor a reason in its commit. A file each, so that parallel branches don't meet in one. After publishing, the commit that raises the version turns them into `release-notes/<version>.md`; what landed during the release waits for the next one. Rejected: notes drafted from commit subjects at release time, which are written for developers and don't say what breaks.
- **Only a version that ends in `.0` may break** a config, a set or a manifest: with a `BREAKS` note the script refuses any other. It can't tell by itself whether something breaks.
- **Tags are plain versions** (`0.12.0`), as in `"montra"`, and a package can ask for them: that pins `MontraTesting`.
- **Local symbols are stripped**: their names hold the path of the folder it was built in, with the owner's user name.
- **A command can't carry its notarization with it**, as an app can: a Mac asks Apple the first time. The script checks that Apple says yes, for up to five minutes: with 0.13.0 the first answer was no, seconds after the notary had accepted it.
- **The notary login is in the login keychain file**, named with `--keychain`. Saved without it, it couldn't be read once the screen had locked in the middle of a release. An App Store Connect key file would work too, but any program can read it.
- **The hardened runtime gets in the way of nothing tried, without any entitlement**: `scripts/smoke.sh`, recordings with sound, Home Screens, slides and a video with a 3D device, on iOS 27.3. What montra loads into apps is loaded inside the simulator, by processes that aren't montra's. The Duo's poses, `upload` and the review page's server weren't tried with it.
- **Homebrew installs that archive** from a tap, `hsousa/homebrew-tap`: `brew install hsousa/tap/montra`. The script writes the whole formula there, with the checksum of what GitHub gives, after publishing and before raising the version, so that a run that stopped in between can go on. It doesn't start while either repo is private, since Homebrew downloads as anyone would. Rejected: `homebrew/core`, for `brew install montra` alone. It wants 225 stars for a project its owner submits, builds from source, and takes only open source, which Apple's frames aren't. Also rejected: the formula in this repo, which needs a `brew tap` with its address first.
- **Apple silicon only.** What montra builds to run inside simulators is arm64 only, and macOS 26, the oldest it runs on, is the last for Intel.

## Going public

Public since 29 December 2026: no app-specific code, `montra` naming in environment variables.

- **`main` can't be force-pushed or deleted**, by anyone, the owner included. GitHub Actions wait for approval on pull requests from outside.
- **MIT**, for all but the frames and the models. The README says what is whose, and a release doesn't start without it and `LICENSE`.
- **The terms of what montra brings were read** (December 2026). Both models are CC BY 4.0 on their pages, without conditions of their own: credit, a link and that they were changed. Apple's page for its bezels names no licence of its own; its marketing guidelines license them to developers for marketing their App Store apps, not to pass on (see [Device frames](#device-frames)). The same guidelines don't allow bezels that are tilted or cropped, nor 3D renderings of Apple's products. That is up to who publishes the pictures, so the README says it.
- **Swift Argument Parser** is Apache 2.0 with an exception for what ends up in a binary, so it needs no notice. The README names it anyway.
- **Nothing comes from fastlane's `SnapshotHelper`**: `MontraTesting` asks the host for its images and works another way.

### Contributions
- **Others open pull requests, the owner's agents land on `main` directly**, through the merge queue. `AGENTS.md` holds for both, with a section only for the owner's agents; an agent tells which it is by whether it may push.
- **GitHub runs `swift test` for pull requests, and at night for `main` when it moved** (`.github/workflows/tests.yml`), on `macos-26`: five to eight minutes once it has a machine. Not on each landing, since the merge queue tests those on the owner's Mac and there can be many in a day. No check is required to merge. Not on `xcode-27`: it had no machine free in three tries in December 2026. `macos-26` has none at times either: the run then fails after 15 minutes without having tested, and the next night tries again.
  - **Tests that write video run on threads of their own** (`.ownThreads`, #95). Swift's pool has a thread for each core, and `AVAssetWriter.finishWriting` needs one to finish: with as many tests waiting for it as there are cores, none ended. Seen on the runner, and the same on the owner's Mac when 18 of 18 threads wait. montra itself doesn't wait on that pool.
  - **`ReferenceTests` fail on macOS 26**: the references are from macOS 27, and `star.fill` is drawn a little otherwise there, 26 levels where 8 are allowed. Text, frames and the 3D device stay within it. So GitHub leaves them out, and only the owner's Mac runs them.
