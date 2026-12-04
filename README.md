# Lutty

Lutty is a native macOS editor for styling stills and video. The SwiftUI app and command-line tool share the same Core Image grading and AVFoundation export pipeline. [DESIGN.md](DESIGN.md) describes the workflow.

## Install on macOS

Lutty requires Apple silicon and macOS 14 or later for releases after v0.3.0. Intel Macs can use the tagged install command in the v0.3.0 release notes. Quit Lutty before updating. [v0.3.0 release notes](https://github.com/michaelburgess-d/lutty/releases/tag/v0.3.0)

```sh
(installer=$(mktemp -t lutty-install) && trap 'rm -f "$installer"' EXIT && curl -fsSL https://github.com/michaelburgess-d/lutty/releases/latest/download/install.sh -o "$installer" && sudo /bin/bash "$installer")
```

The installer verifies the release archive's SHA-256 checksum, signs Lutty ad hoc on your Mac, and installs it in `/Applications`. Open Lutty from Applications when the script finishes. [GitHub releases](https://github.com/michaelburgess-d/lutty/releases)

## Build from source

Requires macOS 14 or later and a Swift 6 toolchain. Release builds target arm64 and use Command Line Tools 27.0, Apple Swift 6.4.0.34.1 and macOS SDK build 26A425. For development, run `Scripts/build.sh core` or `Scripts/build.sh all`, and use `Scripts/test.sh fast` for the default test tier. The test wrapper accepts debug test-runner arguments and keeps build settings fixed. The package script uses `rsvg-convert` from librsvg to build the icon and empty-viewer artwork. The app uses an ad hoc signature for local use.

```sh
./Scripts/build-app.sh
open dist/Lutty.app
```

Maintainers can publish from a clean commit already pushed to GitHub with `./release.sh vMAJOR.MINOR.PATCH`. The script requires an authenticated `gh` CLI and publishes the arm64 app ZIP, its checksum, and the installer. It keeps the signed app in `dist/releases/` and prints the absolute path and an `open` command before uploading.

Lutty starts in **Media**, where you can open a folder, add individual files with ⇧⌘I, or pick an example. The right rail has eight tabs, in this order: Media, Styles, Picture, Audio, Text, Unify, Batch and Export. Click **AI** in the **Media | AI** title to generate media. On the Batch tab, the **Batch | Workflows** title switches between its two pages: **Batch** applies edits to the selection and exports it, and **Workflows** records, edits and runs saved workflows. **Unify** makes a reel and **Export** exports the current file; each has its own rail tab and a plain title. Import styles in **Styles**, or drop media and styles into the window. Styles include built-in looks, LUTs, and the supported subset of Lightroom, RawTherapee, and darktable presets. The style tiles apply each look to a shared sample scene so you can compare their color and contrast. Hover to preview that style on your own media after the delay in Settings → Tools. Use the grave accent key to compare. **Auto** analyzes each still or samples the clip once. For an S-Log3 clip, **Rendering** under Style Adjustments sets the base contrast before any style: Neutral, Standard, or Punchy. Picture exposure, warmth and tint act on the scene light of a log clip, so lowering exposure brings back recorded highlights.

Clips tagged Apple Log use that input for preview, export and Unify, including clips first used in a batch. Saved edits and explicit folder input settings take priority. Choose **HLG / Rec.2020** or **PQ / Rec.2020** in Styles to correct an HDR clip’s transfer interpretation. Choose **View → SDR Viewing** for standard or BT.1886 display.

In **Media**, sort by capture date, duration or size, or group the folder grid by day, event, camera or orientation. Filter by orientation, length, audio, HDR or stored location. Use a group header's checkbox to select or deselect its shown items, or collapse the group. Video tiles show the clip’s duration when it is available. Open **Info** to see the selected file’s capture time, dimensions and other available details.

Media lists reuse capture metadata, including any stored coordinates, from a local analysis cache. Clear the stored records from **Lutty Tools → Empty Analysis Cache**.

Press ⇧⌘C to copy the current item's edits, then ⇧⌘V to paste Styles, Picture and Auto onto selected items. Use ⌥⇧⌘V for **Paste Edits Special**, where you can include Crop, Audio or Text and Watermarks. Press ⌘D to apply the most recently edited item's settings to the selection. The Edit menu and media tile menus offer the same actions. Pasting onto several items takes one undo.

Press ⌘K outside a text field to open the command palette. Search for actions, tabs, styles, recipes, presets, controls, Settings sections, media or recent folders. A control result opens its section and briefly highlights it. Use the arrow keys to move, Return to run, and ⌘Return to run and keep searching. An export preset queues the current item using the configured destination. The palette shows why unavailable actions are disabled. Change its shortcut in Settings → Keyboard.

On a photo, open **Picture → Retouch** or press **H** on Picture. Click inside the crop to heal a spot, or choose **Clone** to copy nearby pixels. Drag the linked source circle to move where the fill comes from, or press **/** for the next match. Use **[** and **]** to change size, **Delete** to remove the selected spot, or **Return** to finish. Spots stay with the photo and support Undo and Automation.

Press **M** over visible footage to add a moment at the playhead. Use **⌥,** and **⌥.** to jump between moments. Drag the handles on a continuous range to resize it, or use its menu to dismiss or delete it. Moments are stored in source time so the timeline can show the parts that remain after cuts. Moment edits support Undo and Automation.

Choose **Import from Photos** in Media or Batch to add photos and clips from the system picker. In Batch, the imported files are added to the selection. Lutty copies the selected representations into its local library. Use **Save to Photos** on a compatible completed export to add a new asset to Apple Photos.

Click **Workflows** in the Batch title or press ⌘8 or ⌘9. The workflow you are editing fills the page: its name, its steps and the last run's results. The inspector holds the saved library, recording, saving and running. Show a source in the preview, press **Record**, and edit it across the app, or choose **Lutty Tools → Record Workflow** from any tab. On Unify the same command records reel changes. Pause from any tab, then inspect, remove, reorder, or record more steps at an insertion point. Save a named workflow or export it as JSON. Preview or apply it to the current file, the selection or the Unify reel, or click **Use in Batch** to choose it in Batch's Apply section. The **Jobs** icon shows active and recent work. Open it to inspect progress, cancel local work, or stop monitoring a remote generation.

Open **AI Generation** with ⌘7 or click **AI** in the Media title. Choose Video, Image, or Clean Up in the right inspector, then enter a prompt and choose a model. The left pane shows saved jobs and previews their local image and video results. In **Settings → AI Generation**, choose up to six models for each task or use the automatic list. Lutty can list available models without a key. Connect OpenRouter to review costs and submit a job. **From gopass** checks `lutty/openrouter-api-key` first, then `openrouter/api-key`, and reads directly from gopass for each authenticated request. Manually entered keys are stored in macOS Keychain. **Budget** sets local spending limits. **Review Cost** shows the provider, price limit and references before submission. The CLI shares budget and job history and supports SVG creation. [CLI generation commands](CLI.md#openrouter-generation)

For connections made before Lutty recorded the credential source, select **From gopass** again or select **Use Saved Keychain Key** for a manually saved key.

The transport, timeline and media selector share one tray across all 12 workspace pages. Lutty has one selection of files, shared by every tab. Click a tile to show it in the preview; this never changes the selection. Use a tile's check badge or Command-click to add or remove it, or Shift-click to add a range. **Select Shown** and **Clear Selection** work from any tab. Search, kind and mark form one library filter for Media, Batch and the tray. While it hides files, the tray shows **Filtered · Clear**. Selected files hidden by a filter stay selected, and the counts say how many. Batch shows the filters, a preview of the current file and a thumbnail grid on the left. Its inspector has three sections. **Selection** sets which files are included and has **Make Reel from Selection**, which adds them to Unify. **Apply** runs Enhance, pastes copied edits, applies a recipe or runs a workflow on every selected file; one Undo reverses it. **Export** exports each selected file with the edits it has now. In Unify, click tiles to add or remove storyboard sources. Clip playback continues between the other tabs. Click or drag the compact playhead to scrub. The speed slider snaps to 0.1×, 0.33×, 1×, 1.5×, 2×, and 3×. Use J/K/L for reverse, pause, and forward playback, Shift-J/L for faster stepped playback, and comma or period to step a frame.

Press **E** or click **Enhance** in Media, Styles, Picture or Audio to run the automatic corrections you have enabled for photos or clips. One Undo reverses the run. Use the result chips to switch an applied correction off or jump to its controls. Colour Off is saved with the edit. Frame and Audio chip opt-outs are saved per file. In Batch, **Apply → Enhance** runs the enabled steps on every selected file together. In Media, **Enhance on Open** opts the folder in. Lutty runs eligible steps on unedited files once per source revision. The background job can be cancelled before it applies its edits.

In **Styles → Source & Recipes**, **Make This My Auto** saves how you adjusted Picture after turning on Source Auto. Lutty matches the offset by input profile and media kind. Use **+ mine** to remove the item's copy or **Update to Current My Auto** to replace it. **Settings → Tools → My Auto** manages strength, removal, and JSON import and export.

Opening **Picture** enters crop editing. Choose an aspect tile, then drag a corner, an edge, or the crop itself. Press Return to apply or Escape to discard. Use 1 to fit, 2 for actual size, and 0 to toggle.

Open **Styles → Style Controls** to adjust the picture. Use Black Point to adjust the deepest shadows, Vibrance to adjust muted colours, Tint to balance green and magenta, and Definition to adjust local contrast. Style Controls also has exposure, brilliance, contrast, highlights and shadows, saturation, warmth, noise reduction, sharpness, and a vignette centred on the delivered frame. In **Styles**, single-click a tile to replace the stack with that style, or double-click to add, hide or show a style while preserving its position and strength. Style Layers appears above the library, with the last-applied layer first. A brush badge marks masked styles, and a crossed eye marks hidden layers. Hover to preview a style over the current stack. Right-click a style and choose **Brush In** to paint it onto a new layer. While brushing, choosing another style changes the active brush layer. Right-click its layer row to change the mask or strength. Choose **Original** to clear the stack. Undo restores the previous layers. Use the layer slider or scroll over a tile to adjust strength. The catalog includes Photo, Artistic, and Cinematic collections. **Auto** measures the selected image or video frame. Balanced corrects exposure and colour casts, Subtle uses half the Balanced adjustment, and Levels stretches the tonal range. Expand the measurement notes to see why a value changed. Sliders stay editable after Auto. Layers can be ordered, masked with a brush, saved to a named recipe, and given glow or film grain. Glow adds bloom around highlights. Grain varies from frame to frame in video and is repeatable in stills.

For a Sony RAW still, **RAW Rendering** offers Camera and Lutty Scene. Lutty Scene and the built-in log renderings apply Contrast, Highlights and Shadows before converting to the display image. Saturation and Vibrance adjust chroma while retaining hue, with a gentler positive Vibrance boost on skin. Glow and Halation draw from bright areas. Grain follows the delivered frame size, beneath text.

On the video timeline, right-click the section strip to cut at that point or use the scissors at the playhead. Double-click a section to delete it, or select it and press Delete. Ripple delete closes the gap by default. Turn it off to leave black video and silence. In **Timeline Sections**, choose **Speed** to set a section's exported speed. Press **Shift-F** to insert a two-second freeze at the playhead, or choose a duration in the menu. The timeline shows the rate or hold duration, and both edits support Undo and Automation. Scroll vertically over the video to change review speed.

Press **Shift-B** or choose **Detect Shots** in **Timeline Sections** to find likely hard cuts in a native video. Click an amber tick to preview the cut. Accept a single suggestion or choose **Accept All** to add the cuts in one undoable edit. A focused tick accepts with Return and dismisses with Delete. Detection runs on-device.

In **Text**, choose a preset for a title, caption, or watermark. Pick a font or alignment from the icon controls, then select and drag the overlay in the preview. Drag a resize handle to scale proportionally. Hold Shift to resize the axes independently. Double-click an overlay to open **Adjust Text**. Right-click the overlay or open its **Text Layers** menu to adjust or delete it. Grab Frame saves or copies the current graded frame at full resolution.

In **Audio**, Loudness Normalize offers Social (−14 LUFS), Podcast (−16 LUFS) and Broadcast (−23 LUFS). Automatic uses Social for YouTube, Instagram and WhatsApp, and Podcast for other destinations. Previously saved normalized edits keep their −16 LUFS target. The manual gain trim lets you adjust the result. Lutty measures each track in its delivery layout and checks transcoded AAC after encoding. Its true-peak ceiling is −1 dBTP, or −2 dBTP at 48 kbps per channel and below. Playback meters show the processed signal. The waveform shows source levels across the edited timeline. Either channel mute silences a mono track.

In **Export**, pick a preset and optionally fit the file to a target size. WhatsApp 480p offers a smaller video option. Custom supports JPEG, transparent PNG, and TIFF for stills, and MP4, MOV, and MKV with H.264 or HEVC for video. ProRes uses MOV. Install FFmpeg and FFprobe for MKV, and configure their paths under Settings → Tools if needed. Files save to `export/` beside the source by default. In **Batch**, select files or picks, apply edits to them, and export to `export-batch/` beside each source. Nothing is added at export time, so the preview shows what each file exports. Quick Export reuses the last export setup. The queue keeps the 40 newest finished jobs, plus up to 40 failures with a file to inspect in Finder. Help has five guided tutorials: **Edit a Video**, **Style a Photo**, **Edit Many at Once** (select, apply and export in Batch), **Record a Workflow** (record once, apply to the selection) and **Make a Reel** (Unify). Starting one of the last three adds its sample files to the library. Batch and Workflows also clear the selection, and Workflows pauses any recording and opens a new draft. Each highlights the control for the next step and ends with a recap. Undo, Redo, History, and Reset Edits sit next to Settings at the bottom of the right rail. Hold an arrow to open history, or use the scope menu to apply an edit from the current tab. On Unify, the rail arrows, Edit menu and keyboard undo and redo the reel. Each slider also has an inline reset for its own value. The Settings pane has a row for Keyboard, Tools, and Appearance, including the Art toggle. Shortcut profiles may be up to 1 MiB. An unreadable profile leaves your current shortcuts in place.

## Unify videos

Open **Unify**, or press ⇧⌘U, to turn many photos, videos or both into one finished MP4. Click media in the browser in the order it should play; each tile shows its number, and **Add Visible in Order** adds everything the search and kind filter show. Pick one of eleven styles: Slideshow, Screensaver, Day Vibe, Night Vibe, Party Vibe, Cinematic, Memories, Noir, Highlights, Before / After and Beat Sync. Each style sets photo duration, clip length, transitions, motion, colour and audio treatment, and every one of those can be changed in the inspector. Choosing a style restores its pacing and transitions. Explicit Before / After and Beat Sync choices carry across styles. Choosing either feature’s own style enables it. Use **Follow Style** to reset one override or the style defaults button to reset both.

The storyboard shows every segment with its start time, duration, look and transition, the total length, and any warnings. Drag a segment onto another, or use its context menu, to change the order while **Order** is set to As selected. Use ⌘F to search the library. Source badges stay consistent between the library and storyboard when title cards are present. The other-folders menu lists selections outside the current folder. Click a segment or move the slider to inspect that frame. In Draft, the slider seeks and the selected segment follows playback. Space toggles playback while the storyboard has focus. At the end, the preview returns to the last source poster. Playing the first draft makes a half-size preview in this app instance’s temporary folder and plays it in place; changing the selection, an edit, the soundtrack or an option discards it. If a source moves, its warning offers Retry and Remove. A failed re-plan marks the previous storyboard out of date and disables playback and export until the plan succeeds. **Export Video…** renders the full-size movie as a background job with progress and **Cancel** in both the inspector and the Jobs tray. When you choose Replace, Lutty confirms the file at the final path and keeps it until the movie is ready. If Lutty detects a different file before replacement, or the volume cannot swap files atomically, it saves under a free sibling name. If a swap completes and Lutty cannot verify both files, it preserves the staging folder and tells you where to inspect the destination and recovery files. A failed or interrupted copy can leave a partial file. Its job row and the quit prompt give you the location to inspect.

Each file's own crop, timeline cuts, text and audio edits are kept. With **Apply the style's look**, the style replaces each file's look; **Keep each file's edits** uses your saved look and adjustments, and the style then only sets pacing, transitions and audio. **Before / After wipe** and **Beat Sync** can be added to any style. Before / After shows an automatic enhancement for files with no edits. Beat Sync needs a soundtrack, and falls back to regular pacing, with a warning, when there is no soundtrack or no steady beat. The command line offers the same styles and options through `lutty-cli unify`; see [CLI.md](CLI.md).

## Command line

```sh
swift run lutty-cli export Samples/Media/Sony-a7IV.ARW /tmp/lutty-photo.jpg --lut Samples/Looks/Warm.cube
swift run lutty-cli export Samples/Media/SLog3-Cine-MovingChart.mp4 /tmp/lutty-video.mp4 --slog3 --lut Samples/Looks/Cool.cube
```

Use `frame` with a JPEG or PNG destination to save a graded frame. The direct `export` command is the legacy JPEG or three-second silent-video path. Use a workspace and `export run --preset` for full-length video with audio and named export settings.

## Samples

- **Sony a7 IV ARW** — camera-original, 14-bit compressed, CC0, from [raw.pixls.us](https://raw.pixls.us/). The fetch script downloads and verifies the original against the archive's SHA-256.
- **S-Log3 / S-Gamut3.Cine moving chart** — a generated CC0 fixture with 10-bit HEVC, neutral patches, color patches, a luminance ramp, and a moving marker. Its encoded channels follow the [Sony technical summary](https://www.sony.jp/ls-camera/knowledge/pdf/TechnicalSummary_for_S-Gamut3Cine_S-Gamut3_S-Log3_V1_00.pdf). It exercises log grading and video transport.
- **Additional examples.** The tray includes three CC0 Lavender videos and a CC0 Sony RX100 V RAW still. The 10-bit Lavender log sample is derived from SDR footage. The fifth example adapts Sarah Stierch’s *Pacific Ocean at Arena Cove* under CC BY 4.0 and retains its stereo surf recording. [Sources and license details](Samples/Extra/README.md)
- **Warm and Cool** — generated CC0 creative 3D LUTs.

Run `Scripts/fetch-samples.sh` for the optional Sony a7 IV RAW parity fixture. Fetch the photographed ColorChecker and camera-original limited-range Sony clip for local verification with `python3 Scripts/fetch-reference-fixtures.py`. The script verifies their checksums in `.build/reference-fixtures`. The Sony clip comes from FFmpeg’s sample server for local testing only. Compare all five references with `LUTTY_REFERENCE_FIXTURES=Samples/reference-fixtures.json Scripts/test.sh media --filter referenceFixturesMatchViewerAndExport`. The manifest includes each source, licence and checksum.

Regenerate the chart and LUTs with `python3 Scripts/generate-samples.py`. This requires FFmpeg with libx265. The macOS app ships without FFmpeg. The generated fixtures are dedicated to the public domain under [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/).

## CLI integration testing

[CLI.md](CLI.md) documents the versioned workspace workflow, command capability inventory, acceptance suites, and optional native screenshots. Build the app and CLI with `Scripts/build-app.sh`. The CLI tests run headlessly unless you opt into native visual coverage.

## Profile app responsiveness

Quit any running copy, then start the rebuilt app from the repository with profiling enabled.

```sh
open -n dist/Lutty.app --args --profiling
```

Reproduce the delay with your usual media and edits. The app writes a local JSON Lines log in `~/Library/Logs/Lutty/`. **Lutty Tools → Reveal Profiling Log** opens its folder. To choose the log file, append `--profile-output /absolute/path/to/new-file.jsonl`.

Events use milliseconds from the start of the profiling session. Trace IDs associate requests with sampled layout, decoding and presentation events. The log includes UI run-loop gaps, render queue and GPU timing, dimensions, and edit counts. It contains no source paths, filenames, overlay text, prompts, or credentials.
