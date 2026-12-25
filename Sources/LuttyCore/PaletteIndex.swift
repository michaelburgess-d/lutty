import Foundation

/// Shared Help topic metadata indexed by the Command Palette, Help search, and CLI (Plan 93 UX-126).
public struct HelpTopic: Identifiable, Hashable, Sendable {
    /// A titled section inside a full help page (variants, setup, troubleshooting, agents).
    public struct Section: Hashable, Sendable {
        public let heading: String
        public let body: String

        public init(heading: String, body: String) {
            self.heading = heading
            self.body = body
        }
    }

    public let id: String
    public let title: String
    public let summary: String
    public let keywords: [String]
    public let sections: [Section]
    public let tutorialID: String?

    public init(
        id: String,
        title: String,
        summary: String,
        keywords: [String],
        sections: [Section] = [],
        tutorialID: String? = nil
    ) {
        self.id = id
        self.title = title
        self.summary = summary
        self.keywords = keywords
        self.sections = sections
        self.tutorialID = tutorialID
    }

    public static let allHelpTopics: [HelpTopic] = [
        HelpTopic(
            id: "media-library",
            title: "Media & Library",
            summary: "Open folders, browse files, filter, sort, group by date or place, and navigate the Media Tray.",
            keywords: ["media", "library", "folders", "browse", "filter", "sort", "group", "place names", "filmstrip"]
        ),
        HelpTopic(
            id: "culling",
            title: "Culling & Burst Review",
            summary: "Give the best photos five stars, reject the rest, settle bursts, look closely at the eyes, and compare with the best of a burst.",
            keywords: ["cull", "culling", "burst", "stacks", "pick", "stars", "rating", "reject", "flag", "face loupe", "triage"]
        ),
        HelpTopic(
            id: "styles-looks",
            title: "Styles & Looks",
            summary: "Apply stock or imported styles, layer LUTs, run Auto Adjust, match shots, and remember personal tweaks.",
            keywords: ["styles", "looks", "lut", "cube", "adjustments", "auto adjust", "auto style", "shot match", "recipes"]
        ),
        HelpTopic(
            id: "picture-crop",
            title: "Picture, Crop & Retouch",
            summary: "Frame with Auto Frame and crop presets, straighten, fix perspective, retouch dust spots, and stabilise video.",
            keywords: ["picture", "crop", "framing", "auto frame", "straighten", "perspective", "retouch", "stabilise", "stabilize"]
        ),
        HelpTopic(
            id: "smart-masks",
            title: "Smart Masks & Brushes",
            summary: "Isolate subjects, people, or brushed regions on style layers with on-device segmentation and tracking.",
            keywords: ["masks", "smart masks", "subject", "person", "brush", "segmentation", "tracking", "local adjustments"]
        ),
        HelpTopic(
            id: "depth-blur-haze",
            title: "Background Blur & Haze",
            summary: "Estimate on-device scene depth to add realistic focus blur, pick a focus point, and add haze.",
            keywords: ["depth", "blur", "bokeh", "focus", "haze", "lens blur", "depth map", "portrait"]
        ),
        HelpTopic(
            id: "audio-sound",
            title: "Audio & Sound",
            summary: "Shape tone with the equaliser, normalise loudness, isolate dialogue, reduce noise, and match audio across files.",
            keywords: ["audio", "sound", "equaliser", "equalizer", "loudness", "normalise", "voice isolation", "denoise", "rumble"]
        ),
        HelpTopic(
            id: "text-captions",
            title: "Text & Captions",
            summary: "Add titles, captions, watermarks, and timed text overlays with reusable presets.",
            keywords: ["text", "titles", "captions", "watermarks", "overlays", "subtitles", "typography"]
        ),
        HelpTopic(
            id: "export",
            title: "Export & Delivery",
            summary: "Export photos and videos with presets, multi-preset Export Sets, target file sizes, Photos handoff, and Post Notes.",
            keywords: ["export", "deliver", "presets", "export sets", "photos", "instagram", "youtube", "prores", "save frame"]
        ),
        HelpTopic(
            id: "unify-reels",
            title: "Reels",
            summary: "Combine selected photos and videos into a paced reel with templates, transitions, beat sync, and title cards.",
            keywords: ["unify", "reels", "montage", "template", "vibe", "slideshow", "beat sync", "before after", "storyboard"]
        ),
        HelpTopic(
            id: "batch",
            title: "Batch Edits & Export",
            summary: "Run Enhance, Copied Edits, a Recipe or Match on many selected files, then send them to Export together.",
            keywords: ["batch", "bulk", "carousel", "multi file", "apply edits", "queue"]
        ),
        HelpTopic(
            id: "workflows-automation",
            title: "Workflows & Automation",
            summary: "Record repeatable multi-step workflows, build branching workflow graphs, and replay edits across libraries.",
            keywords: ["workflows", "automation", "macro", "record steps", "graph", "branching", "repeat"]
        ),
        HelpTopic(
            id: "ai-generation",
            title: "Cloud AI",
            summary: "Generate or Cloud Edit images and video using optional connected OpenRouter models with upfront cost review.",
            keywords: ["ai", "cloud ai", "cloud edit", "ai generation", "generation", "openrouter", "prompt", "reference", "cleanup", "clean up", "remote models"]
        ),
        HelpTopic(
            id: "record-stream",
            title: "Record & Stream",
            summary: "Capture camera, screen, and microphone takes or go On Air to video calls through a virtual display.",
            keywords: ["record", "capture", "stream", "on air", "virtual display", "screen recording", "camera", "takes"]
        ),
        HelpTopic(
            id: "composite",
            title: "Composite Layouts",
            summary: "Arrange live cameras, screens, and media into multicam presenter layouts and switch scenes on the fly.",
            keywords: ["composite", "multicam", "layout", "scenes", "presenter", "vision mixer", "regions"]
        ),
        HelpTopic(
            id: "settings-privacy",
            title: "Settings & Privacy",
            summary: "Configure interface layout, editing defaults, on-device model storage, network opt-ins, and macOS permissions.",
            keywords: ["settings", "preferences", "privacy", "network", "permissions", "models", "cache", "backup"]
        ),
        HelpTopic(
            id: "keyboard-shortcuts",
            title: "Shortcuts Guide",
            summary: "Browse, search, and customise keyboard shortcuts for navigation, culling, playback, timeline, and editing.",
            keywords: ["shortcuts guide", "keys", "keybindings", "hotkeys", "command palette", "reference"]
        ),
        HelpTopic(
            id: "last-tutorial-help",
            title: "Last Tutorial & Help",
            summary: "Resume your last interactive tutorial, browse guided walkthroughs, and share feedback or bug reports.",
            keywords: ["last tutorial", "tutorials", "walkthrough", "getting started", "feedback", "report bug", "support", "help"]
        ),
        HelpTopic(
            id: "trim-and-send",
            title: "Trim & Send a Clip",
            summary: "Cut both ends of a clip with Q and W, add a look and copy a WhatsApp-sized MP4 with ⇧⌘E.",
            keywords: [
                "trim", "send", "clip", "whatsapp", "copy for whatsapp", "cut", "shorten", "video", "share", "copy", "finder",
                "hdr", "slog3", "s-log3", "480p", "16 mb", "quick export", "s2",
            ],
            sections: [
                Section(
                    heading: "Quickest route",
                    body: "Drop the clip onto Lutty (or press ⇧⌘I). Click the timeline ruler where the good part starts and press Q, then where it ends and press W. Press ⌘2 to pick a look. Press ⇧⌘E for Copy for WhatsApp, then ⌘V in the chat."
                ),
                Section(
                    heading: "Another route: Export and Show in Finder",
                    body: "Press ⌘9 for Export and choose WhatsApp, or press ⌘E for Quick Export if WhatsApp was your last preset. On the finished export card, click Show in Finder (the MP4 is already selected), press ⌘C, then ⌘V in WhatsApp. WhatsApp isn’t in the Mac’s Share menu; use Share… on the card for Messages, Mail or AirDrop."
                ),
                Section(
                    heading: "Variants and finer cuts",
                    body: "For longer clips, choose WhatsApp 480p in Export (854 × 480 MP4 targeting 16 MB). You can also drag a shot’s left and right edges on the timeline, nudge the start by one frame with ⌃, and ⌃., nudge the end with ⌃⇧, and ⌃⇧., or cut out a middle pause by pressing B at both ends and ⌫ to remove it. iPhone HDR and Sony S-Log3 clips are colour-managed automatically so they look right on the receiving phone, and sideways clips export upright. Location is left out by default."
                ),
                Section(
                    heading: "If something goes wrong",
                    body: "Nothing trimmed? Move the playhead inside the clip first — Q and W do nothing at 0.0 s or the very end. “Kept what you copied”? You copied something else while Lutty worked: click Copy on the finished export. Clip looks flat or grey? Open Styles › Input Profile and choose the camera’s log profile (such as S-Log3 / S-Gamut3.Cine). Export looks soft on a long clip? Trim tighter or switch from WhatsApp 480p to WhatsApp (1280 px). Press ⌘Z to undo any trim or look."
                ),
                Section(
                    heading: "What agents can do",
                    body: "On request, an agent can prepare a trimmed WhatsApp draft using lutty-cli (run lutty-cli help trim-and-send for a worked example). Agents never send or share files on your behalf and never delete originals."
                ),
            ],
            tutorialID: "trim-and-send"
        ),
        HelpTopic(
            id: "snap-and-send",
            title: "Snap & Send (Sony Photo at the Mac)",
            summary: "Take the newest Sony photo, pick a look and crop, and copy it for WhatsApp: ⌘C on the Camera page (⇧⌘K), or ⇧⌘E for a photo open in Lutty.",
            keywords: [
                "snap", "send", "sony", "a7c", "camera", "whatsapp", "copy for whatsapp", "copy", "newest", "hotspot",
                "wifi", "wi-fi", "usb", "remote shoot", "mass storage", "card reader", "five stars", "s1",
            ],
            sections: [
                Section(
                    heading: "Equipment needed",
                    body: "The Camera page (⇧⌘K) needs a Sony camera (tested on A7C II) over USB in Remote Shoot (PC Remote) or Mass Storage mode, a camera card in a reader, or wireless receiving over Wi-Fi or your iPhone’s Personal Hotspot. Without a camera, start the Snap & Send tutorial to practise the same look and crop on the bundled Sony RAW sample. Then press ⇧⌘E for Copy for WhatsApp, and ⌘V in the chat."
                ),
                Section(
                    heading: "Quickest route on the Camera page",
                    body: "Connect the camera or card and press ⇧⌘K (or click Open Camera on the arrival banner). The newest photo opens first, and 1 shows the five-star ones. For an iPhone photo, choose Photos or iPhone at the top. Press ↑ and ↓ to switch looks (your last look is already on), A to toggle Auto Adjust, choose Full, 4:5 or 9:16 in Crop, and press ⌘C (Copy for WhatsApp) — then press ⌘V in WhatsApp."
                ),
                Section(
                    heading: "Other destinations and variants",
                    body: "Open the menu beside Copy for WhatsApp for Copy for WhatsApp HD (a 4096 px JPEG), Copy for Instagram (4:5), Copy for Instagram Story (9:16), Share… (for AirDrop, Messages and Mail — WhatsApp isn’t in the Mac’s Share menu), Save to Photos, Import (⌘S) or Open in Lutty (⌘O). To style several shots together, press P to give each five stars and press ↩ (Style N Five-Star Photos). Delivered photos strip GPS location, serial number and owner name by default."
                ),
                Section(
                    heading: "Another route: Export and Show in Finder",
                    body: "For a photo open in Lutty, press ⌘9 for Export and choose WhatsApp, then press ⌘↩. Click Show in Finder on the finished export card (the JPEG is already selected), press ⌘C, then ⌘V in WhatsApp."
                ),
                Section(
                    heading: "One-time Wi-Fi or iPhone hotspot setup",
                    body: "Never join the camera’s own Wi-Fi — it breaks your internet connection. Instead, join this Mac to your home Wi-Fi or your iPhone’s Personal Hotspot, plug the camera in once in Remote Shoot (PC Remote), click Receive over Wi-Fi… in Camera’s top bar and click Set Up Camera. Unplug the cable, join the camera to the same Wi-Fi or hotspot, and click Start Receiving. Each new photo appears in Pick. On a different network later, choose Set Up Again…. Choose Turn Off to read the card over USB again."
                ),
                Section(
                    heading: "If something goes wrong",
                    body: "macOS keeping the camera back? Turn on Removable Volumes for Lutty in System Settings › Privacy & Security › Files & Folders, then reopen Lutty. Camera not answering? Close Photos, Image Capture or Imaging Edge and click Try Again. Camera in MTP mode? On the camera, press MENU › Setup › USB › USB Connection Mode › Remote Shoot (or Mass Storage). Firewall blocking Wi-Fi receiving? Allow incoming connections for Lutty in System Settings › Network › Firewall › Options."
                ),
                Section(
                    heading: "What agents can do",
                    body: "Run lutty-cli camera detect to check the camera’s USB mode, lutty-cli camera latest ./share --look warm --target whatsapp to finish the newest photo as a clean 1600 px JPEG (add --from photos or --from iphone for an iPhone photo), or lutty-cli camera receive setup and camera receive ./incoming --seconds 600 to receive photos over Wi-Fi (run lutty-cli help snap-and-send for the worked example). Agents never delete originals, empty cards or send messages for you."
                ),
            ],
            tutorialID: "snap-and-send"
        ),
        HelpTopic(
            id: "teach-live",
            title: "Teach on Zoom or Teams",
            summary: "Set up Stream, rehearse off air, share Lutty Stream into Zoom, Teams, Meet or Slack, switch layouts with global keys, record as well and recover cleanly if anything fails.",
            keywords: [
                "teach", "teach live", "zoom", "teams", "microsoft teams", "google meet", "slack",
                "stream", "on air", "virtual display", "rehearse", "rehearsal", "timetable", "live keys", "cue keys",
                "record while on air", "fallback", "class", "code", "optimize for video clip", "s6",
            ],
            sections: [
                Section(
                    heading: "Before class (setup and rehearsal)",
                    body: "Open a Live Stream project (press ⌘5 to return to Stream at any time). Your display size, pointer guard and meeting app are remembered; check your camera, screen and layout under Sources and Layout & Recording before class. The readiness bar at the top flags missing permissions or unplugged devices before class starts. Under Output Display, choose Full HD (1920×1080) at 30 fps so 14-point code stays readable in Screen layout (use about 18-point code beside a camera), leave Keep pointer out of virtual display turned on, and use Safe Area (preview-only) to check margins. Try switching layouts with 1–9 and cycling focus with N before going on air."
                ),
                Section(
                    heading: "Going live in Zoom, Teams, Meet or Slack",
                    body: "Click Go On Air when ready. In your meeting app, share the display named \"Lutty Stream\" (or the \"Lutty Output\" window in Output Window mode). Open Connect to… for each app’s steps. In Zoom, leave \"Optimize for video clip\" off when sharing code or a screen — turn it on only for a full-screen video clip (it can blur small text). Enable \"Share sound\" (Zoom) or \"Include sound\" (Teams) only if you play content videos with sound. Turn off your camera inside the meeting app so you do not appear twice. Your voice always goes through the meeting app’s own microphone — mute yourself there, never in Lutty."
                ),
                Section(
                    heading: "Live keys while teaching in another app",
                    body: "Live keys work from your editor or terminal while on air or recording (customise them in Settings › Shortcuts): ⌃⌥1–9 switch layouts (1 Presenter, 2 Presenter with Thumbnail, 3 Side by Side, 4 Screen, 5 Picture in Picture, 6 Camera, 7 Camera with Panel, 8 Two Up, 9 Title Card), ⌃⌥⇥ cycles focus, ⌃⌥[ and ⌃⌥] start Content 1 and 2, ⌃⌥M drops a mark for chapters after class, ⌃⌥⌫ marks Redo from Here, and ⌃⌥. stops recording (keeping you on air unless changed in Settings)."
                ),
                Section(
                    heading: "Record while teaching",
                    body: "Before going on air, turn on Record while on air under Layout & Recording, choose your Recording mic and check Folder. Going on air then records each source to its own file and going off air stops and saves the take. Muting the recording mic (M on Record) silences only the recording, never your meeting. Turn on macOS Focus (Do Not Disturb) so notifications never appear on a shared screen."
                ),
                Section(
                    heading: "15-minute rehearsal before your first class",
                    body: "Run this once on a non-teaching day in a test call with a phone or second laptop joined (muted, call window about 720p). Turn on Record while on air and judge every check on the second device:\n• 0–2 min — Quit Lutty, time reopening and going on air, and check whether your screen is still chosen.\n• 2–5 min — Share \"Lutty Stream\" in Zoom, open 14-point code, switch between Screen (⌃⌥4) and Presenter (⌃⌥1), check readability and 1080p in Zoom statistics, and make sure \"Optimize for video clip\" stays off (turning it on can blur code).\n• 5–6 min — Talk and clap on camera, play a short clip with sound, and check lip sync and echo.\n• 6–8 min — Share a whole display via Choose Screen…, send yourself a message and open the menu-bar panel to check neither leaks; from an editor, press ⌃⌥M and ⌃⌥⌫ to confirm Lutty handles them without deleting text.\n• 8–10 min — Click Stop Sharing in the macOS menu bar to see what learners see and what Lutty reports; go on air again and unplug an external camera.\n• 10–12 min — Close the lid for 20 seconds, reopen, and check whether the share stays live and the recording opens.\n• 12–15 min — Go on air again, Force Quit Lutty, switch to Zoom’s own screen share (time the clicks), then reopen Lutty and test Recover from the Recover banner on the Project Hub or at the top of Stream.\nRepeat the code-readability (2–5 min) and fallback (12–15 min) checks in Microsoft Teams on another day."
                ),
                Section(
                    heading: "If something goes wrong",
                    body: "Go On Air blocked? Click the fix button in the readiness bar to allow Camera or Screen Recording (after allowing Screen Recording in System Settings, restart Lutty once). Virtual display unavailable? Output mode Automatic (Virtual Display) falls back to a second monitor or the Lutty Output window, which any meeting app can share. If Lutty stalls or drops mid-class, click Go Off Air and share your screen directly in Zoom or Teams in one step — the class carries on, and any interrupted take can be repaired from the Recover banner on the Project Hub or at the top of Stream."
                ),
                Section(
                    heading: "What agents can do",
                    body: "Before class, an agent can check devices and permissions (lutty-cli record devices), check virtual display and stream readiness (lutty-cli stream status), print meeting-app sharing steps (lutty-cli stream help zoom or teams), and dry-run a recording plan (lutty-cli record plan --display 1 --folder ./Sessions --name \"Tuesday Class\") — run lutty-cli help teach-live for the worked example. Agents never change anything while you are on air, never go on air or start a recording unasked, and never share learner faces, names or voices."
                ),
            ],
            tutorialID: "teach-live"
        ),
        HelpTopic(
            id: "fly-pick-share",
            title: "Fly, Pick, Share",
            summary: "Connect a DJI drone or its card, open a flight, trim it to the best part and copy it for WhatsApp with ⇧⌘E.",
            keywords: [
                "fly", "drone", "dji", "avata", "avata 2", "flight", "aerial", "rocksteady", "horizonsteady", "steady",
                "stabilised", "microsd", "card reader", "lrf", "location", "copy for whatsapp", "whatsapp", "s9",
            ],
            sections: [
                Section(
                    heading: "Equipment needed",
                    body: "Bringing in a flight needs a DJI drone on a USB data cable, or its microSD card in a reader. The DJI Avata 2 can be read switched off. Without a drone, start the Fly, Pick, Share tutorial and practise on a sample clip."
                ),
                Section(
                    heading: "Before you fly",
                    body: "On an Avata 2, choose 4K, 30 fps, Standard colour and RockSteady on. 1080p has to be enlarged to fill a Reel. Standard colour needs no extra work. Choose 4:3 for posts that will mostly be vertical, 60 fps only for slow motion, and Wide for more room to crop."
                ),
                Section(
                    heading: "Quickest route",
                    body: "Connect the drone or card and press ⇧⌘K. The newest flight comes first. Move with ← and →, then press ↩ (Open in Lutty). Lutty copies and checks the original, then opens it on Styles, where you pick a look. Click the timeline ruler where the best part begins and press Q, then where it ends and press W. Press ⇧⌘E for Copy for WhatsApp, then ⌘V in the chat. Copying a flight of over four minutes takes about a minute."
                ),
                Section(
                    heading: "Other routes",
                    body: "On the Camera page, ⌘C copies a whole flight for WhatsApp without opening it, and ⌘S imports the original. Press P for five stars or X to reject, and 1, 2 or 3 to show the five-star ones, those still to review, or all. The stars stay on this Mac. For Instagram, open Turn a Share into a Post. Lutty only reads the drone. It never changes or deletes anything on it."
                ),
                Section(
                    heading: "Two storages and .LRF files",
                    body: "A drone can have built-in storage and a microSD card. By cable, Lutty shows both in one list. If each holds a file with the same name, both are shown. Next to a flight the drone may save a small .LRF preview. Lutty never lists or copies those: the .MP4 is the original."
                ),
                Section(
                    heading: "Already stabilised by the drone",
                    body: "With RockSteady or HorizonSteady on, the drone has steadied the clip. Video › Effects › Stabilisation then says so, and Enhance leaves stabilising out. Doing it again crops the picture and can add wobble. For a clip the drone did not steady, click Stabilise Video there."
                ),
                Section(
                    heading: "Location and serial number",
                    body: "Finished files from Export and Copy for WhatsApp leave out where you flew and the drone’s serial number. The original keeps both. Dragging an original out of Lutty, copying it in Finder or sending a project that contains its media shares them too. Lutty reminds you when you drag one out of Media or show it in Finder. Send the finished file instead."
                ),
                Section(
                    heading: "If something goes wrong",
                    body: "Drone not shown? Use a cable that carries data, or put the card in a reader. macOS keeping it back? Turn on Removable Volumes for Lutty in System Settings › Privacy & Security › Files & Folders, then open Lutty again. No sound? Avata 2 clips have none. “Kept what you copied”? You copied something else while Lutty worked: click Copy on the finished export. Clip over 16 MB? Trim it tighter."
                ),
                Section(
                    heading: "What agents can do",
                    body: "An agent can find the drone (lutty-cli camera detect), list its clips (lutty-cli camera card list --kind clip), copy the chosen ones (lutty-cli camera card pull) and prepare a trimmed WhatsApp file for you to check. Run lutty-cli help fly-pick-share for the worked example. Agents never delete from the drone and never send files."
                ),
            ],
            tutorialID: "fly-pick-share"
        ),
        HelpTopic(
            id: "share-to-post",
            title: "Turn a Share into a Post",
            summary: "Go back to a clip you have sent, crop it to 9:16, choose a cover, copy a caption and export a Reel from the original.",
            keywords: [
                "post", "instagram", "reel", "story", "feed", "cover", "caption", "9:16", "4:5", "vertical", "crop",
                "virtual copy", "save to photos", "airdrop", "phone", "iphone", "s3",
            ],
            sections: [
                Section(
                    heading: "Find what you sent",
                    body: "Open the project you edited it in, from the Project Hub or Open Project… (⇧⌘O). The trim and look are still there. Something copied straight from the Camera page left no project: open the original in Lutty and edit it again. Start from the original, not the smaller file you sent."
                ),
                Section(
                    heading: "Quickest route",
                    body: "Select the clip and press ⌘2, then ⌃3 for Frame. Click 9:16, press C to move the crop, and press ↩ to apply it. Press ⌘9 for Export and click Reel. Click the timeline ruler at a good frame, then click Use This Frame under Size, Format & Framing › Reel Cover. Type a caption under Post Notes and click Copy Caption. Press ⌘↩ to export."
                ),
                Section(
                    heading: "Keep the WhatsApp version as it was",
                    body: "A new crop changes the edit you sent from. To keep both, right-click the clip in the Media Tray first, choose Create Virtual Copy…, and crop the copy. It has its own edit, and the file is not copied. This works in a Photo & Video project that is being saved."
                ),
                Section(
                    heading: "Feed posts, Stories and several at once",
                    body: "For a photo or a feed video, crop to 4:5 and choose Feed 4:5. For a Story, crop to 9:16 and choose Story 9:16. Auto Frame (⇧C) suggests a crop to check. Preview in Profile Grid shows how the cover will look among your posts. To make several formats in one go, see the Export Several Formats at Once tutorial."
                ),
                Section(
                    heading: "Onto your iPhone",
                    body: "Click Share… on the finished export card and choose AirDrop. Or open Activity, choose More Export Actions (⋯) beside the Reel, then Save to Photos: with iCloud Photos on, it then appears on your iPhone. For the caption, click Copy Caption last, just before you paste it on the iPhone with Universal Clipboard: copying a file replaces it."
                ),
                Section(
                    heading: "If something goes wrong",
                    body: "Bars at the sides? The crop is not 9:16: go back to Frame. Someone cut off part-way? Play the whole clip and move the crop, or choose 4:5 and Feed 4:5. No Reel Cover? It shows only for a video with the Reel preset. Copy Caption greyed out? Type a caption first. Reel looks soft? A narrow crop of a small video has to be enlarged, so use a wider crop or a 4K original. Press ⌘Z to undo any step."
                ),
                Section(
                    heading: "What agents can do",
                    body: "An agent can make a virtual copy, crop it, set the cover, draft the caption and export a Reel for you to check. Run lutty-cli help share-to-post for the worked example. Agents never post or send anything."
                ),
            ],
            tutorialID: "share-to-post"
        ),
        HelpTopic(
            id: "day-out-to-post",
            title: "From a Day Out to a Post",
            summary: "Bring photos in from a Sony camera, iPhone or folder, pick the best in Cull, match their look, order slides and export a carousel or Reel.",
            keywords: [
                "day out", "day out to a post", "carousel", "slides", "cull", "five stars", "style and send",
                "match", "match light", "shot match", "sony", "iphone", "photos", "instagram", "reel", "whatsapp", "s4",
            ],
            sections: [
                Section(
                    heading: "Bring your photos in",
                    body: "Press ⇧⌘K for Camera. For a Sony camera on USB or a card in a reader, Lutty lists the day’s photos and clips (camera ratings show as stars). For an iPhone on a cable or your Apple Photos library, switch the source at the top of Camera. Press P for five stars or X to reject as you go, or import the set into a Photo & Video project. If your photos are already in a folder on your Mac, open it with ⌘O or drop it on the window. Lutty only reads cameras and cards; it never deletes originals."
                ),
                Section(
                    heading: "Quickest route — Style & Send",
                    body: "In Media, press ⌥C for Cull. Press P (or 5) for five stars, X to reject, and 1, 2 or 3 to switch between ★5, To Review and All. Use Five Stars for the Best of Each Burst and Reject Blurred and Screenshots in the inspector to clear obvious duds. Click Style N Photos to open Style & Send: choose a look, select the shot you styled and press M for Match Light to match the others taken in the same light, drag or press ⌥← and ⌥→ to order slides (slide 01 is the cover), press 1, 2 or 3 to turn Files, Carousel or Reel on or off, then press ↩ to export. Location is left out by default."
                ),
                Section(
                    heading: "In the main editor (and mixed carousels)",
                    body: "The guided tutorial teaches the main editor route: Cull (⌥C), Styles (⌘2) on one shot, Batch (⌘7) › Match (⌘↩) to match colour and light across the set, then Export (⌘9) › Carousel (⌃2). Carousel’s 4:5 Feed (1080 × 1350) frame supports both photos and short videos in one numbered folder. Drag slides in the strip or open Profile Grid to check how slide 01 sits among your posts. For a single wide photo, choose Split Panorama under Carousel instead."
                ),
                Section(
                    heading: "Making a Reel from the day out",
                    body: "To turn the same picks into a short video instead of (or as well as) a carousel, press 3 in Style & Send to turn Reel on, or start a Reel project from the Project Hub and add your five-star shots. Choose a template such as Highlights or Memories, check transitions and sound, and click Export Reel. See One Video from Many Clips for the full Reel walkthrough."
                ),
                Section(
                    heading: "Sending and posting",
                    body: "Every export writes separate files and leaves your originals untouched. For WhatsApp on your Mac, click Show in Finder on the finished export card, select the files, press ⌘C and press ⌘V in the chat (for a single photo or clip in the editor, ⇧⌘E runs Copy for WhatsApp directly). To get a carousel or Reel onto your iPhone for Instagram, open Activity, choose More Export Actions (⋯) › Save to Photos, or click Share… on the export card for AirDrop."
                ),
                Section(
                    heading: "If something goes wrong",
                    body: "Carousel export says it needs two or more files? Open Files at the top of Export and choose Selected files or Five-star files. Different shapes getting cropped? Under Carousel › When shapes differ, choose Fit Whole Picture, Blurred Backdrop or Matte Colour so nothing important is cut off. Shot Match left a file unchanged? Two very different scenes are skipped rather than forced; style that one by hand or press ⌘Z to undo."
                ),
                Section(
                    heading: "What agents can do",
                    body: "An agent can pull photos from a Sony card (lutty-cli camera card pull) or Apple Photos / iPhone (lutty-cli photos fetch), run Cull analysis and burst auto-pick (lutty-cli media cull analyze and auto-pick), match colour to a chosen hero shot (lutty-cli grade match apply), and export a numbered 4:5 carousel (lutty-cli export carousel) for you to check. Run lutty-cli help day-out-to-post for the worked example. Agents never delete originals, empty cards or post on your behalf."
                ),
            ],
            tutorialID: "day-out-to-post"
        ),
        HelpTopic(
            id: "one-video-many-clips",
            title: "One Video from Many Clips",
            summary: "Trim clips to their best parts, put them in a Reel, order and swap shots, set transitions and sound, and export one MP4.",
            keywords: [
                "reel", "many clips", "one video", "unify", "montage", "highlights", "reorder", "swap", "replace",
                "transition", "dissolve", "soundtrack", "music", "normalise", "noise reduction", "beat sync", "s5",
            ],
            sections: [
                Section(
                    heading: "Quickest route",
                    body: "Start a Reel project from the Project Hub (or open Media with ⌘1 to trim clips first). On any clip, click the ruler where the good part starts and press Q, then where it ends and press W — trims carry straight into the Reel. Press ⌘6 for Reel and click clips in the Media Tray in the order you want (or press ⌥⌘A for Add All Shown). Pick a template such as Highlights or Memories. Drag shots on the Reel timeline (or click Earlier / Later) to change the order. To swap a clip, select it on the timeline, press ⌫ (or click Remove) — the file on disk is never deleted — then click another clip in the Media Tray. Set Transition and Audio in the inspector, press Space to preview, then click Export Reel (or press ⌘E)."
                ),
                Section(
                    heading: "Choosing the best part of each clip",
                    body: "Trim any clip in Media (Q and W, or drag its edges) before adding it, or use Video › Edit › Moments (press M to mark a moment, or Find Moments, then Keep Only Moments). Inside Reel, open Pacing to decide whether videos play in full or are shortened, or turn on Fit to a target length to aim for a total duration."
                ),
                Section(
                    heading: "Transitions, sound and music",
                    body: "Under Transitions and Motion, choose Cut, Dissolve, Fade Through Black, Slide or Flash Cut and set Transition length (you can also drag a transition marker directly on the Reel timeline). Under Audio, choose whether to keep or mute Original sound, turn on Normalise loudness so loud and quiet clips sit at one level, and raise Noise reduction for wind or room hiss. Click Choose Soundtrack to add an audio or movie file underneath; Lutty ducks music beneath speech when Original sound is kept, and Beat Sync snaps cuts to the beat."
                ),
                Section(
                    heading: "Shape, grading and titles",
                    body: "Click Choose format in Summary (or press ⌘9 for Export) to switch between vertical 9:16 (1080 × 1920) for Reels, 16:9 (1080p or 4K) for YouTube, or square. Under Grading, choose Use the template’s grading for one unified look, or Keep each file’s edits if you already styled the clips yourself. Under Titles and Captions, turn on Title card, End card, or date / file-name captions."
                ),
                Section(
                    heading: "Sending the finished Reel",
                    body: "Export Reel writes one MP4 and leaves your clips untouched. For WhatsApp on your Mac, open the finished file in Finder, press ⌘C and press ⌘V in the chat. If the MP4 is too large for WhatsApp, re-open the finished file in a Photo & Video project and press ⇧⌘E (Copy for WhatsApp). For Instagram on your iPhone, use AirDrop from Finder or Save to Photos in Activity."
                ),
                Section(
                    heading: "If something goes wrong",
                    body: "A clip is refused because of a speed change? Reels cannot play retimed clips yet: undo the speed change in Video › Edit, or export that clip first and add the exported file. Shots won’t drag to reorder? Under Pacing › Order, switch from Capture date or Shuffle back to As selected. Different shapes leaving bars? Open Export (⌘9) › Reel Format and switch Framing between Blurred backdrop, Fill and crop, and Black bars. Press ⌘Z inside Reel to undo any change."
                ),
                Section(
                    heading: "What agents can do",
                    body: "An agent can create a Reel project (lutty-cli project init Reel.luttyproj --kind reel), trim clips or keep moments (lutty-cli timeline trim, media moments keep-only), list templates (lutty-cli unify styles), preview a dry-run plan (lutty-cli unify plan) and render the finished MP4 (lutty-cli unify run) for you to review. Run lutty-cli help one-video-many-clips for the worked example. Agents never delete originals or send files."
                ),
            ],
            tutorialID: "one-video-many-clips"
        ),
    ]
}

package struct PaletteEntry: Identifiable, Equatable, Sendable {
    package enum Kind: String, Sendable {
        case action, tab, style, recipe, exportPreset, textPreset, unifyStyle, control, setting, media, recentFolder
        case tutorial, helpTopic, whatsNew
    }

    package let id: String
    package let kind: Kind
    package let title: String
    package let keywords: [String]
    package let shortcutText: String?
    package let suggestedAction: String
    package let disabledReason: String?
    package let shortcutAction: ShortcutAction?
    package let settingKey: String?
    package let subtitle: String?
    /// A setting's value now, such as "On" or "Graphite".
    package let valueText: String?

    package var isEnabled: Bool { disabledReason == nil }

    package init(id: String, kind: Kind, title: String, keywords: [String] = [], shortcutText: String? = nil,
                 suggestedAction: String, disabledReason: String? = nil, shortcutAction: ShortcutAction? = nil,
                 settingKey: String? = nil, subtitle: String? = nil, valueText: String? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.keywords = keywords
        self.shortcutText = shortcutText
        self.suggestedAction = suggestedAction
        self.disabledReason = disabledReason
        self.shortcutAction = shortcutAction
        self.settingKey = settingKey
        self.subtitle = subtitle
        self.valueText = valueText
    }
}

package struct PaletteIndex: Sendable {
    package struct Usage: Sendable {
        package let lastUsed: Date?
        package let count: Int

        package init(lastUsed: Date? = nil, count: Int = 0) {
            self.lastUsed = lastUsed
            self.count = count
        }
    }

    /// What the palette lists first before anything is typed, after the person's own recent and frequent commands.
    package static let starterIDs = [
        "action:\(ShortcutAction.openFolder.rawValue)",
        "action:\(ShortcutAction.enhance.rawValue)",
        "action:\(ShortcutAction.quickExport.rawValue)",
        "action:\(ShortcutAction.undo.rawValue)",
        tourEntry.id,
    ]

    /// The first-run tour, which opens Help › Start Here.
    package static let tourEntry = PaletteEntry(
        id: "tutorial:tour",
        kind: .tutorial,
        title: "Take the 2-Minute Tour",
        keywords: ["tour", "start here", "getting started", "new", "learn", "help", "introduction"],
        suggestedAction: "Start Tour",
        subtitle: "Help › Start Here"
    )

    private let entries: [IndexedEntry]

    /// The first entry with a given ID wins. Supply entries in provider priority order.
    package init(entries: [PaletteEntry]) {
        var ids = Set<String>()
        self.entries = entries.compactMap { entry in
            guard ids.insert(entry.id).inserted else { return nil }
            return IndexedEntry(entry: entry, title: SearchText(entry.title), keywords: entry.keywords.map(SearchText.init))
        }
    }

    /// The caller supplies the same capability check it uses at execution time.
    /// The reason records availability when the entries were generated. `page` gives each command its name there.
    package static func shortcutEntries(profile: ShortcutProfile = ShortcutProfile(), page: String? = nil,
                                        disabledReason: (ShortcutAction) -> String? = { _ in nil }) -> [PaletteEntry] {
        ShortcutAction.allCases.map { action in
            let bindings = profile.bindings(for: action).map(\.display)
            return PaletteEntry(id: "action:\(action.rawValue)", kind: .action, title: action.title(onPage: page),
                                keywords: action.paletteKeywords,
                                shortcutText: bindings.isEmpty ? nil : bindings.joined(separator: ", "),
                                suggestedAction: "Run", disabledReason: disabledReason(action), shortcutAction: action)
        }
    }

    /// Registry-driven per-setting entries shared by the command palette, Settings search, and CLI (Plan 93 UX-126).
    package static func settingEntries(descriptors: [SettingDescriptor] = SettingsRegistry.all) -> [PaletteEntry] {
        descriptors.map { descriptor in
            let uiSectionID = SettingsRegistry.uiSectionID(forKey: descriptor.key, descriptor: descriptor)
            let uiSectionTitle = SettingsRegistry.uiSectionTitle(forID: uiSectionID)
            return PaletteEntry(
                id: "setting:\(descriptor.key)",
                kind: .setting,
                title: descriptor.title,
                keywords: descriptor.searchTerms + [descriptor.key, descriptor.summary, uiSectionTitle],
                suggestedAction: "Open Setting",
                settingKey: descriptor.key,
                subtitle: "Settings › \(uiSectionTitle)"
            )
        }
    }

    /// Canonical Help topics shared across the app's Command Palette, Help view, and headless CLI.
    package static var allHelpTopics: [HelpTopic] { HelpTopic.allHelpTopics }

    /// Help topic entries shared by the command palette, Help search, and CLI (Plan 93 UX-126).
    package static func helpTopicEntries(topics: [HelpTopic] = HelpTopic.allHelpTopics) -> [PaletteEntry] {
        topics.map { topic in
            PaletteEntry(
                id: "help:\(topic.id)",
                kind: .helpTopic,
                title: topic.title,
                keywords: [topic.summary, "help", "topic", "guide"] + topic.keywords,
                suggestedAction: "Open Help",
                subtitle: "Help"
            )
        }
    }

    /// Registry-driven tutorial entries shared by the command palette and Help search (Plan 93 UX-126, Plan 98 UX-128).
    package static func tutorialEntries(guides: [TutorialGuide] = TutorialGuide.allCases) -> [PaletteEntry] {
        guides.map { guide in
            var keywords = [
                guide.rawValue,
                guide.subtitle,
                guide.group.rawValue,
                guide.group.title,
                guide.durationAndStepLabel,
                "tutorial",
                "guide",
                "learn",
            ]
            switch guide {
            case .stabilise:
                keywords.append("stabilize")
            case .smartMasks:
                keywords.append(contentsOf: ["smart mask", "smart masks", "subject", "mask", "foreground", "background", "invert"])
            case .depth:
                keywords.append(contentsOf: ["depth", "blur", "haze", "bokeh", "focus", "lens blur", "portrait"])
            case .frameFX:
                keywords.append(contentsOf: ["frame processing", "motion blur", "super resolution", "upscale", "4k", "optical flow", "temporal denoise", "preview 2s"])
            // MEDIA, PROJECTS & EXPORT tutorials
            case .projects:
                keywords.append(contentsOf: ["project", "projects", "luttyproj", "project hub", "save project", "open project", "recent projects", "new project"])
            case .copyEdits:
                keywords.append(contentsOf: ["copy edits", "paste edits", "copy paste", "sync edits", "apply edits to", "same look", "match settings"])
            case .findSimilar:
                keywords.append(contentsOf: ["find similar", "similar", "search", "visual search", "look alike", "duplicates", "vision"])
            case .enhance:
                keywords.append(contentsOf: ["enhance", "auto", "auto correct", "one click", "fix photo", "auto enhance", "magic"])
            case .exportSets:
                keywords.append(contentsOf: ["export set", "export sets", "multiple formats", "deliverables", "reel", "youtube", "poster frame", "social"])
            // STYLES & TOUCHUP tutorials
            case .touchUp:
                keywords.append(contentsOf: ["touchup", "touch up", "retouch", "heal", "spot heal", "blemish", "dust", "clone", "before after", "compare"])
            case .localBrush:
                keywords.append(contentsOf: ["brush", "brush mask", "local adjustment", "local mask", "dodge", "brighten", "paint", "exposure"])
            case .stackLooks:
                keywords.append(contentsOf: ["stack", "stack looks", "lut", "luts", "multiple styles", "layer styles", "strength", "active looks"])
            // VIDEO, AUDIO & TEXT tutorials
            case .audioCleanup:
                keywords.append(contentsOf: ["audio", "sound", "noise", "denoise", "noise reduction", "rumble", "wind", "loudness", "normalise", "normalize", "lufs"])
            case .addTitle:
                keywords.append(contentsOf: ["text", "title", "titles", "caption", "overlay", "lower third", "words", "opening title"])
            case .videoFX:
                keywords.append(contentsOf: ["video fx", "effects", "effect", "light leak", "glitch", "vhs", "camera shake", "zoom pulse", "intensity"])
            // PICTURE tutorials (round 2)
            case .adjustPhoto:
                keywords.append(contentsOf: ["auto adjust", "adjustments", "exposure", "highlights", "shadows", "warmth", "temperature", "white balance", "saturation", "light", "colour", "color", "before after"])
            case .customStyle:
                keywords.append(contentsOf: ["custom style", "save style", "my style", "preset", "save preset", "reuse", "style library"])
            case .straightenLens:
                keywords.append(contentsOf: ["straighten", "level", "horizon", "tilt", "perspective", "keystone", "lens correction", "distortion", "vignetting", "fringing", "chromatic aberration"])
            // VIDEO tutorials (round 2)
            case .transitions:
                keywords.append(contentsOf: ["transition", "transitions", "dissolve", "cross dissolve", "crossfade", "fade", "dip to black", "wipe", "cut"])
            case .clipMotion:
                keywords.append(contentsOf: ["clip motion", "ken burns", "push in", "zoom in", "pan", "keyframe", "keyframes", "animate", "motion"])
            case .moments:
                keywords.append(contentsOf: ["moments", "moment", "highlights", "best bits", "keep only moments", "add moment", "trim to highlights"])
            // Whole-job scenario tutorials
            case .trimAndSend:
                keywords.append(contentsOf: ["trim", "trim and send", "send clip", "whatsapp", "copy for whatsapp", "shorten", "cut ends", "trim start", "trim end", "share video", "quick video", "s2"])
            case .snapAndSend:
                keywords.append(contentsOf: ["snap", "snap and send", "sony", "a7c", "camera", "whatsapp", "copy for whatsapp", "newest photo", "hotspot", "wifi", "share photo", "s1"])
            case .teachLive:
                keywords.append(contentsOf: ["teach", "teach live", "zoom", "teams", "microsoft teams", "google meet", "slack", "stream", "on air", "virtual display", "rehearse", "rehearsal", "timetable", "live keys", "cue keys", "record while on air", "class", "s6"])
            case .flyPickShare:
                keywords.append(contentsOf: ["fly", "drone", "dji", "avata", "flight", "aerial", "footage", "rocksteady", "whatsapp", "copy for whatsapp", "share flight", "s9"])
            case .shareToPost:
                keywords.append(contentsOf: ["post", "instagram", "reel", "story", "cover", "caption", "vertical", "9:16", "crop", "instagram version", "share again", "s3"])
            case .dayOutToPost:
                keywords.append(contentsOf: ["day out", "day out to a post", "carousel", "slides", "cull", "five stars", "style and send", "match", "shot match", "sony", "iphone", "instagram", "post", "s4"])
            case .oneVideoManyClips:
                keywords.append(contentsOf: ["one video", "many clips", "reel", "unify", "montage", "highlights", "swap clip", "reorder", "transitions", "soundtrack", "audio", "music", "s5"])
            default:
                break
            }
            return PaletteEntry(
                id: "tutorial:\(guide.rawValue)",
                kind: .tutorial,
                title: guide.title,
                keywords: keywords,
                suggestedAction: "Start Tutorial",
                subtitle: "\(guide.group.title) · \(guide.durationAndStepLabel)"
            )
        }
    }

    /// Palette entry for resuming a paused or interrupted tutorial at its saved step (Plan 98 UX-128).
    package static func resumeTutorialEntry(guide: TutorialGuide, stepIndex: Int) -> PaletteEntry {
        let clampedIndex = max(0, min(stepIndex, max(0, guide.steps.count - 1)))
        return PaletteEntry(
            id: "tutorial:resume:\(guide.rawValue)",
            kind: .tutorial,
            title: "Resume: \(guide.title), step \(clampedIndex + 1)",
            keywords: [
                "resume",
                "continue",
                "tutorial",
                guide.rawValue,
                guide.title,
                guide.group.title,
            ],
            suggestedAction: "Resume Tutorial",
            subtitle: "Resume Tutorial"
        )
    }

    /// Changelog What's New entries shared by the command palette and Help/Updates search (Plan 93 UX-126).
    package static func whatsNewEntries(releases: [ReleaseEntry] = ReleaseChangelog.loadDefault().releases) -> [PaletteEntry] {
        releases.flatMap { release in
            release.changes.enumerated().map { index, change in
                let trimmedTitle = change.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = (trimmedTitle?.isEmpty == false) ? trimmedTitle! : change.summary
                var keywords = [release.version]
                if trimmedTitle?.isEmpty == false {
                    keywords.append(change.summary)
                }
                keywords.append(contentsOf: ["whats new", "updates", "release"])
                return PaletteEntry(
                    id: "whatsNew:\(release.version):\(index)",
                    kind: .whatsNew,
                    title: title,
                    keywords: keywords,
                    suggestedAction: "View Update",
                    subtitle: release.version
                )
            }
        }
    }

    /// Searches setting descriptors through the shared `PaletteIndex` matcher so App Settings search and
    /// `lutty-cli settings list --search` always return identical ordered results.
    package static func searchSettings(
        _ query: String,
        descriptors: [SettingDescriptor] = SettingsRegistry.all
    ) -> [SettingDescriptor] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return descriptors.sorted { ($0.section.order, $0.order, $0.key) < ($1.section.order, $1.order, $1.key) }
        }
        let byKey = Dictionary(descriptors.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        return PaletteIndex(entries: settingEntries(descriptors: descriptors))
            .search(trimmed)
            .compactMap { $0.settingKey.flatMap { byKey[$0] } }
    }

    /// Search includes disabled entries. Matching and title ties use the first 512 Unicode scalars of each field.
    /// Overlong queries and nonpositive limits return no results.
    package func search(_ query: String, usage: [String: Usage] = [:], limit: Int = .max) -> [PaletteEntry] {
        guard limit > 0 else { return [] }
        let (query, truncated) = SearchText.normalized(query)
        guard !truncated else { return [] }

        let ranked = entries.compactMap { entry -> (entry: IndexedEntry, match: Match, usage: Usage)? in
            guard let match = query.isEmpty ? .unfiltered : entry.match(query) else { return nil }
            return (entry, match, usage[entry.entry.id] ?? Usage())
        }.sorted { lhs, rhs in
            if lhs.match != rhs.match { return lhs.match.rawValue < rhs.match.rawValue }
            switch (lhs.usage.lastUsed, rhs.usage.lastUsed) {
            case let (left?, right?) where left != right: return left > right
            case (_?, nil): return true
            case (nil, _?): return false
            default: break
            }
            if lhs.usage.count != rhs.usage.count { return lhs.usage.count > rhs.usage.count }
            if lhs.entry.title.value != rhs.entry.title.value { return lhs.entry.title.value < rhs.entry.title.value }
            return lhs.entry.entry.id < rhs.entry.entry.id
        }
        return ranked.prefix(limit).map { $0.entry.entry }
    }

    private enum Match: Int {
        case exactTitle, titlePrefix, wordStart, fuzzy, unfiltered
    }

    private struct IndexedEntry: Sendable {
        let entry: PaletteEntry
        let title: SearchText
        let keywords: [SearchText]

        func match(_ query: String) -> Match? {
            if !title.truncated, title.value == query { return .exactTitle }
            if title.value.hasPrefix(query) { return .titlePrefix }
            if title.matchesWordStart(query) { return .wordStart }

            var fuzzy = PaletteIndex.isSubsequence(query, of: title.value)
            for keyword in keywords {
                let isProse = keyword.wordCount > 4
                if keyword.value.hasPrefix(query) || keyword.matchesWordStart(query, includeInitials: !isProse) {
                    return .wordStart
                }
                if !isProse, !fuzzy {
                    fuzzy = PaletteIndex.isSubsequence(query, of: keyword.value)
                }
            }
            return fuzzy ? .fuzzy : nil
        }
    }

    private struct SearchText: Sendable {
        private static let scalarLimit = 512
        private static let searchLocale = Locale(identifier: "en_US_POSIX")

        let value: String
        let truncated: Bool
        private let wordStarts: [String.Index]

        init(_ source: String) {
            let (value, truncated) = Self.normalized(source)
            self.value = value
            self.truncated = truncated
            var starts: [String.Index] = []
            var startsWord = true
            for index in value.indices {
                let character = value[index]
                let separatesWords = character.isWhitespace || character.isPunctuation
                if startsWord && !separatesWords { starts.append(index) }
                startsWord = separatesWords
            }
            wordStarts = starts
        }

        static func normalized(_ source: String) -> (String, truncated: Bool) {
            // Bound the input before folding, even if one grapheme spans many scalars.
            let scalars = source.unicodeScalars
            let end = scalars.index(scalars.startIndex, offsetBy: scalarLimit, limitedBy: scalars.endIndex)
                ?? scalars.endIndex
            let folded = String(scalars[..<end]).folding(options: [.caseInsensitive, .diacriticInsensitive],
                                                         locale: searchLocale)
            return (folded.split(whereSeparator: \.isWhitespace).joined(separator: " "), end != scalars.endIndex)
        }

        var wordCount: Int { wordStarts.count }

        func matchesWordStart(_ query: String, includeInitials: Bool = true) -> Bool {
            wordStarts.contains { value[$0...].hasPrefix(query) }
                || (includeInitials && PaletteIndex.isSubsequence(query, of: wordStarts.lazy.map { value[$0] }))
        }
    }

    private static func isSubsequence(_ query: String, of text: some Sequence<Character>) -> Bool {
        var pending = query.makeIterator()
        guard var next = pending.next() else { return true }
        for character in text where character == next {
            guard let following = pending.next() else { return true }
            next = following
        }
        return false
    }
}

package extension ShortcutAction {
    var paletteKeywords: [String] {
        let aliases: [String] = switch self {
        // Navigation
        case .openFolder: ["browse", "directory", "load folder"]
        case .newProject: ["create project", "hub", "home", "switch project"]
        case .openProject: ["luttyproj", "existing project", "composite json"]
        case .saveProject: ["save", "luttyproj", "write project"]
        case .saveProjectAs: ["save copy", "save a copy", "luttyproj"]
        case .closeProject: ["return to hub", "leave project", "home"]
        case .projectSettings: ["rename project", "customise tabs", "project type", "storage"]
        case .importMedia: ["import", "add files", "open media"]
        case .importStyles: ["look", "LUT", "cube"]
        case .mediaTab: ["library", "browser", "files tab"]
        case .stylesTab: ["looks", "color grade", "adjustments"]
        case .pictureTab: ["picture", "go to picture", "framing", "geometry", "crop tab", "crop", "touchup", "retouch"]
        case .videoTab: ["edit tab", "timeline tab", "cuts tab", "transitions"]
        case .audioTab: ["sound", "equalizer", "loudness"]
        case .textTab: ["titles", "captions", "overlays"]
        case .exportTab: ["render", "deliver", "save output"]
        case .unifyTab: ["unify", "compose", "montage", "auto edit", "template"]
        case .batchTab: ["bulk", "multi file", "queue"]
        case .settingsTab: ["preferences", "options", "config"]
        case .openCamera: ["sony", "a7c", "iphone", "photos", "connect", "card", "shoot", "tether", "whatsapp", "instagram", "usb"]
        case .styleAndSend: ["finish", "five stars", "picks", "looks", "crop all", "export picks", "share photos", "instagram", "whatsapp"]
        case .openModels: ["models", "plugins", "downloads", "core ml", "on-device", "ml"]
        case .helpTab: ["tutorials", "guide", "learn", "feedback"]
        case .updatesTab: ["changelog", "release notes", "what's new"]
        case .generationTab: ["ai", "openrouter", "generate"]
        case .automationTab: ["automation", "batch workflow", "macro", "repeat"]
        case .firstPage, .secondPage, .thirdPage: ["page", "section", "sub tab"]
        case .showShortcuts: ["shortcuts", "keys", "cheat sheet", "keyboard", "hotkeys"]
        case .commandPalette: ["quick open", "find command", "launcher"]
        case .toggleInspector: ["sidebar", "right panel", "inspector visibility", "properties panel"]
        case .resetUI: ["reset layout", "default layout", "restore panels", "interface"]
        case .recordTab: ["capture", "screen recording", "studio"]

        // Media & Cull
        case .previousMedia: ["prev file", "prior item", "earlier clip"]
        case .nextMedia: ["following file", "advance item", "later clip"]
        case .extendPreviousMedia: ["shift select previous", "range back", "multi select previous"]
        case .extendNextMedia: ["shift select next", "range forward", "multi select next"]
        case .openInPicture: ["edit framing", "jump to picture", "open crop", "open selected media in picture"]
        case .focusSearch: ["find", "filter box", "search field"]
        case .findSimilar: ["visual similarity", "similar photos", "matching shots"]
        case .selectVisible: ["select shown", "select all shown", "select filtered", "highlight visible"]
        case .clearSelection: ["clear selection", "deselect all", "unselect", "empty selection"]
        case .markPick: ["pick", "star", "rate", "keep", "approve"]
        case .markReject: ["flag reject", "discard", "trash flag"]
        case .clearMark: ["unflag", "unmark", "no stars", "remove stars"]
        case .toggleCullMode: ["culling", "review mode", "triage"]
        case .toggleGroupStacks: ["burst stacks", "collapse groups", "stack bursts"]
        case .toggleFaceLoupe: ["eye zoom", "face check", "focus loupe"]
        case .toggleCullOverlay: ["quality hud", "problem label", "cull badges"]
        case .compareGroupBest: ["side by side best", "two up", "best shot"]
        case .previousInGroup: ["prev burst shot", "prior in stack", "previous take"]
        case .nextInGroup: ["next burst shot", "following in stack", "next take"]
        case .cullPicks: ["picks", "cull pile", "starred"]
        case .cullReview: ["unreviewed", "cull pile", "undecided"]
        case .cullAll: ["everything", "cull pile"]
        case .toggleFiveStars: ["star", "pick and stay", "rate"]
        case .closeLook: ["zoom to eyes", "check focus", "loupe"]
        case .enhance: ["auto fix", "one press", "quick improve"]
        case .cycleMediaSelector: ["tray size", "filmstrip grid", "selector view"]
        case .toggleMediaSelector: ["hide tray", "show filmstrip", "media strip"]
        case .quickLookOriginal: ["preview original", "unmodified", "source quick look"]

        // Viewer & Playback
        case .playPause: ["transport", "playback", "resume"]
        case .stop: ["halt", "pause playback", "k shuttle"]
        case .previousFrame: ["step back", "back frame", "nudge frame left"]
        case .nextFrame: ["step forward", "advance frame", "nudge frame right"]
        case .slower: ["decrease speed", "slow motion", "half speed"]
        case .faster: ["increase speed", "speed up", "double speed"]
        case .shuttleReverse: ["j shuttle", "rewind", "backward play"]
        case .shuttleForward: ["l shuttle", "forward play", "play ahead"]
        case .fastReverse: ["fast rewind", "quick backward", "shift j"]
        case .fastForward: ["fast ahead", "quick forward", "shift l"]
        case .goToStart: ["home", "beginning", "rewind to start", "first frame"]
        case .goToEnd: ["last frame", "finish", "jump to end"]
        case .previousEdit: ["previous edit", "previous shot", "jump back a cut"]
        case .nextEdit: ["next edit", "next shot", "jump forward a cut"]
        case .backTenFrames: ["step back ten", "jump back", "rewind ten frames"]
        case .forwardTenFrames: ["step forward ten", "jump ahead", "advance ten frames"]
        case .expandPreview: ["larger preview", "bigger picture", "hide panels", "more room"]
        case .fullScreenPreview: ["fullscreen", "fill the screen", "presentation"]
        case .zoomFit: ["zoom to fit", "fit screen", "fit window", "reset zoom"]
        case .zoomActual: ["100%", "one to one", "native pixels"]
        case .toggleZoom: ["magnify", "switch zoom", "zoom fit actual"]
        case .compareCreative: ["compare styles", "before after", "original grade", "hold compare"]
        case .compareNormalized: ["log raw", "bypass input", "source compare"]
        case .toggleSafeZoneGuide: ["safe zone", "instagram", "reel", "story", "overlay", "guide", "grid crop"]
        case .toggleProfileGrid: ["profile grid", "instagram grid", "3:4", "multi preview"]

        // Timeline & Moments
        case .split: ["cut", "slice", "razor"]
        case .freezeFrame: ["hold frame", "still hold", "pause frame"]
        case .openSegmentSpeed: ["speed", "slow motion", "ramp", "retime", "conform", "segment speed"]
        case .resetSegmentSpeed: ["speed", "1x", "normal speed", "reset retime", "reset segment speed", "segment speed"]
        case .detectShots: ["scene cut", "auto cuts", "find shots"]
        case .trimStartToPlayhead: ["top", "trim in", "cut before playhead", "trim head"]
        case .trimEndToPlayhead: ["tail", "trim out", "cut after playhead", "trim tail"]
        case .trimStartEarlier: ["nudge in point earlier", "extend start", "trim start left"]
        case .trimStartLater: ["nudge in point later", "shorten start", "trim start right"]
        case .trimEndEarlier: ["nudge out point earlier", "shorten end", "trim end left"]
        case .trimEndLater: ["nudge out point later", "extend end", "trim end right"]
        case .toggleSnapping: ["snap", "magnetic snapping", "magnet", "snap to cuts"]
        case .timelineZoomIn: ["magnify timeline", "nle zoom in", "ruler closer"]
        case .timelineZoomOut: ["shrink timeline", "nle zoom out", "ruler wider"]
        case .timelineFit: ["show whole timeline", "reset timeline zoom", "nle fit"]
        case .deleteSection: ["delete shot", "remove segment", "cut section", "delete section"]
        case .rippleDelete: ["ripple delete", "auto shift", "ripple mode"]
        case .resetCuts: ["restore timeline", "clear splits", "uncut clip"]
        case .addMoment: ["mark moment", "bookmark time", "highlight clip"]
        case .findMoments: ["detect moments", "highlights", "auto moments", "interesting"]
        case .previousMoment: ["prev marker", "jump back moment", "earlier moment"]
        case .nextMoment: ["following marker", "jump forward moment", "later moment"]
        case .keepMoment: ["accept moment", "approve moment", "save moment"]
        case .dismissMoment: ["hide moment", "remove marker", "reject moment"]
        case .keepOnlyMoments: ["cut to moments", "trim to highlights", "extract moments"]
        case .toggleTimelineLanes: ["hide lanes", "show video track", "audio lane"]

        // Picture & Geometry & Retouch
        case .crop: ["framing", "reframe", "crop box"]
        case .commitCrop: ["apply framing", "accept crop", "confirm crop"]
        case .cancelCrop: ["discard crop", "exit crop", "abort framing"]
        case .cropLeft: ["pan crop left", "shift frame left", "move box left"]
        case .cropRight: ["pan crop right", "shift frame right", "move box right"]
        case .cropUp: ["pan crop up", "shift frame up", "move box up"]
        case .cropDown: ["pan crop down", "shift frame down", "move box down"]
        case .nudgeLeft: ["big crop left", "shift left 10", "fast move left"]
        case .nudgeRight: ["big crop right", "shift right 10", "fast move right"]
        case .nudgeUp: ["big crop up", "shift up 10", "fast move up"]
        case .nudgeDown: ["big crop down", "shift down 10", "fast move down"]
        case .retouch: ["heal", "blemish", "spot removal"]
        case .nextRetouchSource: ["alternate patch", "cycle source", "sample spot"]
        case .smallerRetouchBrush: ["shrink brush", "narrow spot", "decrease radius"]
        case .largerRetouchBrush: ["grow brush", "widen spot", "increase radius"]
        case .retouchSofterBrush: ["softer brush", "more feather", "decrease hardness"]
        case .retouchHarderBrush: ["harder brush", "less feather", "increase hardness"]
        case .toggleRetouchAligned: ["aligned sampling", "lock donor offset", "clone alignment"]
        case .retouchFindDust: ["sensor dust", "auto dust", "detect specks"]
        case .nextRetouchTool: ["cycle retouch brush", "switch retouch tool", "heal clone dodge"]
        case .rotateLeft: ["turn counter clockwise", "90 left", "rotate ccw"]
        case .rotateRight: ["turn clockwise", "90 right", "rotate cw"]
        case .flipHorizontal: ["mirror horizontal", "mirror left right", "flip x"]
        case .flipVertical: ["mirror vertical", "upside down", "flip y"]
        case .resetGeometry: ["clear transforms", "reset rotation", "restore geometry"]
        case .autoFrame: ["reframe", "smart crop", "auto level"]
        case .resetPicture: ["clear adjustments", "neutral tone", "zero sliders"]
        case .toggleStabilisation: ["stabilise", "stabilize", "shake", "smooth", "tripod", "rolling shutter"]
        case .pickFocusPoint: ["depth", "focus", "lens blur", "bokeh", "refocus"]
        case .toggleDepthOverlay: ["depth", "heatmap", "focus band", "depth map", "overlay"]
        case .previewFrameEffects: ["frame fx", "preview 2s", "motion blur", "temporal denoise", "optical flow"]
        case .toggleFrameEffectsPreview: ["live frame fx", "paused frame", "motion blur", "temporal denoise"]

        // Styles
        case .toggleStyle: ["disable style", "mute layer", "hide look", "toggle style"]
        case .toggleBrush: ["paint mask", "style brush", "local brush"]
        case .undoStroke: ["revert paint", "remove brushstroke", "undo mask"]
        case .moveStyleUp: ["raise layer", "reorder up", "bring forward"]
        case .moveStyleDown: ["lower layer", "reorder down", "send backward"]
        case .matchToReference: ["shot match", "color match", "match look"]
        case .toggleMatchReference: ["compare reference", "match split", "reference preview"]
        case .toggleMaskOverlay: ["show mask", "mask preview", "matte overlay", "rubylith"]
        case .invertMask: ["flip mask", "reverse mask", "outside mask"]
        case .findObjects: ["detect objects", "object mask", "track object", "find objects"]
        case .toggleStickyBrush: ["sticky object", "object brush", "smart brush", "magnet brush"]
        case .correctObjectTrack: ["fix track", "correct track", "object correction", "re-anchor object"]

        // Text
        case .addTitle: ["title card", "heading", "opening title"]
        case .addText: ["caption", "subtitle", "text overlay"]
        case .addWatermark: ["logo stamp", "copyright", "signature"]
        case .deleteOverlay: ["remove text", "delete title", "trash overlay"]

        // Delivery
        case .quickExport: ["instant export", "repeat export", "last preset"]
        case .copyForWhatsApp: ["whatsapp", "copy", "chat", "send", "share", "paste", "export"]
        case .applyBatch: ["apply to selected", "batch apply", "run batch", "enhance batch"]
        case .exportBatch: ["export selection", "bulk render", "batch deliver"]
        case .exportCollection: ["collection", "contact sheet", "save collection", "pictures"]
        case .grabFrame: ["still", "snapshot", "grab frame", "export frame"]
        case .copyFrame: ["clipboard frame", "copy still", "screenshot"]
        case .revealOutput: ["Finder", "output folder", "show export"]
        case .setReelCover: ["reel cover", "thumbnail", "poster", "instagram", "grid offset"]
        case .copyCaption: ["caption", "alt text", "post notes", "instagram", "clipboard"]
        case .shareLastExport: ["airdrop", "share", "export", "iphone", "handoff", "photos album"]

        // History & Clipboard
        case .undo: ["revert", "step back", "cancel last"]
        case .redo: ["reapply", "step forward", "restore undone"]
        case .showHistory: ["edit log", "journal", "audit trail"]
        case .resetEdits: ["clear all edits", "revert original", "start over"]
        case .copyEdits: ["copy grade", "copy settings", "copy adjustments"]
        case .pasteEdits: ["apply copied", "paste grade", "paste settings"]
        case .pasteEditsSpecial: ["selective paste", "choose groups", "paste options"]
        case .sameAsPrevious: ["match previous", "repeat last edit", "copy prior"]

        // AI Generation
        case .focusGenerationPrompt: ["prompt box", "write prompt", "ai input"]
        case .addGenerationReference: ["attach reference", "use as reference", "seed image", "add selected media as reference"]
        case .reviewGeneration: ["cost estimate", "quote", "check price"]

        // Record & Composite
        case .startRecording: ["begin capture", "stop recording", "rec toggle"]
        case .recordCaptureTab: ["camera screen", "capture subtab", "recording source"]
        case .recordCompositeTab: ["multicam", "vision mixer", "layout mixer"]
        case .recordStreamTab: ["broadcast", "live stream", "rtmp"]
        case .compositeLayout1: ["scene 1", "mixer layout 1", "preset 1"]
        case .compositeLayout2: ["scene 2", "mixer layout 2", "preset 2"]
        case .compositeLayout3: ["scene 3", "mixer layout 3", "preset 3"]
        case .compositeLayout4: ["scene 4", "mixer layout 4", "preset 4"]
        case .compositeLayout5: ["scene 5", "mixer layout 5", "preset 5"]
        case .compositeLayout6: ["scene 6", "mixer layout 6", "preset 6"]
        case .compositeLayout7: ["scene 7", "mixer layout 7", "preset 7"]
        case .compositeLayout8: ["scene 8", "mixer layout 8", "preset 8"]
        case .compositeLayout9: ["scene 9", "mixer layout 9", "preset 9"]
        case .compositeNextFocus: ["cycle speaker", "switch active source", "next camera"]
        case .compositeCutScene: ["switch scene", "cut transition", "live cut"]
        case .addSelectionToComposite: ["compose selected", "send to composite", "import to composite", "add selected media to composite"]
        case .returnToComposite: ["return to composite", "composite stage", "back to studio"]
        case .switchTrayToTakes: ["session takes", "recorded takes", "takes filter"]
        case .quickCaptureLast: ["quick capture", "til stop", "last sources", "menu bar record"]
        case .quickCaptureDesktop: ["screen capture", "main display", "desktop capture", "capture screen"]
        case .quickCaptureAllSources: ["all inputs", "camera screen mic", "multicam capture", "full studio capture"]
        case .quickCaptureWindow: ["active window", "front window", "window capture", "app window"]
        case .toggleRecordMicrophoneMute: ["mute mic", "silence microphone", "mic mute toggle", "unmute microphone"]
        }
        return aliases + [rawValue, group.rawValue]
    }
}
