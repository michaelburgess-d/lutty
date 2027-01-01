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
curl -fsSL https://github.com/michaelburgess-d/lutty/releases/latest/download/install.sh | sudo bash
```

The installer verifies the release archive's SHA-256 checksum, ad-hoc signs the bundle locally, and installs `Lutty.app` into `/Applications`. See [GitHub Releases](https://github.com/michaelburgess-d/lutty/releases) for tagged builds and [release notes](Docs/CHANGELOG.md).

### Examples

Releases with a separate [sample pack](Samples/README.md) download `Lutty-Samples.zip` during installation. The installer verifies the archive against the app, then reuses an intact copy across updates. If the connection drops, the app can still install. Rerun the installer to retry the examples.

## Build from Source

On an Apple silicon Mac running macOS 14 or later, install Apple Command Line Tools and Homebrew. Then run the following in Terminal.

```sh
git clone https://github.com/michaelburgess-d/lutty.git
cd lutty
Scripts/dev setup --build
```

Run `Scripts/dev setup` without `--build` to prepare the checkout only. It installs missing tools with Homebrew, downloads and verifies Git LFS media, and runs diagnostics and static checks. See [Start on another Mac](Docs/Development.md) for options and release management.

Keep `dist/Lutty_Samples.bundle` beside `dist/Lutty.app` for the examples. A source ZIP containing LFS pointers cannot supply the media. Use a Git clone with LFS enabled.

Common developer workflows (configured in [`Scripts/lutty-dev.toml`](Scripts/lutty-dev.toml)):

```sh
./Scripts/dev build --profile complete   # Lutty.app + lutty-cli + bundled Core ML models
./Scripts/dev check                      # All 8 static checks in one pass (~1 s)
./Scripts/dev test                       # Default Swift fast test tier
./Scripts/dev test cli                   # CLI smoke tier (builds lutty-cli on demand)
./Scripts/dev doctor                     # Inspect host toolchain and dependencies
```

## CLI Quick Examples

Every editing, project, and export workflow is scriptable from `lutty-cli` using the same engine as the desktop app:

```sh
# Create a project, add a clip, enhance it and export it
lutty-cli project init Shoot.luttyproj --kind edit
lutty-cli --project Shoot.luttyproj media add ~/Movies/clip.mov
lutty-cli --project Shoot.luttyproj edit enhance
lutty-cli --project Shoot.luttyproj export run ~/Desktop

# Turn some clips into one video cut to the beat
lutty-cli unify run ~/Desktop/reel.mp4 ~/Movies/trip/*.mov --style beat-sync
```

See [`Docs/CLI.md`](Docs/CLI.md) for the complete command reference.

## Repository guide

| Directory | Contents |
|---|---|
| [Sources](Sources/) and [Tests](Tests/) | Shared Swift packages, Mac app, CLI and tests |
| [iPhone/LuttySnap](iPhone/LuttySnap/) | iPhone companion and device checks |
| [Scripts](Scripts/) | Developer commands, installers, release tooling and CLI scenarios |
| [Samples](Samples/README.md) | Example media and provenance. Binary fixtures use Git LFS. |
| [Docs](Docs/README.md) | Current behaviour and known issues |
| [Plans](Plans/README.md) | Feature backlog, [core scenarios](Plans/scenarios/README.md) and [release roadmaps](Plans/roadmaps/README.md) |

## Documentation

- **[Full User & Feature Guide](Docs/README.md)** — Detailed walkthrough of every tab, project type, and workflow.
- **[CLI Reference](Docs/CLI.md)** — Full `lutty-cli` command reference, JSON contract, and automation examples.
- **[Changelog](Docs/CHANGELOG.md)** — Release history and user-facing highlights.
- **[Architecture & Design](Docs/DESIGN.md)** · **[Design Guide](Docs/DESIGN-GUIDE.md)** — Rendering pipeline, colour management, and UI design system.
- **[Release roadmaps](Plans/roadmaps/README.md)** — [v2.3.0](Plans/roadmaps/v2.3.0.md) · [v2.4.0](Plans/roadmaps/v2.4.0.md) · [v2.5.0](Plans/roadmaps/v2.5.0.md)
- **[Feature backlog](Plans/README.md)** · **[Open Issues](Docs/OPEN_ISSUES.md)** — Upcoming work and known issues.
- **[Agent & Contributor Guide](AGENTS.md)** — Build/test rules and repo conventions.
