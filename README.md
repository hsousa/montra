# montra

Turns an app into store screenshots: captures raw screens across devices and locales, puts them in device frames, composes the marketing images, and uploads them. One tool, one config folder per app.

*Montra* is Portuguese for shop window. It is a working name.

**Status:** capture by launch arguments, steps and UI tests, recordings of the app with its sound, device frames, 3D devices, composing, videos, and App Store upload, of images, app previews, header and search videos and the page's texts, work. `Example/` is a small app set up with montra. Start with [the guide](docs/guide.md); [the design](docs/design.md) says why it is the way it is. To report a bug or change something, see [Contributing](CONTRIBUTING.md).

## Licence and credits

montra is under the [MIT licence](LICENSE), except for what others made:

- **`models/`** has two 3D models under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), both changed for montra. Whoever publishes pictures of them has to credit them too; `montra models list` prints the lines.
  - ["iPhone 17 Pro"](https://sketchfab.com/3d-models/iphone-17-pro-4541aa8a28324b33a2baaf81d263aaec) by [Ranguel](https://sketchfab.com/Ranguel), without its textures and what isn't drawn.
  - ["iPhone Duo 3D Model"](https://sketchfab.com/3d-models/iphone-duo-3d-model-by-pikkme-studio-d2ca6bff92c141d1b1c5759b19d533e0) by [Pikkme Studio](https://sketchfab.com/stockpikkme), one of its phones, with a closed pose, a front camera and other materials.
- **`frames/`** has [Apple's product bezels](https://developer.apple.com/design/resources/). They are Apple's, and the MIT licence doesn't cover them. Apple's [marketing guidelines](https://developer.apple.com/app-store/marketing/guidelines/) say how they may be used: as they are, not tilted or cropped, for instance. They also don't allow 3D renderings of Apple's products in marketing.
- The command contains [Swift Argument Parser](https://github.com/apple/swift-argument-parser) by Apple, under the Apache License 2.0 with its Runtime Library Exception.

montra isn't made or endorsed by Apple. Apple, iPhone, iPad and App Store are trademarks of Apple Inc., registered in the U.S. and other countries and regions.
