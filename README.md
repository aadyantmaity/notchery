<img src="docs/icon.png" width="96" alt="The Notchery icon">

# Notchery

**31 small tools in the notch of your Mac.** Move the pointer to the notch, choose a tool, and continue with your work.

Everything stays on your Mac. There is no account, no tracking and no internet connection. Notchery is free.

### [Download Notchery](https://github.com/aadyantmaity/notchery/releases/latest/download/Notchery.dmg)

For Macs with Apple silicon (M1 or later) and macOS 26 or later. Your Mac does not need a notch.

| | |
|---|---|
| ![The trim tool with a video and two yellow handles](docs/trim.png) | ![The crop tool with a box on a picture](docs/crop.png) |
| ![The home view with a search field and six categories](docs/home.png) | ![The image converter with an image](docs/images.png) |
| ![The JSON formatter with a formatted example](docs/json.png) | ![The unit converter shows that 26.2 miles are 42.1648128 kilometers](docs/units.png) |

## What you can do

| | |
|---|---|
| **Clipboard** | Find, pin and use again what you copied |
| **Everyday** | Calculator, unit converter, days between dates, word counter, coin flip and dice, QR codes, passwords, random strings, placeholder text, example people |
| **Images** | Convert between JPG, PNG, HEIC and WebP, crop with the mouse, resize, compress, remove the location |
| **PDFs** | Merge, split, compress, rotate, add page numbers |
| **Media** | Convert video, get an MP3 from a video, trim video and sound, record your voice, record your screen |
| **Code** | JSON formatter, JSON to CSV, YAML to JSON, SQL formatter, text comparison, regex tester |

Your original files never change. Notchery always saves a new file in Downloads. You can choose a different
folder in Settings, or in the tool.

## Install

1. [Download Notchery](https://github.com/aadyantmaity/notchery/releases/latest/download/Notchery.dmg) and open the file.
2. Drag Notchery to Applications.
3. Open Notchery from Applications. The settings open the first time.

## How to use it

- **Open it:** move the pointer to the notch, or press Control-Option-N. On a Mac without a notch, use the small pill at
  the top of the screen.
- **Find a tool:** type its name, or choose a category.
- **Use a file:** drag it to the notch, or copy it and press Command-V in the open panel.
- **Get suggestions:** copy something, then open the notch. Notchery shows tools that can use it.
- **Change settings or quit:** right-click the closed notch.

## Questions

**Does Notchery save what I copy?** Not until you turn it on. Open "Clipboard history" and click "Turn on". It then saves
your copies only on your Mac. Notchery ignores passwords that a password manager marks as private.

**Why does macOS ask for permissions?** Some tools need the microphone, the screen or your folders. macOS asks when you
first use such a tool. To allow everything together, click "Set Up All" in Settings.

**I clicked "Don't Allow". What can I do?** Open Settings and click "Turn On…" adjacent to the permission.

**How do I get a new version?** Download it from this page and replace the app in Applications.

## Build it yourself

You must have macOS 26 and Swift 6.2 or later. Xcode is not necessary.

```
git clone https://github.com/aadyantmaity/notchery.git
cd notchery
Scripts/build-app.sh --run
```

## License

You can copy, change and share this code under the [MIT license](LICENSE). Notchery also contains libraries from other
people with their own licenses. [LICENSES.md](LICENSES.md) lists them.
