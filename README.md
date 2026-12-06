<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="App/Assets.xcassets/AppIconArtwork.imageset/AppIcon-dark.png">
  <img alt="FastCulli app icon" src="App/Assets.xcassets/AppIconArtwork.imageset/AppIcon-light.png" width="88" height="88">
</picture>

<h1>FastCulli</h1>

<p><b>Sort through your photos fast, with both thumbs.</b><br>
For Apple Photos on your iPhone or iPad, or your own <a href="https://immich.app/">Immich</a> server.</p>

<sub>iPhone &amp; iPad · iOS 17+ · Free and open source (<a href="LICENSE">MIT</a>) · TestFlight beta coming soon</sub>

<br><br>

<img src="docs/screenshots/hero.png" alt="Three FastCulli screens: how culling works, the thumb zones over a photo, and the month overview" width="880">

</div>

<br>

Your camera roll fills up faster than you sort it. **Culling** is going through those photos and deciding quickly what to keep, what to favourite and what to delete. FastCulli makes that quick: you go through your library one month at a time, holding your phone with both hands. One thumb hearts, the other moves on.

<br>

<table>
  <tr>
    <td width="45%" align="center">
      <img src="docs/screenshots/zone-guide.png" alt="The first photo of a month with the thumb zones drawn over it" width="260">
    </td>
    <td width="55%">
      <h3>Thumb zones instead of buttons</h3>
      <p>The whole screen is the control, and each thumb has its job: your left thumb hearts and goes back, your right thumb moves on (left-handed? mirror the zones in Settings). Tap the <b>right half</b> for the next photo, <b>top-left</b> to heart it, <b>bottom-left</b> to go back, <b>swipe up</b> to mark it for deletion, and swipe down to close.</p>
      <p>The first time you open a month, the zones are drawn over the photo, so you learn them in one look.</p>
    </td>
  </tr>
  <tr>
    <td width="55%">
      <h3>One month at a time</h3>
      <p>Your library is split into months, and each one keeps its own progress: what you've looked at, what you hearted and what you marked for deletion.</p>
      <p>Do ten minutes on the bus, close the app, and next week you start exactly where you stopped.</p>
    </td>
    <td width="45%" align="center">
      <img src="docs/screenshots/month-light.png" alt="A month with its progress, filters and photos" width="260">
    </td>
  </tr>
  <tr>
    <td width="45%" align="center">
      <img src="docs/screenshots/immich-home-light.png" alt="Immich mode with a month downloaded for offline culling" width="260">
    </td>
    <td width="55%">
      <h3>Immich, even offline</h3>
      <p>Connect your self-hosted <a href="https://immich.app/">Immich</a> server, pick the months you want, and FastCulli downloads small previews of them. Then cull on a train, on a plane, or anywhere without signal.</p>
      <p>Your hearts go back to Immich the next time you're online, and you can have the previews cleared when a month is done.</p>
    </td>
  </tr>
</table>

### Also

- **Nothing is deleted by surprise.** Photos you mark wait on a review screen. Only after you confirm does iOS move them to Recently Deleted, where they stay for 30 days.
- **No account needed.** Local mode reads Apple Photos directly and doesn't copy your photos.
- **Screenshots pile.** Clear out old screenshots in a few taps.
- **Private.** No analytics, no tracking, no ads. See [`PRIVACY.md`](PRIVACY.md).
- **iPhone and iPad.** Portrait, landscape, Split View and hardware keyboards.

## Get the app

### TestFlight

The public beta isn't open yet. The link and a QR code will be posted here as soon as the first build is approved.

<!--
When the beta is live, replace the paragraph above with:

<a href="https://testflight.apple.com/join/XXXXXXXX">
  <img src="docs/testflight-qr.png" alt="Scan to join the FastCulli TestFlight beta" width="160">
</a>

[Join the beta on TestFlight](https://testflight.apple.com/join/XXXXXXXX)
-->

### Build it yourself

You can install FastCulli on your own iPhone or iPad with Xcode. A free Apple account is enough.

You need a Mac with Xcode 26 or newer and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
git clone https://github.com/dacbreakpoint/fastculli.git
cd fastculli

# Your signing settings stay on your machine (this file is gitignored)
cp Config/Local.xcconfig.example Config/Local.xcconfig
# Set FASTCULLI_BUNDLE_ID (e.g. com.yourname.fastculli) and, optionally, DEVELOPMENT_TEAM

xcodegen generate
open FastCulli.xcodeproj
```

Pick your device in Xcode and press **⌘R**. [`docs/install-on-device.md`](docs/install-on-device.md) goes through it step by step.

## Connecting Immich

FastCulli works with Immich v3.2 and newer. Create an API key with only these permissions:

`asset.read` · `asset.view` · `asset.update` · `asset.statistics`

FastCulli only reads your photos and sets or clears their favourite flag. It has no code that deletes, trashes, archives, uploads or moves anything on your server, and [`Scripts/check-forbidden-endpoints.sh`](Scripts/check-forbidden-endpoints.sh) checks that on every change. A favourite is only removed if you took the heart off yourself.

## Contributing

Contributions are welcome, whether you write the code yourself or with an AI assistant. Start with [`CONTRIBUTING.md`](CONTRIBUTING.md). For security or data-safety problems, please follow [`SECURITY.md`](SECURITY.md) and report them privately.

## License

FastCulli is free and open source under the [MIT License](LICENSE). You can always build, fork and sideload it yourself. If it comes to the App Store one day, it may cost a small amount or have a tip jar to cover Apple's developer fee; the code stays open either way.

FastCulli uses [GRDB.swift](https://github.com/groue/GRDB.swift) (MIT License) for its local database.

<br>

<div align="center">
<sub>Made by <a href="https://www.dacbreakpoint.com">dacbreakpoint</a> · Not affiliated with or endorsed by Immich or Apple</sub>
</div>
