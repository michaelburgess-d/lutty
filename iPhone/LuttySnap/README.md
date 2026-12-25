# Lutty Snap

The iPhone app: open it, and the newest photo or clip is there with the last look on it, ready to share. The plan is [190](../../Plans/190-lutty-snap-iphone-NEXT.md).

- `Kit/` — the edits, the renderer and what Snap remembers. It has no screens.
- `App/` — Photos, the screens, help and the Action button.
- `Checks/` — tests for `Kit/`, run on a Mac or on the phone.
- `Screens/` — draws the real screens to PNG files on a Mac.

It draws and exports with `LuttyCore`, so a photo looks the same here and on the Mac. Don't write a second renderer.

## Without Xcode

```sh
Scripts/snap/check.py            # The rules, then the same pictures made under iOS rules and on the Mac, compared
```

"iOS rules" means Mac Catalyst. It catches calls iOS doesn't have, and the result runs on the Mac. It doesn't replace a phone.

## With Xcode

```sh
Scripts/snap/build.py --iphone             # The real app, unsigned
Scripts/snap/screens.py <pictures> <out>   # Every screen as a PNG, without taking focus
Scripts/snap/phone.py --team <team ID>     # Installs it, runs the checks on the phone, and compares with the Mac
```

`xcode-select` stays on Command Line Tools, which Lutty's releases need. The scripts name Xcode only for themselves.
