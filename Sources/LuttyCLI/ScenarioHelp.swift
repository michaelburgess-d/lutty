import Foundation
import LuttyCore

/// Worked command-line examples for whole-job scenarios, reached via `lutty-cli help <topic>` and `lutty-cli help examples`.
enum ScenarioHelp {
    struct Example: Sendable {
        let id: String
        let scenario: String
        let aliases: [String]
        let title: String
        let summary: String
        let text: String
        let commands: [String]

        init(
            id: String,
            scenario: String,
            aliases: [String] = [],
            title: String,
            summary: String,
            text: String,
            commands: [String]
        ) {
            self.id = id
            self.scenario = scenario
            self.aliases = aliases
            self.title = title
            self.summary = summary
            self.text = text
            self.commands = commands
        }
    }

    static let all: [Example] = [
        trimAndSend,
        snapAndSend,
        teachLive,
        flyPickShare,
        shareToPost,
        dayOutToPost,
        oneVideoManyClips,
    ]

    static func matching(_ topic: String) -> Example? {
        let normalized = topic.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return all.first {
            $0.id == normalized
                || $0.scenario.lowercased() == normalized
                || $0.aliases.contains(normalized)
        }
    }

    /// Validates that every command listed in `ScenarioHelp` matches a ready `Command` and parses via `Invocation`.
    static func validateCommands(for guideIDs: Set<String>? = nil) -> [TutorialCheckProblem] {
        var problems: [TutorialCheckProblem] = []
        for example in all {
            if let guideIDs, !guideIDs.contains(example.id) { continue }
            for commandLine in example.commands {
                let rawTokens = splitShellTokens(commandLine)
                guard rawTokens.first == "lutty-cli" else {
                    problems.append(.init(guide: example.id, message: "ScenarioHelp command must start with 'lutty-cli': \(commandLine)"))
                    continue
                }
                var tokens = rawTokens.dropFirst()
                var validPrefix = true
                while let head = tokens.first {
                    if head == "--json" {
                        tokens.removeFirst()
                    } else if head == "--project" || head == "--workspace" {
                        tokens.removeFirst()
                        guard let path = tokens.popFirst(), !path.hasPrefix("--") else {
                            problems.append(.init(guide: example.id, message: "ScenarioHelp command has malformed \(head): \(commandLine)"))
                            validPrefix = false
                            break
                        }
                    } else {
                        break
                    }
                }
                guard validPrefix else { continue }
                guard let spec = Command.match(tokens) else {
                    problems.append(.init(guide: example.id, message: "ScenarioHelp command is unknown: \(commandLine)"))
                    continue
                }
                if spec.status == "planned" {
                    problems.append(.init(guide: example.id, message: "ScenarioHelp command is planned, not ready: \(commandLine)"))
                    continue
                }
                let operands = tokens.dropFirst(spec.nameWords)
                let invocation: Invocation
                do {
                    invocation = try Invocation(spec, tokens: operands)
                } catch let error as CLIError {
                    problems.append(.init(guide: example.id, message: "ScenarioHelp command failed option parsing (\(error.details.1)): \(commandLine)"))
                    continue
                } catch {
                    problems.append(.init(guide: example.id, message: "ScenarioHelp command failed option parsing: \(commandLine)"))
                    continue
                }
                if spec.id == "record plan" {
                    let hasSource = ["camera", "microphone", "display", "window", "app"].contains { invocation[$0] != nil }
                    if !hasSource || invocation["folder"] == nil {
                        problems.append(.init(guide: example.id, message: "ScenarioHelp record plan must pass a source flag and --folder: \(commandLine)"))
                    }
                    if let display = invocation["display"], UInt32(display) == nil {
                        problems.append(.init(guide: example.id, message: "ScenarioHelp record plan --display must be an unsigned integer: \(commandLine)"))
                    }
                } else if spec.id == "camera receive", invocation["seconds"] == nil {
                    problems.append(.init(guide: example.id, message: "ScenarioHelp camera receive requires --seconds: \(commandLine)"))
                }
                if let preset = invocation["preset"], ExportPresetCatalog.definition(for: preset) == nil {
                    problems.append(.init(guide: example.id, message: "ScenarioHelp command has unknown --preset '\(preset)': \(commandLine)"))
                }
                if let target = invocation["target"],
                   !["whatsapp", "whatsapp-hd", "instagram-feed", "instagram-story", "full-size"].contains(target) {
                    problems.append(.init(guide: example.id, message: "ScenarioHelp command has unknown --target '\(target)': \(commandLine)"))
                }
                if let aspect = invocation["aspect"] {
                    if spec.id.hasPrefix("export ") {
                        if !["keep", "set"].contains(aspect) {
                            problems.append(.init(guide: example.id, message: "ScenarioHelp command has unknown --aspect '\(aspect)': \(commandLine)"))
                        }
                    } else if aspect != "original", aspect != "free",
                              FrameCrop(rawValue: aspect) == nil, FrameCrop.parseRatio(aspect) == nil {
                        problems.append(.init(guide: example.id, message: "ScenarioHelp command has unknown --aspect '\(aspect)': \(commandLine)"))
                    }
                }
                if spec.id == "project init", let kind = invocation["kind"],
                   !["edit", "reel", "composite", "stream"].contains(kind) {
                    problems.append(.init(guide: example.id, message: "ScenarioHelp command has unknown --kind '\(kind)': \(commandLine)"))
                }
            }
        }
        return problems
    }

    private static func splitShellTokens(_ line: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inDoubleQuotes = false
        for character in line {
            if character == "\"" {
                inDoubleQuotes.toggle()
            } else if character.isWhitespace && !inDoubleQuotes {
                if !current.isEmpty {
                    result.append(current)
                    current = ""
                }
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    static var topicList: String {
        all.map(\.id).joined(separator: " | ")
    }

    static var overviewHelp: String {
        let body = all.map(\.text).joined(separator: "\n\n")
        return """
        Worked examples — whole jobs in lutty-cli
        Run lutty-cli --json help <name> for machine-readable commands and notes.
        Topics: \(topicList)

        \(body)
        """
    }

    static var overviewGuide: [String: Any] {
        [
            "topics": all.map(\.id),
            "examples": all.map(guide(for:)),
        ]
    }

    static func guide(for example: Example) -> [String: Any] {
        [
            "id": example.id,
            "scenario": example.scenario,
            "title": example.title,
            "summary": example.summary,
            "guide": example.text,
            "commands": example.commands,
        ]
    }

    static let trimAndSend = Example(
        id: "trim-and-send",
        scenario: "S2",
        title: "Trim & Send a Clip",
        summary: "Trim both ends of a clip, apply a look and copy a WhatsApp-sized MP4.",
        text: """
        Trim & Send a Clip (S2) — trim both ends, apply a look and copy it for WhatsApp
        Run lutty-cli --json help trim-and-send for machine-readable steps.

        1. Create a project and select the clip
          lutty-cli project init ./Clip.luttyproj --kind edit
          lutty-cli --project ./Clip.luttyproj media add ./clip.mov
          lutty-cli --project ./Clip.luttyproj media select ./clip.mov

        2. Inspect the clip and trim both ends (positive delta trims the start, negative trims the end)
          lutty-cli --project ./Clip.luttyproj timeline list
          lutty-cli --project ./Clip.luttyproj timeline trim 0 --edge leading --delta 2.0
          lutty-cli --project ./Clip.luttyproj timeline trim 0 --edge trailing --delta -3.0

        3. Apply a look, then export a WhatsApp-sized MP4 and copy it (location omitted by default)
          lutty-cli --project ./Clip.luttyproj look select warm
          lutty-cli --project ./Clip.luttyproj export run ./out --preset whatsapp --scope current --copy

        Sending to WhatsApp
          --copy replaces what is on the clipboard with the finished file: press ⌘V in the chat. Leave it out
          to keep the clipboard. In the app, ⇧⌘E (Copy for WhatsApp) does this step.
          Another route in the app: Export, then Show in Finder on the export card (the MP4 is already
          selected), ⌘C, then ⌘V in the chat. Use Share… for Messages, Mail or AirDrop.

        Variants
          Longer clip: use --preset whatsapp-480p (854 × 480 targeting 16 MB).
          Check the output before handing over: lutty-cli export inspect ./out/clip__whatsapp.mp4
          Remove a middle mistake instead of ends: timeline split START, timeline split END, timeline delete ID.
          iPhone HDR and Sony S-Log3 clips are colour-managed automatically; sideways clips export upright.
          Agents prepare drafts and never send files or delete originals.
        """,
        commands: [
            "lutty-cli project init ./Clip.luttyproj --kind edit",
            "lutty-cli --project ./Clip.luttyproj media add ./clip.mov",
            "lutty-cli --project ./Clip.luttyproj media select ./clip.mov",
            "lutty-cli --project ./Clip.luttyproj timeline list",
            "lutty-cli --project ./Clip.luttyproj timeline trim 0 --edge leading --delta 2.0",
            "lutty-cli --project ./Clip.luttyproj timeline trim 0 --edge trailing --delta -3.0",
            "lutty-cli --project ./Clip.luttyproj look select warm",
            "lutty-cli --project ./Clip.luttyproj export run ./out --preset whatsapp --scope current --copy",
        ]
    )

    static let snapAndSend = Example(
        id: "snap-and-send",
        scenario: "S1",
        aliases: ["s1c"],
        title: "Snap & Send (Sony Photo at the Mac)",
        summary: "Finish the newest Sony photo with a look and WhatsApp size in one command, or style and crop any photo file.",
        text: """
        Snap & Send (S1c) — newest Sony photo, look, crop and WhatsApp JPEG
        Run lutty-cli --json help snap-and-send for machine-readable steps.

        Equipment needed for the camera route: a Sony camera (tested on A7C II) over USB in
        Remote Shoot (PC Remote) or Mass Storage mode, or its card in a reader.

        1. Check the camera or card, then finish the newest photo in one command
          lutty-cli camera detect
          lutty-cli camera latest ./share --look warm --target whatsapp
          It takes the newest photo that isn't rejected. For an iPhone photo, add --from photos or --from iphone.
          Auto Adjust is on for RAW and off for camera JPEGs unless you pass --auto auto (or tone, off; see lutty-cli camera latest --help for all modes).
          Location, serial number, owner name and maker notes are stripped automatically.

        2. Useful camera variants
          WhatsApp HD (4096 px): lutty-cli camera latest ./share --look warm --target whatsapp-hd
          Instagram 4:5 crop:    lutty-cli camera latest ./share --look warm --target instagram-feed
          Newest five-star photo: lutty-cli camera latest ./share --look warm --starred --raw
          From a mounted card:   lutty-cli camera latest ./share --card /Volumes/Untitled --look warm
          One-time Wi-Fi/hotspot setup (USB once on the same network):
            lutty-cli camera receive setup
            lutty-cli camera receive ./incoming --seconds 600
            lutty-cli camera receive off

        3. Without a camera (any photo file on disk, matching the Snap & Send tutorial)
          lutty-cli project init ./Photo.luttyproj --kind edit
          lutty-cli --project ./Photo.luttyproj media add ./photo.ARW
          lutty-cli --project ./Photo.luttyproj media select ./photo.ARW
          lutty-cli --project ./Photo.luttyproj look select warm
          lutty-cli --project ./Photo.luttyproj picture crop --aspect 4:5
          lutty-cli --project ./Photo.luttyproj export run ./share --preset whatsapp --scope current --copy

        Notes
          --copy replaces what is on the clipboard with the finished file: press ⌘V in the chat. Leave it out
          to keep the clipboard. In the app, press ⌘C on the Camera page (⇧⌘K), or ⇧⌘E for a photo open
          in Lutty, then ⌘V in the chat.
          Another route in the app: Export, then Show in Finder on the export card (the JPEG is already
          selected), ⌘C, then ⌘V in the chat. Use Share… for Messages, Mail or AirDrop.
          Agents never delete originals, empty cards or send messages on your behalf.
        """,
        commands: [
            "lutty-cli camera detect",
            "lutty-cli camera latest ./share --look warm --target whatsapp",
            "lutty-cli camera receive setup",
            "lutty-cli camera receive ./incoming --seconds 600",
            "lutty-cli project init ./Photo.luttyproj --kind edit",
            "lutty-cli --project ./Photo.luttyproj media add ./photo.ARW",
            "lutty-cli --project ./Photo.luttyproj media select ./photo.ARW",
            "lutty-cli --project ./Photo.luttyproj look select warm",
            "lutty-cli --project ./Photo.luttyproj picture crop --aspect 4:5",
            "lutty-cli --project ./Photo.luttyproj export run ./share --preset whatsapp --scope current --copy",
        ]
    )

    static let teachLive = Example(
        id: "teach-live",
        scenario: "S6",
        title: "Teach on Zoom or Teams",
        summary: "Run a pre-class check of cameras, microphones, permissions, virtual display readiness and meeting-app steps without going on air.",
        text: """
        Teach on Zoom or Teams (S6) — pre-class check, setup and meeting-app steps
        Run lutty-cli --json help teach-live for machine-readable steps.
        Nothing here goes on air or starts a recording.

        1. Check cameras, microphones, screen targets and macOS permissions before class
          lutty-cli record devices
          Look under permissions for camera, microphone and screen; report only what is missing.

        2. Check Stream output sizes, virtual display support and current configuration
          lutty-cli stream sizes
          lutty-cli stream status
          1080p (1920 × 1080) at 30 fps keeps 14-point code readable in Screen layout (use about 18-point beside a camera).

        3. Get the exact sharing and audio steps for the meeting app
          lutty-cli stream help zoom
          lutty-cli stream help teams
          Also supports meet, slack and other.
          In Zoom, leave "Optimize for video clip" off when sharing code or a screen — turn it on
          only for a full-screen video clip (it can blur small text).

        4. Create a Live Stream project (or check a dry-run recording plan without recording)
          lutty-cli project init ./Class.luttyproj --kind stream --name "Tuesday Class"
          lutty-cli record plan --display 1 --folder ./Sessions --name "Tuesday Class"
          Replace 1 with a display ID from lutty-cli record devices (or pass --camera or --microphone).

        Live keys, rehearsal & fallback (in the app)
          Off-air rehearsal: 1–9 switch layouts, N cycles focus.
          On air from any app: ⌃⌥1–9 layouts, ⌃⌥⇥ Next Focus, ⌃⌥M Mark, ⌃⌥⌫ Redo from Here, ⌃⌥. Stop.
          Voice always goes through Zoom or Teams’ own microphone; mute there, never in Lutty.
          Run the 15-minute rehearsal checklist in Help › Teach on Zoom or Teams with a second device before your first class.
          If anything fails mid-class, click Go Off Air and share your screen directly in Zoom or Teams.
          Agents prepare checks before class and never change anything while on air or start a recording unasked.
        """,
        commands: [
            "lutty-cli record devices",
            "lutty-cli stream sizes",
            "lutty-cli stream status",
            "lutty-cli stream help zoom",
            "lutty-cli stream help teams",
            "lutty-cli project init ./Class.luttyproj --kind stream --name \"Tuesday Class\"",
            "lutty-cli record plan --display 1 --folder ./Sessions --name \"Tuesday Class\"",
        ]
    )

    static let flyPickShare = Example(
        id: "fly-pick-share",
        scenario: "S9",
        title: "Fly, Pick, Share",
        summary: "Copy a flight from a DJI drone or its card, trim it to the best part and copy a WhatsApp-sized MP4.",
        text: """
        Fly, Pick, Share (S9) — copy a flight, trim it, add a look and copy it for WhatsApp
        Run lutty-cli --json help fly-pick-share for machine-readable steps.

        Equipment needed for steps 1 and 2: a DJI drone on a USB data cable, or its card in a reader.
        With any video file on disk, start at step 3.

        1. Find the drone and list the clips from its latest day
          lutty-cli camera detect
          lutty-cli camera card list --kind clip
          The list covers the drone's own storage and its microSD card. .LRF previews are never listed.
          For another day, add --date YYYY-MM-DD here and in step 2.

        2. Copy the chosen clip (the original stays on the drone)
          lutty-cli camera card pull ./flights DJI_0042.MP4
          Replace DJI_0042.MP4 with a name from the list. If both storages hold that name, use its path.
          Stars and Shot Marks are not on a drone, so --min-rating and --marked give E_CARD.

        3. Create a project with the copied clip
          lutty-cli project init ./Flight.luttyproj --kind edit
          lutty-cli --project ./Flight.luttyproj media add ./flights/DJI_0042.MP4
          lutty-cli --project ./Flight.luttyproj media select ./flights/DJI_0042.MP4

        4. Trim to the best part, in seconds, then add a look
          lutty-cli --project ./Flight.luttyproj timeline trim 0 --edge leading --delta 95
          lutty-cli --project ./Flight.luttyproj timeline trim 0 --edge trailing --delta -140
          lutty-cli --project ./Flight.luttyproj look select warm

        5. Export for WhatsApp and copy the file (location and serial number are left out)
          lutty-cli --project ./Flight.luttyproj export run ./out --preset whatsapp --scope current --copy

        Notes
          Do not stabilise a clip the drone steadied (RockSteady or HorizonSteady): it crops the picture
          and can add wobble.
          Hand over the exported file. The copied original still holds the location and serial number.
          --copy replaces what is on the clipboard: press ⌘V in the chat. Leave it out to keep the clipboard.
          In the app, ⇧⌘E (Copy for WhatsApp) does step 5.
          Agents never delete from the drone or send files.
        """,
        commands: [
            "lutty-cli camera detect",
            "lutty-cli camera card list --kind clip",
            "lutty-cli camera card pull ./flights DJI_0042.MP4",
            "lutty-cli project init ./Flight.luttyproj --kind edit",
            "lutty-cli --project ./Flight.luttyproj media add ./flights/DJI_0042.MP4",
            "lutty-cli --project ./Flight.luttyproj media select ./flights/DJI_0042.MP4",
            "lutty-cli --project ./Flight.luttyproj timeline trim 0 --edge leading --delta 95",
            "lutty-cli --project ./Flight.luttyproj timeline trim 0 --edge trailing --delta -140",
            "lutty-cli --project ./Flight.luttyproj look select warm",
            "lutty-cli --project ./Flight.luttyproj export run ./out --preset whatsapp --scope current --copy",
        ]
    )

    static let shareToPost = Example(
        id: "share-to-post",
        scenario: "S3",
        title: "Turn a Share into a Post",
        summary: "Reopen the project behind a clip you sent, crop a virtual copy to 9:16, set a cover and caption and export a Reel.",
        text: """
        Turn a Share into a Post (S3) — new shape, cover and caption from an edit you already made
        Run lutty-cli --json help share-to-post for machine-readable steps.

        1. Open the project the clip was sent from, and keep that version unchanged
          lutty-cli --project ./Clip.luttyproj media list
          lutty-cli --project ./Clip.luttyproj media copy create --name Post --file ./clip.mov
          lutty-cli --project ./Clip.luttyproj media select COPY_FILE
          Replace COPY_FILE with the copy's file from the create reply. The copy starts with the same trim and look.

        2. Crop to 9:16 and check it
          lutty-cli --project ./Clip.luttyproj picture crop --aspect 9:16
          To move the crop, use --rect X,Y,W,H. Look at the result before exporting.

        3. Set the cover and the caption
          lutty-cli --project ./Clip.luttyproj edit reel-cover --time 2.5
          lutty-cli --project ./Clip.luttyproj notes set --caption "Saturday at the farm"

        4. Export the Reel with its cover and caption beside it
          lutty-cli --project ./Clip.luttyproj export run ./post --preset instagram-reel --scope current --export-cover --write-caption

        Variants
          Feed: picture crop --aspect 4:5, then --preset instagram-feed (photo or video).
          Story: --preset instagram-story (photo or video, 9:16).
          Leave out --export-cover for these: covers are for Reels.
          Check a finished file with lutty-cli export inspect FILE.

        Notes
          Work from the original in the project, never from the smaller file that was sent.
          Agents draft the caption for approval, and never post or send anything.
        """,
        commands: [
            "lutty-cli --project ./Clip.luttyproj media list",
            "lutty-cli --project ./Clip.luttyproj media copy create --name Post --file ./clip.mov",
            "lutty-cli --project ./Clip.luttyproj media select COPY_FILE",
            "lutty-cli --project ./Clip.luttyproj picture crop --aspect 9:16",
            "lutty-cli --project ./Clip.luttyproj edit reel-cover --time 2.5",
            "lutty-cli --project ./Clip.luttyproj notes set --caption \"Saturday at the farm\"",
            "lutty-cli --project ./Clip.luttyproj export run ./post --preset instagram-reel --scope current --export-cover --write-caption",
        ]
    )

    static let dayOutToPost = Example(
        id: "day-out-to-post",
        scenario: "S4",
        title: "From a Day Out to a Post",
        summary: "Pull photos from a Sony card or Apple Photos, cull bursts, match colour to a chosen shot and export a numbered 4:5 carousel.",
        text: """
        From a Day Out to a Post (S4) — bring photos in, cull, match their look and export a carousel
        Run lutty-cli --json help day-out-to-post for machine-readable steps.

        Equipment needed for step 1: a Sony camera or card in a reader, an iPhone on a cable, or Apple Photos.
        With photos already in a folder on disk, start at step 2.

        1. Pull the day's photos without touching originals
          lutty-cli camera detect
          lutty-cli camera card pull ./day-out --date 2026-12-22
          lutty-cli photos fetch ./day-out --from photos --since 2026-12-22
          For an iPhone on a cable, pass --from iphone to photos fetch.

        2. Create a project, open the folder and run Cull analysis
          lutty-cli project init ./DayOut.luttyproj --kind edit
          lutty-cli --project ./DayOut.luttyproj media open ./day-out
          lutty-cli --project ./DayOut.luttyproj media cull analyze --scope all
          lutty-cli --project ./DayOut.luttyproj media cull auto-pick
          Use media cull reject-flagged --blurry --utility to reject blurred shots and screenshots,
          and media mark pick or reject on individual files.

        3. Give one hero shot a look and match the other five-star shots to it
          lutty-cli --project ./DayOut.luttyproj media select ./day-out/DSC00012.ARW
          lutty-cli --project ./DayOut.luttyproj look select warm
          lutty-cli --project ./DayOut.luttyproj grade match apply --reference ./day-out/DSC00012.ARW --scope picked
          Replace DSC00012.ARW with your chosen hero shot. Pass --reference-mode light to match light only.

        4. Export a numbered 4:5 carousel (location left out by default)
          lutty-cli --project ./DayOut.luttyproj export carousel ./post --scope picked --frame 4:5 --number-prefix on
          Pass --files-from ./slide-order.txt (one file path per line) to export in a chosen slide order.
          4:5 Feed supports both photos and short videos in the same carousel.

        Variants
          Reel from the same five-star shots (spawn a Reel project first, then render):
            lutty-cli --project ./DayOut.luttyproj project spawn ./DayOutReel.luttyproj --kind reel --scope picked
            lutty-cli --project ./DayOutReel.luttyproj unify run ./post/day-out.mp4 --scope all --style highlights
          WhatsApp copy of one file: lutty-cli --project ./DayOut.luttyproj export run ./share --preset whatsapp --scope current --copy
          In the app, click Style N Photos in Cull for Style & Send (M Match Light, ⌥←/⌥→ reorder, 1/2/3 turn Files, Carousel and Reel on or off, ↩ Export).

        Agent hand-off
          Inspect media cull proof MEMBER proof.png before using media cull develop MEMBER merged.tiff.
          Keep the full-size result on disk. Repeat --pick in slide order, --alternative for other choices,
          and --source N=PATH for every original contributing to slide N (starting at 1).
          lutty-cli draft shoot Evening --asked "Night carousel" --decided "Clean sky and sharp faces" --pick merged.tiff --source 1=a.ARW --source 1=b.ARW --alternative city.jpg
          lutty-cli draft replay Evening --replace merged.tiff --with city.jpg --warmth 0.2
          Replay reads saved picks and edits into a new draft for review. Warmth sets a value from -1 to 1.
          Use draft replay Evening alone to repeat the saved edit. Keep originals and developed files available.
          For recovery, save the proof with --save-recipe burst.json, develop with --recipe burst.json,
          then add --recipe 1=burst.json to draft shoot with all contributing --source entries.
          draft replay Evening --recover-missing DIR rebuilds missing TIFF or HEIC merges in an existing folder.
          Agents never upload, send, post or delete originals.
        """,
        commands: [
            "lutty-cli camera detect",
            "lutty-cli camera card pull ./day-out --date 2026-12-22",
            "lutty-cli photos fetch ./day-out --from photos --since 2026-12-22",
            "lutty-cli project init ./DayOut.luttyproj --kind edit",
            "lutty-cli --project ./DayOut.luttyproj media open ./day-out",
            "lutty-cli --project ./DayOut.luttyproj media cull analyze --scope all",
            "lutty-cli --project ./DayOut.luttyproj media cull auto-pick",
            "lutty-cli --project ./DayOut.luttyproj media select ./day-out/DSC00012.ARW",
            "lutty-cli --project ./DayOut.luttyproj look select warm",
            "lutty-cli --project ./DayOut.luttyproj grade match apply --reference ./day-out/DSC00012.ARW --scope picked",
            "lutty-cli draft shoot Evening --asked Carousel --decided Sharp --pick merged.tiff --source 1=a.ARW --source 1=b.ARW --alternative city.jpg",
            "lutty-cli draft replay Evening --replace merged.tiff --with city.jpg --warmth 0.2",
            "lutty-cli --project ./DayOut.luttyproj export carousel ./post --scope picked --frame 4:5 --number-prefix on",
        ]
    )

    static let oneVideoManyClips = Example(
        id: "one-video-many-clips",
        scenario: "S5",
        title: "One Video from Many Clips",
        summary: "Trim clips to their best parts, plan a Reel with a template, reorder or swap clips, set transitions and sound, and export one MP4.",
        text: """
        One Video from Many Clips (S5) — trim clips, build a Reel, swap a shot and export one MP4
        Run lutty-cli --json help one-video-many-clips for machine-readable steps.

        1. Create a Reel project and add your clips
          lutty-cli project init ./Reel.luttyproj --kind reel
          lutty-cli --project ./Reel.luttyproj media add ./clip1.mov ./clip2.mov ./clip3.mov

        2. Trim a clip to its best part (trims carry straight into the Reel)
          lutty-cli --project ./Reel.luttyproj media select ./clip1.mov
          lutty-cli --project ./Reel.luttyproj timeline trim 0 --edge leading --delta 2.0
          lutty-cli --project ./Reel.luttyproj timeline trim 0 --edge trailing --delta -3.0
          Or find and keep highlights with media moments analyze and media moments keep-only.

        3. Check available templates and preview the Reel plan
          lutty-cli --project ./Reel.luttyproj unify styles
          lutty-cli --project ./Reel.luttyproj unify plan ./clip1.mov ./clip2.mov ./clip3.mov --style highlights
          Clips play in the order you pass them.

        4. Reorder or swap a clip, pass transition and sound options, and export one MP4
          lutty-cli --project ./Reel.luttyproj unify run ./out/day-out-reel.mp4 ./clip1.mov ./clip3.mov ./clip4.mov --style highlights --options-file ./reel-options.json
          Put transition, audio (original sound, normalise loudness, noise reduction, soundtrack) or canvas
          choices in ./reel-options.json. Leave out --options-file to use the template's defaults.

        5. Check the finished file before handing over
          lutty-cli export inspect ./out/day-out-reel.mp4

        Notes
          Swapping a clip replaces it in the file list (or pass --files-from ./order.txt); originals are never deleted.
          Reels do not accept clips with speed changes: undo retiming first, or export the clip and add the exported file.
          In the app, press ⌘6 for Reel, drag shots or click Earlier/Later, press ⌫ to remove and click another clip in the Media Tray.
          For WhatsApp, copy the finished MP4 from Finder and press ⌘V in the chat (or re-open it and press ⇧⌘E if it is over 16 MB).
          Agents prepare drafts and never delete originals or send files.
        """,
        commands: [
            "lutty-cli project init ./Reel.luttyproj --kind reel",
            "lutty-cli --project ./Reel.luttyproj media add ./clip1.mov ./clip2.mov ./clip3.mov",
            "lutty-cli --project ./Reel.luttyproj media select ./clip1.mov",
            "lutty-cli --project ./Reel.luttyproj timeline trim 0 --edge leading --delta 2.0",
            "lutty-cli --project ./Reel.luttyproj timeline trim 0 --edge trailing --delta -3.0",
            "lutty-cli --project ./Reel.luttyproj unify styles",
            "lutty-cli --project ./Reel.luttyproj unify plan ./clip1.mov ./clip2.mov ./clip3.mov --style highlights",
            "lutty-cli --project ./Reel.luttyproj unify run ./out/day-out-reel.mp4 ./clip1.mov ./clip3.mov ./clip4.mov --style highlights --options-file ./reel-options.json",
            "lutty-cli export inspect ./out/day-out-reel.mp4",
        ]
    )
}
