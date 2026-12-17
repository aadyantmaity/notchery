<img src="docs/icon.png" width="96" alt="The Notchery icon">

# Notchery

Notchery is a Mac app that lives in the notch. It has 30 tools for text, files, images, PDFs, video and daily tasks. All
work occurs on your Mac. The app has no account, no tracking and no network connections.

| | |
|---|---|
| ![The home view with a search field and six categories](docs/home.png) | ![The image converter with two images](docs/images.png) |
| ![The JSON formatter with a formatted example](docs/json.png) | ![The unit converter shows that 26.2 miles are 42.1648128 kilometers](docs/units.png) |

## Install

You must have a Mac with Apple silicon and macOS 26 or later. On a screen without a notch, the app shows a small pill at
the top center.

1. Download `Notchery.dmg` from the [latest release](https://github.com/aadyantmaity/notchery/releases/latest).
2. Open the file and drag Notchery to Applications.
3. Open Notchery. The settings window opens the first time.

To open the panel, move the pointer to the notch or push Control-Option-N. To get Settings and Quit, right-click the
closed notch. To open the app each time you log in, turn on "Open at login" in Settings.

The clipboard history is on at the start. It stays on your Mac, and you can turn it off in Settings.

## Permissions

Most tools do not need a permission. These permissions are for the other tools:

| Permission | Function | How to allow it |
|---|---|---|
| Microphone | Voice recorder, and sound in screen recordings | Click "Allow" in the question from macOS |
| Desktop, Documents and Downloads | Saves new files adjacent to the originals | Click "Allow" for each folder |
| Screen recording | Screen recorder | Use the switch in System Settings, then reopen the app |
| Clipboard | Suggestions, the Paste button and clipboard history | If macOS blocks it, select "Allow" in System Settings |

To set up all permissions together:

1. Right-click the closed notch and click "Settings…".
2. In "Permissions", click "Set Up All".
3. Answer each question from macOS.
4. If System Settings opens, turn on Notchery. Then click "Continue" in the settings window of the app.
5. If the "Reopen Notchery" button shows, click it.

This is optional. Each tool also asks when you first use it. No app can give permissions to itself, thus macOS always
asks you.

If you refused a permission, click "Turn On…" adjacent to it. System Settings opens at the correct page.

macOS can ask again after you build the app again. The reason is that the local build has no Developer ID signature.

## How to make a release

You must have a Developer ID Application certificate, and a saved profile for `notarytool`.

1. Increase `CFBundleShortVersionString` and `CFBundleVersion` in `App/Info.plist`.
2. Run `SIGN_IDENTITY="Developer ID Application: …" Scripts/build-app.sh release`.
3. Send the app to Apple with `xcrun notarytool submit --wait`. Then run `xcrun stapler staple` on the app.

The user moves the app to the Applications folder before the first start.

## Build

To build the app, you must have macOS 26 and Swift 6.2 or later. Xcode is not necessary.

```
Scripts/build-app.sh [debug|release] [--run]   # makes build/Notchery.app
Scripts/test.sh [module name | App]            # without an argument, it runs all tests
```

The app tests show real panels on the screen for some seconds. To measure memory, speed and layout, run
`DIAGNOSTICS=1 Scripts/test.sh App`. This takes some minutes and prints numbers.

## How to write text

Write all comments and documents in Simplified Technical English (STE):

- Use short sentences, with a maximum of 25 words. In instructions, use a maximum of 20 words.
- Use the active voice and simple tenses. Write instructions as commands.
- Use one word for one meaning. Do not use idioms or contractions.
- Write about one topic in each sentence.

## How to write a module

Change only `Packages/Toolkit/Sources/<Module>` and `Packages/Toolkit/Tests/<Module>Tests`.

- **Write `@ViewState` and not `@State`.** With Command Line Tools, `@State` does not compile on the macOS 27 SDK.
  `#Preview` and other SwiftUI macros also do not compile. You can use `@Observable`, `@Binding`, `@Bindable`,
  `@FocusState` and `@AppStorage`.
- Run the tests with `Scripts/test.sh <Module>`. Do not use `swift test`.
- Return tools from `tools`. `match` runs off the main thread. It must be fast, also for a very large clipboard.
- The app never suggests a tool with a score below 0.5. Use 0.9 or more only when the input is almost certainly correct
  for the tool.
- Put each tool in `ToolPage`. If the tool changes text into text, use `TextTool`.
- The panel has a width of 360 points. Its height increases with the content to 300 points, then the content scrolls.
  The content gets a width of 336 points.
- Give each tool a `summary` of some words. If the tool identifies a type of text, give it an `inputLabel` such as "JSON".
- `start(_:)` runs one time when the app starts, with the shared `ToolkitContext`. Views can read the context from
  `@Environment(ToolkitContext.self)`.
- Views stay in memory for 90 seconds after the panel closes. Stop timers and captures that must not continue.

### Shared parts

`Core` supplies these parts:

| Function | Part |
|---|---|
| A tool that changes text into text | `TextTool` with a `TextToolResult` |
| All other tools | `ToolPage` with controls, content and a footer |
| Choices such as Pretty and Minify | `SegmentedChoice` |
| Text to change or read | `TextBox` |
| File input | `FileDropArea`. It accepts dropped files, pasted files and the file dialog. |
| A list of files | `FileRow` |
| Work on files | `FileJob`, `FileJobContext.write(nextTo:)`, `FileJobStatus` |
| A line about the result, an error, or no content | `StatusLine`, `ErrorRow`, `EmptyState` |
| Copy | `CopyButton`. For passwords, use `concealed: true`. |
| Progress | `Spinner`, `ProgressBar` |
| JSON that keeps its sequence and numbers | `JSONValue` |
| An activity or a pulse in the closed notch | `context.notch.show(_:)`, `pulse()` |
| A panel that stays open during a dialog | `context.notch.hold(_:)` and `release(_:)` |
| Private storage | `context.paths.folder(_:)` |

To import the libraries, use `CLame` in Media, `libwebp` in Images and `Yams` in DevText.
