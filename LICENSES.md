# Third-party code

| Package | Version | License | Function | Type |
|---|---|---|---|---|
| [Yams](https://github.com/jpsim/Yams) | 6.3.0 | MIT (bundles LibYAML, MIT) | YAML to JSON | Swift package |
| [libwebp-Xcode](https://github.com/SDWebImage/libwebp-Xcode) | 1.6.0 | BSD 3-Clause (Google's libwebp) | Writes WebP | Swift package |
| [LAME](https://lame.sourceforge.io) | 3.100 | LGPL 2 or later | Writes MP3 | Separate dynamic library in `Packages/LAME` |

The app contains the texts of these licenses in `Contents/Resources`.

## LAME

The app uses LAME 3.100 without changes. The source code is at <https://lame.sourceforge.io>. Only the file `config.h` is
new, because it replaces the file that `configure` makes. The app includes only the encoder.

LAME is a separate library in `Notchery.app/Contents/Frameworks/libLAME.dylib`. You can replace it with your own build.
macOS refuses a library with a different signature. Thus sign the library and the app again after the change:

```
codesign --force --sign - Notchery.app/Contents/Frameworks/libLAME.dylib
codesign --force --sign - Notchery.app
```
