<img src="docs/icon.png" width="96" alt="Chocolate icon">

# Chocolate

Keeps your Mac awake until the work is done, even with the lid closed.

Free and open source, for macOS 14 or later. No accounts and no analytics. [See it in action](https://www.chelonelabs.xyz/tools/chocolate).

## Install

With [Homebrew](https://brew.sh): `brew install --cask arizakevin/tap/chocolate` (also adds the `chocolate` command).

Or by hand:

1. Download [Chocolate.zip](https://github.com/arizakevin/chocolate/releases/latest/download/Chocolate.zip) and unzip it.
2. Move Chocolate to your Applications folder and open it.

It's signed and notarized, so macOS opens it without warnings, and it updates itself (Settings › General › Updates). Requires macOS 14 or later.

## Use

- **Click** the cup to keep your Mac awake. Click again to stop.
- **Right-click** it to choose when to stop: after some time, when an app quits, when a process ends, or when the network goes quiet.
- **Lid closed:** turn on *Keep Awake with Lid Closed* in the same menu. It needs a small helper, which you install and allow once in Settings.

In lid-closed mode, sleep comes back on when the battery runs low, the Mac gets too hot, the timer ends, or Chocolate quits.

## More

- **Claude Code:** stays awake while it works and stops when it's done.
- **Automatic rules:** while an app is open, on the power adapter, or with an external display.
- **Terminal and Shortcuts:** for example `chocolate on 90m` or `chocolate run make release`.

## Build it yourself

You need Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen). Lid-closed mode also needs an Apple Development certificate.

```bash
./install.sh
```

This replaces the copy in Applications and starts it. Your own builds don't check for updates. Publishing a release: [docs/RELEASING.md](docs/RELEASING.md).

[Every option, the Claude Code setup and how lid-closed mode stays safe](docs/DETAILS.md)

## Support

If Chocolate helps you, star this repository, [sponsor me on GitHub](https://github.com/sponsors/arizakevin) or [support my work on Ko-fi](https://ko-fi.com/kevinariza). Found a problem? [Open an issue](https://github.com/arizakevin/chocolate/issues).

## License

The code is under the [MIT License](LICENSE). The Chocolate name and icon are not included in it.

Made by [Kevin Ariza](https://www.kevinariza.info) at [Chelone Labs](https://www.chelonelabs.xyz).
