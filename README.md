# Lutty

**Native macOS studio for styling photos, editing video, building reels, and recording or streaming talks — with full command-line parity.**

Built in Swift and SwiftUI on Core Image, AVFoundation, Vision, and on-device Core ML, Lutty keeps preview and export pixel-identical across both the desktop app and `lutty-cli`.

![Lutty Studio Stage and Visual NLE Timeline](Docs/assets/lutty-studio.png)

## Highlights

- **Per-project workspaces (`.luttyproj`)** — Photo & Video, Reel (Unify), Talk & Composite, and Live Stream projects with continuous auto-save, coherent undo/history, and adaptive navigation.
- **Colour, Styles & Local Masks** — Multi-LUT base stacking, hybrid local masks (Subject, Person, Click/Object tracking via bundled SAM 2.1, Depth via bundled Depth Anything V2, and Brush), 2D RGB colour balance, and RAW/HDR/Log pipelines.
- **Video & Audio Editing** — Multi-lane visual NLE timeline, rational speed ramps and freezes, transitions, animated titles, keyframed motion/FX, stabilisation, loudness normalisation, EQ, and neural speech denoising (RNNoise).
- **Record, Composite & Live Stream** — Synced camera, microphone, and screen capture, interactive Layout Studio, virtual display streaming (`On Air`), and a persistent macOS menu-bar companion with Quick Capture.
- **Automation & CLI Parity** — Reusable edit recipes, visual branching workflows, batch apply, and 318+ scripted commands via `lutty-cli`.

## Install on macOS

Requires **Apple silicon** and **macOS 14 (Sonoma) or later**. Quit Lutty before updating.

```sh
curl -fsSL https://github.com/michaelburgess-d/lutty/releases/latest/download/install.sh | sudo /bin/bash -s
```

The installer verifies the release archive's SHA-256 checksum, ad-hoc signs the bundle locally, and installs `Lutty.app` into `/Applications`. See [GitHub Releases](https://github.com/michaelburgess-d/lutty/releases) for tagged builds and [release notes](Docs/CHANGELOG.md).

## Build from Source

Requires macOS 14+, Swift 6 (Command Line Tools — no Xcode required), and `rsvg-convert` (`brew install librsvg`).

```sh
./Scripts/dev build              # Fast default: builds dist/Lutty.app only (~5-6 s incremental)
open dist/Lutty.app
```

Common developer workflows (configured in [`Scripts/lutty-dev.toml`](Scripts/lutty-dev.toml)):

```sh
./Scripts/dev build --profile complete   # Lutty.app + lutty-cli + bundled Core ML models
./Scripts/dev check                      # All 6 static checks in one pass (~1 s)
./Scripts/dev test                       # Default Swift fast test tier
./Scripts/dev test cli                   # CLI smoke tier (builds lutty-cli on demand)
./Scripts/dev doctor                     # Inspect host toolchain and dependencies
```

## CLI Quick Examples

Every editing, project, and export workflow is scriptable from `lutty-cli` using the same engine as the desktop app:

```sh
# Create a project, import media, enhance, and export a quick H.264 clip
lutty-cli --project Shoot.luttyproj project init --kind edit
lutty-cli --project Shoot.luttyproj media add ~/Movies/clip.mov
lutty-cli --project Shoot.luttyproj edit enhance --apply
lutty-cli --project Shoot.luttyproj export quick ~/Desktop/out.mp4

# Assemble a beat-synced vertical reel from a folder of clips
lutty-cli unify run ~/Movies/trip --style warm --aspect 9:16 --output ~/Desktop/reel.mp4
```

See [`Docs/CLI.md`](Docs/CLI.md) for the complete command reference.

## Documentation

- **[Full User & Feature Guide](Docs/README.md)** — Detailed walkthrough of every tab, project type, and workflow.
- **[CLI Reference](Docs/CLI.md)** — Full `lutty-cli` command reference, JSON contract, and automation examples.
- **[Changelog](Docs/CHANGELOG.md)** — Release history and user-facing highlights.
- **[Architecture & Design](Docs/DESIGN.md)** · **[Design Guide](Docs/DESIGN-GUIDE.md)** — Rendering pipeline, colour management, and UI design system.
- **[Roadmap & Active Plans](Plans/README.md)** · **[Open Issues](Docs/OPEN_ISSUES.md)** — Upcoming work and known issues.
- **[Agent & Contributor Guide](AGENTS.md)** — Build/test rules and repo conventions.
