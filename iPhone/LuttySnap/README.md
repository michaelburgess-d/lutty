# Lutty Snap

The iPhone app: open it, and the newest photo or clip is there with the last look on it, ready to share. The plan is [190](../../Plans/190-lutty-snap-iphone-NEXT.md).

- `Kit/` — the edits, the renderer and what Snap remembers. It has no screens.
- `App/` — Photos, the screens, help and the Action button.
- `Checks/` — a small program that tests `Kit/` without a phone.

It draws and exports with `LuttyCore`, so a photo looks the same here and on the Mac. Don't write a second renderer.

## Without Xcode

```sh
Scripts/snap/check.py            # The rules, then the same pictures made under iOS rules and on the Mac, compared
Scripts/snap/build.py            # The app against iOS rules (needs Xcode's SwiftUI macros)
```

"iOS rules" means Mac Catalyst. It catches calls iOS doesn't have, and the result runs on the Mac. It doesn't replace a phone.

## With Xcode

`xcode-select` stays on Command Line Tools, which Lutty's releases need. Name Xcode only for these commands:

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -project iPhone/LuttySnap/LuttySnap.xcodeproj -scheme LuttySnap -destination generic/platform=iOS \
  -derivedDataPath .build/snap-xcode CODE_SIGNING_ALLOWED=NO -jobs 4 build
```
