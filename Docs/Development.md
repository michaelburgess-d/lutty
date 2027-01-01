# Start on another Mac

Use an Apple silicon Mac. Allow room for Git, LFS, downloaded models, the build cache and release archives while keeping 20 GB free. A starting budget of 35 GB free is useful. Install Apple Command Line Tools and Homebrew. Check the supported release toolchains in [the build configuration](../Scripts/lutty-dev.toml). Full Xcode is needed for [Lutty Snap](../iPhone/LuttySnap/README.md).

## Clone and verify

```sh
brew install git-lfs librsvg ffmpeg gh
git clone https://github.com/michaelburgess-d/lutty.git
cd lutty
git lfs install --local
git lfs pull
git lfs fsck
git lfs ls-files
Scripts/dev doctor
Scripts/dev check
Scripts/dev build --profile complete
Scripts/dev test
Scripts/dev test cli
```

In the LFS listing a star means the file is present. A dash means a pointer remains. The complete profile packages the app, CLI, models and example pack. Allow internet access for external dependencies and model downloads. Keep the generated sample bundle beside the app. For LAZ surveys install LASzip or PDAL. Additional [burst](../Samples/Bursts.md) and [spatial](../Samples/Spatial.md) fixtures are optional.

## Maintain and release

Read [owner decisions](../DECISIONS.md), [agent instructions](../AGENTS.md), [open issues](OPEN_ISSUES.md) and [roadmaps](../Plans/roadmaps/README.md). Use `Scripts/dev build --profile dev` for routine app changes. Run `Scripts/dev test all`, `Scripts/dev test cli --tier full` and `Scripts/dev test parity` for broad verification.

Set up Git identity and GitHub CLI access on the new machine. Check `gh auth status` and repository write access before publishing. Keep signing identities, credentials, local paths and personal projects outside Git. Grant recording, microphone, Photos and camera permissions when required. The default ad-hoc signature can require renewed permissions.

Use a populated [changelog](CHANGELOG.md) section and a clean, pushed commit. Replace the example version with an unused version. Run `Scripts/dev release local vX.Y.Z --with-cli` for local verification. Only the coordinator publishes with explicit approval using `Scripts/dev release github vX.Y.Z --with-cli`. Verify the release assets and checksums. A network share is a separate destination.

## Preserve work in progress

Check each linked worktree for uncommitted edits. A Git bundle preserves commits and refs. Save uncommitted edits as binary patches and copy untracked files separately. Keep private backups outside the public checkout. Before retiring a Mac, verify the new clone, backup restoration and any personal projects or source media independently.
