# montra

Makes your app's App Store page, from files in its repo:

- **Screenshots**: it captures the app's screens in every language and on every device, puts them in device frames or on 3D devices, composes the slides and uploads them. Videos and app previews too.
- **The listing's texts**: name, subtitle, keywords, description, promotional text and What's New, in every language. It checks them, shows how they differ from what is in the store, and sends them.

It is made to be used by a coding agent: you say what the slides should show and judge how they look, and the agent does the rest. Everything it needs is in text files in your app's repo, so it works by hand as well.

*Montra* is Portuguese for shop window. It is a working name.

## Get started

You need a Mac with Apple silicon, macOS 26 or newer and Xcode, and an app that builds for the simulator.

```bash
brew install hsousa/tap/montra
```

### With an agent

In your app's repo, give your agent the skill that montra brings:

```bash
montra skill --install
```

It writes the same skill to `.claude/skills`, for Claude Code, and to `.agents/skills`, for Codex and others. Do you use montra in several apps? Add `--global` to install it once, in your home folder, for all of them.

Then ask for what you want, for example:

> Set up montra in this repo, and make one App Store slide of the home screen in English. Show it to me before you make more.

Or, for the texts:

> Write our App Store listing with montra, in English and German: name, subtitle, keywords, description. Show me the texts before you send anything.

From there, go on in the same way: "add a slide for the search screen", "make the headline shorter in German", "now all languages, on iPhone and iPad". `montra preview` opens a page that redraws the slides as they change, so you can watch.

The agent can show you how the slides and texts differ from what is in App Store Connect, and the skill tells it to upload only when you ask. montra never submits a version for review.

If the skill is in your repo, commit it with your app. After an update of montra, `montra check` says when it is out of date, and the same command replaces it.

### By hand

Build your app for the simulator, then, in its repo:

```bash
montra init --product build/Build/Products/Debug-iphonesimulator/App.app --build scripts/build.sh
montra doctor      # says what is missing, and how to fix it
montra run         # captures one screen, puts it on a slide, and prints the page that shows it
```

`--product` is where your build leaves the app, and `--build` is the command that makes it. [The guide](docs/guide.md#2-start) goes on from here.

## Read on

- [The guide](docs/guide.md): screens, languages, devices, slides, videos, uploading and [the listing's texts](docs/guide.md#listing-texts).
- [`Example/`](Example): a small app set up with montra.
- [The design](docs/design.md): why it is the way it is.
- [Contributing](CONTRIBUTING.md): reporting a bug, or changing something.

## Licence and credits

montra is under the [MIT licence](LICENSE), except for what others made:

- **`models/`** has two 3D models under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), both changed for montra. Whoever publishes pictures of them has to credit them too; `montra models list` prints the lines.
  - ["iPhone 17 Pro"](https://sketchfab.com/3d-models/iphone-17-pro-4541aa8a28324b33a2baaf81d263aaec) by [Ranguel](https://sketchfab.com/Ranguel), without its textures and what isn't drawn.
  - ["iPhone Duo 3D Model"](https://sketchfab.com/3d-models/iphone-duo-3d-model-by-pikkme-studio-d2ca6bff92c141d1b1c5759b19d533e0) by [Pikkme Studio](https://sketchfab.com/stockpikkme), one of its phones, with a closed pose, a front camera and other materials.
- **`frames/`** has [Apple's product bezels](https://developer.apple.com/design/resources/). They are Apple's, and the MIT licence doesn't cover them. Apple's [marketing guidelines](https://developer.apple.com/app-store/marketing/guidelines/) say how they may be used: as they are, not tilted or cropped, for instance. They also don't allow 3D renderings of Apple's products in marketing.
- The command contains [Swift Argument Parser](https://github.com/apple/swift-argument-parser) by Apple, under the Apache License 2.0 with its Runtime Library Exception.

montra isn't made or endorsed by Apple. Apple, iPhone, iPad and App Store are trademarks of Apple Inc., registered in the U.S. and other countries and regions.
