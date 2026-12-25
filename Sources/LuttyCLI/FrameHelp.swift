import Foundation
import LuttyCore
import LuttySemantic

enum FrameCommands {
    static let searchValues = ["srt", "track", "text", "cue", "cue-id", "match", "subtitle-offset"]
    static let searchFlags = ["regex", "adjacent"]
    static let stillColours = ["auto", "srgb", "video"]
    static let styles = ["original", "restored", "print", "rich", "editorial"]
    private static let treatmentValues = ["still-colour", "style", "lut", "strength", "book-style", "book-lut", "book-strength"]
    private static let treatmentUsage = "[--still-colour auto|srgb|video] [--style NAME | --lut FILE] [--strength N] [--book-style NAME | --book-lut FILE] [--book-strength N]"
    static let selectionValues = ["at", "from", "to", "moments", "anchor", "offset", "around", "before", "after",
                                  "count", "step-frames", "distribution", "sigma", "seed", "render", "pick", "visual", "reference",
                                  "favourites", "limit", "quality", "proximity", "diversity", "relevance",
                                  "credit-title", "credit-srt", "credit-track", "credit-scale", "credit-font", "subtitle-font"] + treatmentValues
    static let selectionFlags = ["moment-ranges", "during-cue", "all-matches", "random", "include-frame-fx", "credit-subtitle"]
    static let commands: [Command] = [
        Command("frames tracks VIDEO", 1...1),
        Command("frames find [VIDEO] (--srt FILE_OR_DIR | --track INDEX) [--text QUERY [--regex] [--adjacent] | --cue N | --cue-id N] [--match N] [--context N] [--subtitle-offset S]",
                0...1, values: searchValues + ["context"], flags: searchFlags),
        Command("frames extract [VIDEO] [DIR] [--at TIME,... | --from T --to T | --srt FILE | --track INDEX | --moments kept | --plan FILE] [--text QUERY] [--cue N] [--around S] [--count N] [--step-frames N | --distribution uniform|normal] [--pick MODE] [--visual TEXT] [--reference FILE] \(treatmentUsage) [--credit-title TITLE] [--credit-subtitle | --credit-srt FILE | --credit-track INDEX] [--credit-font FAMILY] [--subtitle-font FAMILY] [--credit-scale N] [--dry-run] (see lutty-cli help frames)",
                0...2, values: searchValues + selectionValues + ["plan", "save-plan", "sheet-only", "sheet", "format"],
                flags: searchFlags + selectionFlags + ["dry-run", "contact-sheet", "include-text"]),
        Command("frames treat INPUT OUTPUT \(treatmentUsage) (see lutty-cli help frames)",
                2...2, values: treatmentValues),
    ]

    static var features: [String: Any] {
        ["help": "lutty-cli help frames", "modes": FrameFinder.modes, "planVersion": 1,
         "sequence": ["option": "--step-frames", "maxCount": 200, "render": "source"] as [String: Any],
         "treatment": ["styles": styles, "stillColours": stillColours, "lut": "cube",
                       "layers": ["film", "book"], "extractDefault": "auto", "treatDefault": "srgb"] as [String: Any],
         "visualTextConfigured": SemanticModel.fromEnvironment() != nil,
         "ffmpegAvailable": MediaFormats.ffmpegAvailable,
         "formats": ["png", "jpeg"], "distributions": ["uniform", "normal"]]
    }

    static var guide: [String: Any] {
        ["guide": help, "features": features, "commands": commands.map {
            ["usage": $0.usage, "values": $0.options.filter(\.value).keys.sorted(),
             "flags": $0.options.filter { !$0.value }.keys.sorted()] as [String: Any]
        }]
    }

    static var help: String {
        """
        Find Frames — search dialogue, review timestamps and extract real video stills
        Run lutty-cli --json help frames for machine-readable options and local capabilities.
        No workspace is needed. Quote paths and query strings. Use a fresh output directory.

        1. Find a line. External SRT/WebVTT search needs no video. For embedded text,
           use the stream id returned by tracks. MKV and embedded streams need ffmpeg + ffprobe.
          lutty-cli frames find --srt Film.en.srt --text "come home" --context 1
          lutty-cli frames tracks Film.mkv
          lutty-cli frames find Film.mkv --track 3 --text "come home"
          lutty-cli frames find --srt ./subtitles --text "come home"

        2. Inspect a plan before writing. --cue selects the printed number. --cue-id
           selects the file-order id returned by find, including when numbers repeat.
          lutty-cli frames extract Film.mkv ./stills --srt Film.en.srt --cue-id 19 --around 2.5 --count 5 --dry-run
          lutty-cli frames extract Film.mkv --srt Film.en.srt --text "come home" --all-matches --around 4 --pick diverse --count 3 --sheet-only review.jpg --save-plan picks.json

        3. Replay reviewed picks. Remove unwanted entries from the picks array first
           if needed. Keep identity, clocks, group indices and source file unchanged.
          lutty-cli frames extract Film.mkv ./keepers --plan picks.json

        4. Or gather picks and photos from several films into a book. The files must be in the project.
          lutty-cli --project Book.luttyproj collection create "Autumn Book"
          lutty-cli --project Book.luttyproj collection add "Autumn Book" Film.mkv --plan picks.json --picks 1,3
          lutty-cli --project Book.luttyproj collection add "Autumn Book" cover.jpg --position 1
          lutty-cli --project Book.luttyproj collection proof "Autumn Book" review.pdf --captions

        Other recipes
          lutty-cli frames extract Film.mp4 ./exact --at 62.125,00:02:03.500
          lutty-cli frames extract Film.mp4 ./consecutive --at 62.125 --count 12 --step-frames 1
          lutty-cli frames extract Film.mkv ./stride --track 3 --cue-id 19 --anchor start --count 8 --step-frames 4
          lutty-cli frames extract Film.mp4 ./sample --from 60 --to 90 --count 6 --distribution uniform
          lutty-cli frames extract Film.mp4 ./credits --at 62.125 --credit-title 'Film (2026)' --credit-srt Film.en.srt
          lutty-cli frames extract Film.mkv ./lines --track 3 --cue-id 19 --credit-title 'Film (2026)' --credit-subtitle
          lutty-cli frames extract Film.mp4 ./near --at 01:25.000 --around 3 --count 7 --distribution normal
          lutty-cli frames extract Film.mp4 ./shots --from 60 --to 90 --pick per-shot --contact-sheet
          lutty-cli frames extract Film.mp4 ./reaction --srt Film.en.srt --text goodbye --match 1 --anchor end --after 4 --pick reaction --count 2
          lutty-cli frames extract Film.mp4 ./similar --reference still.png --count 8
          lutty-cli frames extract Film.mp4 ./visual --visual "a wide shot at sunset" --count 6
          lutty-cli --project Film.luttyproj frames extract ./marked --moments kept --render edited

        Select one input
          --srt FILE or --track INDEX with --text QUERY [--regex] [--adjacent],
          --cue N or --cue-id N. Omit the filter to list every cue. Use --match N
          (1-based chronological hit) or --all-matches for multiple extraction hits.
          --context N adds neighbours to find. --subtitle-offset S shifts all cues later
          for positive S. --anchor start|middle|end defaults to middle. --offset S
          moves the anchor. --during-cue limits samples to the adjusted cue.
          --at TIME[,TIME...] or --from TIME --to TIME, in seconds, MM:SS.sss or
          HH:MM:SS.sss. Ends are exclusive. --around S spans S seconds on EACH side.
          Alternatively --before S and/or --after S give asymmetric windows.
          With --project PATH.luttyproj or --workspace FILE before frames, omit VIDEO.
          --moments kept uses marked points. Add --moment-ranges to sample their spans.
          --render source (default) uses clean source pixels with normal input handling.
          --render edited uses project edits and edited time for --at and ranges.
          Subtitles and Moments always start in source time. --include-frame-fx
          opts into the temporal effects of an edited grade.

        Pick
          --count N per target (1 exact, 5 per interval, 1 for best, all for per-shot).
          --step-frames N --count K starts at the nearest actual source frame to
          each --at, subtitle anchor or kept Moment. N=1 is consecutive, N=4 takes
          every fourth presentation sample even on variable-rate video. K=1…200
          includes the first frame. Stops early with a warning at the end of the video.
          Use source points only, without windows, time distributions or smart ranking.
          --distribution uniform|normal uses fixed bin centres or truncated quantiles.
          --sigma S defaults to width / 6. --random --seed N gives repeatable draws.
          --pick sample (default), best (quality), diverse (variety), per-shot (cuts),
          portrait (faces), cinematic (aesthetics), reaction (face and timing heuristic),
          storyboard (coverage), visual or personal. Smart modes without a time selector
          scan the whole video. --limit N bounds candidate analysis (default 600, maximum 1200).
          --visual TEXT uses OpenCLIP from LUTTY_SEMANTIC_MODEL_DIR when configured.
          Otherwise Apple Vision matches English subject labels and close-up/wide cues.
          This fallback cannot interpret relationships. Check warnings and reasons.
          --reference IMAGE and --favourites DIR use local images. No model downloads.
          Tune --quality, --relevance, --diversity and --proximity with weights from 0 to 1.
          Semantic text model configured: \(SemanticModel.fromEnvironment() != nil ? "yes" : "no").
          FFmpeg tools available: \(MediaFormats.ffmpegAvailable ? "yes" : "no").

        Photographic treatments
          lutty-cli frames extract Film.mp4 ./stills --at 62.125 --style restored --strength 0.6 --book-style editorial --book-strength 0.3
          lutty-cli frames treat clean.jpg proof.png --lut Film.cube --strength 0.25 --book-lut Book.cube --book-strength 0.4
          --still-colour auto (extract default) matches clean SDR display video.
          Use srgb for the previous colour-managed result or video for SDR video matching.
          frames treat INPUT OUTPUT accepts JPEG or PNG without a project or workspace.
          It defaults to srgb. Use --still-colour video once on an older Lutty SDR still
          to compensate for the earlier conversion. Always start from an ungraded copy.
          Choose a film layer with --style NAME or --lut FILE.cube and an optional
          second layer with --book-style NAME or --book-lut FILE.cube. Both support
          original (off), restored, print, rich and editorial. Mix each independently
          with --strength and --book-strength, from 0 to 1 (default 1).
          Order is colour conversion, film, book, then credits. Both layers default
          to off and leave frame selection unchanged. For --plan replay keep LUTs
          unchanged at their recorded paths and omit treatment flags.

        Deliver
          --format png|jpeg, --contact-sheet (DIR/contact-sheet.jpg), --sheet PATH
          or --sheet-only PATH. --save-plan FILE writes a reusable JSON selection.
          Credits are off by default. --credit-title 'Film (year)' adds
          Film (year) · HH:MM:SS at the top right of stills and sheet thumbnails.
          The grey label fits the text. The clock uses elapsed time (edited time
          for edited output). Translucent light grey subtitles with a black outline
          sit at the bottom centre without a bar. The font uses italics when available.
          --credit-subtitle uses the selected --srt or --track at each resolved
          source frame, including outside the matched cue.
          --credit-srt FILE (SRT/WebVTT) or --credit-track INDEX
          selects subtitles independently, e.g. with --at. --subtitle-offset shifts
          cues without moving explicit times. Without a title, silent frames stay clean.
          --credit-font FAMILY sets the title and clock. --subtitle-font FAMILY
          sets the dialogue. Both default to Charter. Quote installed family names
          with spaces, e.g. --credit-font 'Helvetica Neue' --subtitle-font Georgia.
          --credit-scale 0.75..1.5 defaults to 1. Long titles and subtitles (two lines)
          are truncated. Keep sidecars and selected fonts available for --plan replay.
          --include-text stores matched dialogue in JSON separately from image credits.
          --dry-run writes no outputs. Existing files are never replaced.
          If DIR already holds a set, every name in the new one ends with a number:
          frames-2.json, contact-sheet-2.jpg. setNumber gives that number.
          A --sheet, --sheet-only or --save-plan file that exists is an error.
          stdout is one JSON object with version, ok and result or error.
          find returns matches, count and warnings. extract returns count, picks,
          targets, warnings and output paths. Picks contain requested, time, source,
          rational value/timescale, groups (zero-based target indices), score and reasons.
          The manifest (DIR/frames.json) is replayable. Inspect warnings for clips and shortfalls.
          Exit 0 success (including no find hits), 2 E_USAGE for arguments, 1 for
          operational errors. E_EXISTS needs fresh paths. Replan after source or edit changes.
        """
    }
}
