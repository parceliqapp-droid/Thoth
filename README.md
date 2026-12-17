# Thoth

A small native macOS app for Google Chat. Thoth wraps chat.google.com in a SwiftUI
window with a real Mac sidebar of your conversations (direct messages and spaces),
a search box, a unified toolbar, Mac notifications and a Dock badge. Google's own
page shows the conversation, restyled to sit flush inside the window.

## How it works

- `Sources/Thoth/ThothApp.swift` is the whole app: a `WKWebView` that loads
  chat.google.com, plus injected scripts that tidy Google's layout and read the
  conversation list for the native sidebar.
- **User agent:** by Steve's choice, Thoth identifies itself to Google as Safari.
  Google Chat refuses WKWebView's default user agent. This goes against Google's
  policy for embedded web views, so Google could block it at any time.
- Sign-in cookies persist in the app's own WebKit data store (tied to the bundle id
  `com.parceliq.thoth`).
- **Open at Login** is a toggle in the Thoth menu (uses `SMAppService`).

## Build

Needs only Apple's Command Line Tools (no Xcode):

```bash
./build-app.sh
open Thoth.app
```

The script builds a release binary with SwiftPM, assembles `Thoth.app` with its icon
and Info.plist, and ad-hoc signs it.

Without Xcode, SwiftUI's `@State` macro isn't available, so view state lives in the
`ChatStore` object instead.

## Icon

`Resources/Thoth.icns` is drawn by `Resources/icon-src/make-icon.swift` (CoreGraphics).
To redraw it:

```bash
cd Resources/icon-src
swift make-icon.swift icon_1024.png
mkdir Thoth.iconset
for s in 16 32 128 256 512; do
  sips -z $s $s icon_1024.png --out Thoth.iconset/icon_${s}x${s}.png
  sips -z $((s*2)) $((s*2)) icon_1024.png --out Thoth.iconset/icon_${s}x${s}@2x.png
done
iconutil -c icns Thoth.iconset -o ../Thoth.icns && rm -rf Thoth.iconset
```
