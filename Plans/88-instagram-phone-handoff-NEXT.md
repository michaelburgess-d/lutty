# Mac to iPhone Handoff, Photos Album and Captions

> **UX overhaul follow-ons (6 Dec 2026):** this plan's remaining UI/UX work is tracked in [74](74-export-and-batch-UI-NEXT.md) as UX-251. See [plan 65](65-ux-foundations-UI-NEXT.md) for the shared patterns.

Make getting finished edits from Lutty on macOS onto an iPhone for posting to Instagram fast and frictionless for **every** account type (Personal, Creator and Business), with zero cloud servers or Meta API keys: native **Share…** (AirDrop), an optional dedicated **Apple Photos album** on Save to Photos, and per-item **Caption & Alt Text** notes with one-click **Copy Caption** (synced to iPhone via Universal Clipboard).

Completes the **Share** item from [NEXT-FEATURES.md](../NEXT-FEATURES.md#next-workflow-additions) and extends [PhotosWorkspace.swift](../Sources/LuttyApp/PhotosWorkspace.swift), [ExportPanel.swift](../Sources/LuttyApp/ExportPanel.swift) and [LibraryStore.swift](../Sources/LuttyApp/LibraryStore.swift).

## Status

Milestone 3 implemented and verified headlessly on `ws2/g-instagram-workflow` (live GUI checks open in [OPEN_ISSUES.md](../OPEN_ISSUES.md)):
- **Core:** `PostNotes.swift` (`InstagramCaptionMetrics`, `PostNotes`, log-redacted descriptions, `carouselSidecarText`, collision-safe atomic `.txt` sidecar writer), `EditHistoryNoteChange` (preserving notes across `Reset Edits`), `Shortcuts` (`.copyCaption`, `.shareLastExport`), and `SettingsRegistry` (`export.photosAlbum` `.addOnly`/`.readWrite`, `export.copyCaptionAfterExport`).
- **App:** Reuses existing `ShareButton.swift` (`NSSharingServicePicker`, single & multi-URL, Quick Export, `.shareLastExport`), `PostNotesSection.swift` (`export.notes` in `LuttySectionRegistry`), Settings › Editing › `Export & Photos` (`settings.editing.export`), `PhotosWorkspace` optional album + `saveBatch`, Carousel **Save All to Photos** + **Copy Caption**, and automatic `.txt` sidecar / auto-copy caption on completion.
- **CLI:** Lock-free `notes get`, undoable `notes set` and `notes clear` (surviving `edit reset`), `--write-caption` on `export run|split|carousel|batch`, and `settings` keys.

## Why

Because Meta's official API blocks personal accounts, cannot save Instagram Drafts and cannot attach native Instagram audio or Story stickers, the dominant real-world workflow on Apple hardware is:

1. Grade and export on the Mac in Lutty.
2. Move the exported still(s), carousel or Reel to the iPhone via **AirDrop** or **iCloud Photos**.
3. Paste the drafted caption and alt text into Instagram on the phone and tap Post.

Today, that handoff has three unnecessary points of friction in Lutty:
- Completed export rows only offer **Save to Photos** and **Show in Finder** — users have to open Finder to AirDrop an export (or a carousel folder).
- **Save to Photos** drops exports into the generic Recents stream, where older capture dates (preserved EXIF) can bury a freshly exported photo months back in the iPhone picker.
- Captions and alt text have nowhere to live beside the graded asset, forcing users to juggle Notes or separate text files.

## Experience

### Where it lives

- **Export Queue (`ExportPanel.swift`) & Quick Export status.** Adds **Share…** (`NSSharingServicePicker`, giving one-click AirDrop, Messages, Mail, etc.) beside **Save to Photos** and **Show in Finder** on every completed export row, plus a group **Share All…** / **Save All to Photos** action on Carousel and Batch export groups.
- **Settings › Editing / Export (`LuttySettingsPanel.swift`) & Photos action menu.** Adds **Save to Photos album** (Off / Recents by default, or a named album such as `"Lutty Exports"` or custom name).
- **Export › Post Notes (`ExportPanel.swift`).** A collapsible `LuttyDisclosure("Post Notes", id: "export.notes", systemImage: "text.quote")` section (collapsed by default per plan 57) holding **Caption** and **Alt Text** fields for the current asset, live Instagram counters, **Copy Caption**, **Copy Alt Text**, and an optional **Export `.txt` sidecar** toggle.
- **No new rail tab.** Everything stays inside Export, Queue and Settings.

### Primary workflow

1. User finishes grading a still, Reel or Carousel in Lutty.
2. In **Export › Post Notes**, user types a caption and alt text (seeing live Instagram character count `0 / 2,200`, hashtag count, and a subtle marker showing where Instagram truncates the preview at ~125 characters).
3. User clicks **Export**.
4. On the completed row (or Carousel group), user clicks either:
   - **Share… → AirDrop** to send the finished file(s) straight to their iPhone, or
   - **Save to Photos** to file them into their configured `Lutty Exports` album (which syncs via iCloud Photos right to the top of Instagram's album picker, regardless of EXIF capture date).
5. User clicks **Copy Caption** (or enables **Copy caption automatically after export** in Settings), switches to their iPhone, and pastes via Universal Clipboard.

### Controls

| Control | Placement | Default | States |
|---|---|---|---|
| Share… | Export Queue done row (`PhotosExportActions`) & Quick Export | Enabled when file exists | Opens native `NSSharingServicePicker` for the exported URL(s) (AirDrop, Messages, Mail, etc.) |
| Save All to Photos / Share All… | Grouped Carousel / Batch export header in Queue | Enabled when ≥ 1 file done | Sends all completed outputs in slide order in one Photos transaction or one AirDrop sheet |
| Photos Destination Album | Settings › Export (and Save to Photos menu) | None (Recents) | None (Recents), `Lutty Exports`, or custom album name |
| Caption | `Export › Post Notes` | Empty | Multi-line text editor with `N / 2,200` counter, hashtag count, and ~125-char fold hint |
| Alt Text | `Export › Post Notes` | Empty | Multi-line text editor with `N / 100` recommended counter (hard IG limit 1,000) |
| Copy Caption / Copy Alt Text | `Export › Post Notes` & Queue context menu | Enabled when non-empty | Copies to `NSPasteboard` (Universal Clipboard) and shows brief `"Copied"` confirmation |
| Write Caption Sidecar | `Export › Post Notes` / Output Settings | Off | Writes `<stem>.txt` beside the exported media when caption or alt text is non-empty |

### Rules and privacy

- **Finished exports only.** Share… and Save to Photos only ever send finished exported file(s), never source RAW/log originals or library files. Failed or cancelled exports never expose Share….
- **Minimal Photos permission.**
  - When **Photos Destination Album** is `None (Recents)`, keep the existing `.addOnly` authorisation path in `PhotosWorkspace.swift:152` so Lutty never asks for read access to the user's Photos library.
  - Only when the user explicitly opts into a named destination album does Lutty request `.readWrite` (explaining why in the Settings detail text: *"Adding to a named album requires Photos library access to find or create the album"*), falling back cleanly to Recents if `.readWrite` is declined.
- **Undoable, persisted notes.** Caption and alt text are committed per-asset edits on `Grade` (or `LibrarySnapshot` item notes), undoable in one step per editing session, preserved across `Reset Edits`? No — decide explicitly: keep `PostNotes` **separate from visual `Reset Edits`** (just like Pick/Reject flags in [NEXT-FEATURES.md](../NEXT-FEATURES.md#quick-workflow-additions)) so resetting a grade never wipes a caption the user spent five minutes writing; provide a dedicated **Clear Notes** action inside `Post Notes`.
- **No PII in logs.** Redact caption and alt-text strings from profiling logs and diagnostic reports (matching `README.md` line 118's rule for overlay text and prompts).

## Design

### Core model (`PostNotes.swift`)

```swift
public struct PostNotes: Equatable, Codable, Sendable {
    public var caption: String = ""
    public var altText: String = ""
    public var isEmpty: Bool {
        caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && altText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

public struct InstagramCaptionMetrics: Equatable, Sendable {
    public let characterCount: Int
    public let remainingCharacters: Int      // 2200 - characterCount
    public let exceedsCaptionLimit: Bool     // > 2200
    public let hashtagCount: Int
    public let exceedsHashtagGuidance: Bool  // > 30 (and soft note > 5)
    public let foldsBeforeEnd: Bool          // > 125 chars or newline before 125
    public let altTextCount: Int
    public let exceedsAltTextLimit: Bool     // > 1000
}
```

- Pure metrics and `.txt` sidecar formatter live in `LuttyCore/PostNotes.swift`, so unit tests and the CLI share the exact same counters and sidecar format.
- **Sidecar format.** UTF-8 plain text written atomically beside the export (`<output-stem>.txt`): caption body first, followed by a blank line and `Alt text: ...` only when alt text is present. Never overwrites existing files without collision-safe naming (`ExportNames`).
- **Native macOS Share bridge (`SharePickerButton.swift`).** Small `NSViewRepresentable` anchor that calls `NSSharingServicePicker(items: urls).show(relativeTo:of:preferredEdge:)` on click, supporting both single URLs and ordered `[URL]` arrays for Carousels.
- **Photos album helper (`PhotosWorkspace.swift`).**
  - When `albumName` is nil/empty: existing `.addOnly` single/batch `PHAssetCreationRequest`.
  - When `albumName` is set: fetch `PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options:)` matching title; inside one `performChanges` block, create the album if absent (`PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle:)`), create asset(s) in order, and add their placeholders to the album.

## Implementation

### New files

- `Sources/LuttyCore/PostNotes.swift` — `PostNotes`, `InstagramCaptionMetrics`, hashtag/character/fold analysis, and atomic `.txt` sidecar writer.
- `Sources/LuttyApp/SharePickerButton.swift` — `NSSharingServicePicker` SwiftUI bridge for single and multi-file export sharing (AirDrop, Messages, Mail, etc.).

### Existing files to change

| File | Change |
|---|---|
| `Sources/LuttyApp/LibraryStore.swift` | Add optional `postNotes: [String: PostNotes]? = nil` on `LibrarySnapshot` (keyed by media path, separate from visual edits so `Reset Edits` preserves captions). |
| `Sources/LuttyApp/PhotosWorkspace.swift` | Add optional `albumName: String?` support and `saveBatch(_:groupID:albumName:jobs:)` for Carousels/Batch; mount `SharePickerButton` inside `PhotosExportActions`. |
| `Sources/LuttyApp/ExportPanel.swift` | Add collapsible `Post Notes` (`export.notes`) section with Caption, Alt Text, live counters, Copy buttons and sidecar toggle; expose **Share…** on done rows and **Copy Caption** in queue context menu. |
| `Sources/LuttyApp/LuttySettings.swift`, `LuttySettingsPanel.swift` | Add **Photos Destination Album** (`None`, `Lutty Exports`, custom) and **Copy caption after export** (default Off) under Settings › Editing / Export. |
| `Sources/LuttyCore/Shortcuts.swift` | Add `.copyCaption` and `.shareLastExport` actions (unassigned by default, palette keywords `"caption"`, `"alt text"`, `"airdrop"`, `"share"`, `"photos album"`). |
| `Sources/LuttyApp/WorkspaceExport.swift` | Write optional `.txt` sidecar after successful export; optionally copy caption to pasteboard when enabled. |
| `Sources/LuttyCLI/WorkspaceOperation+Edit.swift`, `WorkspaceOperation+Export.swift` | Add `notes get|set|clear` workspace commands and `--write-caption` flag on `export run` / `export batch`. |

## CLI contract

```sh
# Read, set or clear per-asset caption and alt text
lutty-cli --workspace "$session" notes set --caption "Golden hour at Arena Cove #pacific" --alt-text "Surf breaking over dark coastal rocks at sunset"
lutty-cli --workspace "$session" notes get
lutty-cli --workspace "$session" notes clear

# Export with caption sidecar file
lutty-cli --workspace "$session" export run out/ --preset instagram-feed --write-caption
```

`notes get` returns `{ "caption": "...", "altText": "...", "metrics": { "characterCount": 34, "remainingCharacters": 2166, "hashtagCount": 1, "foldsBeforeEnd": false, "altTextCount": 47 } }`. `export run --write-caption` reports `"captionSidecar": "/abs/path/out/...txt"` in the receipt when notes are non-empty.

## Verification

- **Unit tests (`PostNotesTests`, `.timeLimit`).**
  - Character counts with multi-scalar emoji and Unicode grapheme clusters (`String.count` matches Instagram's character counting).
  - Caption limit (> 2,200), fold threshold (125 chars and early newline), hashtag extraction (`#tag`, punctuation boundaries, > 30 warning), alt-text limits.
  - Sidecar formatter: caption-only, alt-text-only, both, empty (writes no file), and collision-safe naming.
  - `LibrarySnapshot` round-trip and backwards compatibility when `postNotes` is absent; verify `Reset Edits` leaves `postNotes` intact.
- **CLI scenarios.** Set notes, inspect metrics, export with `--write-caption` on a 64×36 generated still, verify sidecar contents match, verify `edit reset` preserves notes and `notes clear` removes them.
- **GUI & macOS integration check (manual).**
  - Build `LuttyApp`; export a still and a 3-slide Carousel; click **Share…** and confirm the system share sheet lists AirDrop, Messages and Mail, and cancelling changes nothing.
  - Test **Save to Photos** with `album = None` (verifying `.addOnly` flow) and with `album = "Lutty Exports"` (verifying album creation and iCloud Photos appearance on iPhone).
  - Click **Copy Caption** and verify paste on an iPhone signed into the same Apple Account via Universal Clipboard.

## Stages

1. **Share… sheet & Photos album option.** `SharePickerButton.swift`, `PhotosWorkspace.swift` album + batch save, `LuttySettings` preference and `PhotosExportActions` update.
2. **Post Notes (Caption & Alt Text), metrics, sidecars & CLI.** `PostNotes.swift`, `LibraryStore.swift`, `ExportPanel.swift` `Post Notes` section, Copy Caption and CLI `notes` / `--write-caption`.

Size: **M**.

## Not in scope

- Direct publishing to Instagram via Meta Graph API, OAuth login or temporary cloud media hosting.
- Scheduling queues or analytics.
- AI caption/alt-text generation in stage 1 (can be layered later as an explicit opt-in action using the existing OpenRouter client once `PostNotes` exists).

## Risks and open questions

- **Ad hoc signing and Photos permissions.** As noted in [Plans/README.md](README.md#owner-decisions), ad hoc builds can re-prompt for Photos permissions after updates. Keeping `album = None` (`.addOnly`) as the default ensures existing users see no new permission prompts unless they explicitly opt into a named Photos album.
- **Multi-item Carousel captions.** A Carousel has one post caption for the whole set (plus optional per-slide alt text). In stage 2, default Carousel sidecar export to using the first selected item's caption (or a shared folder/batch caption field if added alongside [plan 85](85-instagram-carousel-and-split-panorama-NEXT.md)) and combining per-slide alt texts in order (`Slide 1: ...`, `Slide 2: ...`).
