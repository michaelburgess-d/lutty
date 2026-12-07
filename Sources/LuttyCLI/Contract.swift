import Foundation
import LuttyCore

struct Command {
    let id: String
    let nameWords: Int
    let arguments: ClosedRange<Int>
    let options: [String: Bool]
    let repeatable: Set<String>
    let usage: String
    let status: String

    init(_ usage: String, _ arguments: ClosedRange<Int> = 0...0, values: [String] = [],
         flags: [String] = [], repeatable: [String] = [], status: String = "ready", nameWords: Int = 2) {
        self.id = usage.split(separator: " ").prefix(nameWords).joined(separator: " ")
        self.nameWords = nameWords
        self.arguments = arguments
        self.options = Dictionary(uniqueKeysWithValues: values.map { ($0, true) } + flags.map { ($0, false) })
        self.repeatable = Set(repeatable)
        self.usage = usage
        self.status = status
    }

    static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    private static let nameLengths = Set(all.map(\.nameWords)).sorted(by: >)

    static func match(_ tokens: ArraySlice<String>) -> Command? {
        for length in nameLengths where tokens.count >= length {
            if let command = byID[tokens.prefix(length).joined(separator: " ")] { return command }
        }
        return nil
    }

    private static let unifyValues = ["files-from", "scope", "style", "options", "options-file", "workflow", "library"]
    private static let unifyWorkflow = "[--workflow WORKFLOW [--saved] [--library PATH]]"
    private static let recordPlanValues = [
        "camera", "microphone", "display", "window", "app", "background", "content",
        "layout", "screen-fps", "camera-codec", "screen-codec", "mic-channels", "hdr", "folder", "name",
    ]
    private static let recordPlanFlags = [
        "system-audio", "voice-wav", "copy-attachments", "full-retina", "pointer-log", "hide-cursor",
    ]
    private static let recordPlanOptions = "[--camera ID] [--microphone ID] [--mic-channels mono|1|2|stereo] [--hdr on|off] [--display ID | --window ID | --app BUNDLEID [--display ID]] [--system-audio] [--voice-wav] [--background PATH] [--content PATH,...] [--copy-attachments] [--layout ID] [--screen-fps 30|60] [--full-retina] [--pointer-log] [--hide-cursor] [--camera-codec hevc|h264|prores] [--screen-codec hevc|h264|prores] --folder PATH [--name NAME]"

    static let all: [Command] = [
        .init("workspace init"),
        .init("workspace status"),
        .init("workspace defaults [--input PROFILE] [--auto MODE] [--enhance on|off] [--analyze on|off]",
              values: ["input", "auto", "enhance", "analyze"]),
        .init("workspace recent"),
        .init("workspace relink OLD NEW", 2...2),
        .init("media open FOLDER [--recursive]", 1...1, flags: ["recursive"]),
        .init("media add PATH...", 1...5_000),
        .init("media drop PATH...", 1...5_000),
        .init("media list [--kind all|still|video] [--search TEXT] [--sort name|modified|captured|duration|size|score|burst|interest|moments] [--group day|event|place|camera|orientation] [--mark all|pick|reject|unmarked] [--orientation landscape|portrait|square] [--min-seconds N] [--max-seconds N] [--has-audio] [--hdr] [--has-location] [--flag too-short|duplicate|accidental] [--moments has-moments|no-moments|not-analyzed]",
              values: ["kind", "search", "sort", "group", "mark", "orientation", "min-seconds", "max-seconds", "flag", "moments"],
              flags: ["has-audio", "hdr", "has-location"]),
        .init("media filter [--kind all|still|video] [--search TEXT] [--sort name|modified] [--mark all|pick|reject|unmarked]",
              values: ["kind", "search", "sort", "mark"]),
        .init("media search QUERY [--mode hybrid|filename|semantic] [--threshold N] [--limit N] [--select]",
              1...1, values: ["mode", "threshold", "limit"], flags: ["select"]),
        .init("media similar PATH [--limit N] [--backend auto|vision|openclip] [--select]",
              1...1, values: ["limit", "backend"], flags: ["select"]),
        .init("media index [--force] [--status]",
              flags: ["force", "status"]),
        .init("media mark pick|reject|unmarked [--scope SCOPE]", 1...1, values: ["scope"]),
        .init("media select PATH... [--extend]", 1...5_000, flags: ["extend"]),
        .init("media move previous|next [--extend]", 1...1, flags: ["extend"]),
        .init("media info [PATH]", 0...1),
        .init("media versions [--confirm] [--reject-duplicates] [--record-trim-moments] [--overwrite] [--dry-run]",
              flags: ["confirm", "reject-duplicates", "record-trim-moments", "overwrite", "dry-run"]),
        .init("media places [--resolve] [--clear]", flags: ["resolve", "clear"]),
        .init("media moments analyze [--scope all|filtered|selection|current] [--force] [--dump-signals PATH]",
              values: ["scope", "dump-signals"], flags: ["force"], nameWords: 3),
        .init("media moments list [--file PATH] [--state suggested|kept|dismissed|all]", values: ["file", "state"], nameWords: 3),
        .init("media moments add SECONDS [--start S] [--end S] [--label TEXT]", 1...1, values: ["start", "end", "label"], nameWords: 3),
        .init("media moments set ID [--start S] [--end S] [--state kept|dismissed]", 1...1, values: ["start", "end", "state"], nameWords: 3),
        .init("media moments remove ID", 1...1, nameWords: 3),
        .init("media moments keep-only [--file PATH] [--state auto|kept|all] [--dry-run]",
              values: ["file", "state"], flags: ["dry-run"], nameWords: 3),
        .init("media cull analyze [--scope all|filtered|selection] [--force]", values: ["scope"], flags: ["force"], nameWords: 3),
        .init("media cull list [--filter all|unreviewed|picks|rejects|best|issues] [--sort quality|group|name]",
              values: ["filter", "sort"], nameWords: 3),
        .init("media cull groups [--sensitivity tight|normal|loose]", values: ["sensitivity"], nameWords: 3),
        .init("media cull auto-pick [--sensitivity tight|normal|loose] [--overwrite] [--dry-run]",
              values: ["sensitivity"], flags: ["overwrite", "dry-run"], nameWords: 3),
        .init("media cull reject-flagged [--blurry] [--utility] [--eyes-closed] [--exposure] [--overwrite] [--dry-run]",
              flags: ["blurry", "utility", "eyes-closed", "exposure", "overwrite", "dry-run"], nameWords: 3),
        .init("media missing list", nameWords: 3),
        .init("media missing relink MISSING REPLACEMENT", 2...2, nameWords: 3),
        .init("media missing dismiss [PATH] [--all]", 0...1, flags: ["all"], nameWords: 3),
        .init("media poster OUTPUT [--file PATH] [--long-edge PIXELS]", 1...1, values: ["file", "long-edge"]),
        .init("look import PATH... [--role creative|input] [--gamut PROFILE]", 1...5_000, values: ["role", "gamut"]),
        .init("look list [--search TEXT]", values: ["search"]),
        .init("look inspect LOOK", 1...1),
        .init("look remove LOOK", 1...1),
        .init("look select LOOK [--strength NUMBER]", 1...1, values: ["strength"]),
        .init("look preview LOOK OUTPUT [--time SECONDS] [--strength NUMBER] [--long-edge PIXELS]", 2...2,
              values: ["time", "strength", "long-edge"]),
        .init("look compare creative|normalized OUTPUT [--time SECONDS]", 2...2, values: ["time"]),
        .init("look thumbnails DIRECTORY [--time SECONDS] [--long-edge PIXELS]", 1...1,
              values: ["time", "long-edge"]),
        .init("look apply [--scope current|selection|filtered] [--include-input] [--dry-run]",
              values: ["scope"], flags: ["include-input", "dry-run"]),
        .init("grade show [--file PATH]", values: ["file"]),
        .init("grade input PROFILE [--lut LOOK] [--rendering neutral|standard|punchy]", 1...1,
              values: ["lut", "rendering"]),
        .init("grade auto MODE", 1...1),
        .init("grade analyze [--file PATH]", values: ["file"]),
        .init("grade match apply --reference PATH [--reference-time S] [--reference-mode graded|source] [--file PATH | --scope SCOPE] [--shot ID|INDEX] [--strength N] [--tone-strength N] [--color-strength N] [--skin-aware|--no-skin-aware] [--skin-protection N] [--dry-run] [--no-cache]",
              values: ["reference", "reference-time", "reference-mode", "file", "scope", "shot", "strength", "tone-strength", "color-strength", "skin-protection"],
              flags: ["skin-aware", "no-skin-aware", "dry-run", "no-cache"], nameWords: 3),
        .init("grade match show [--file PATH] [--shot ID|INDEX]", values: ["file", "shot"], nameWords: 3),
        .init("grade match set [--file PATH | --scope SCOPE] [--shot ID|INDEX] [--strength N] [--tone-strength N] [--color-strength N] [--exposure EV] [--warmth N] [--tint N] [--contrast N] [--skin-aware|--no-skin-aware] [--skin-protection N] [--enabled true|false] [--dry-run]",
              values: ["file", "scope", "shot", "strength", "tone-strength", "color-strength", "exposure", "warmth", "tint", "contrast", "skin-protection", "enabled"],
              flags: ["skin-aware", "no-skin-aware", "dry-run"], nameWords: 3),
        .init("grade match remove [--file PATH | --scope SCOPE] [--shot ID|INDEX] [--dry-run]",
              values: ["file", "scope", "shot"], flags: ["dry-run"], nameWords: 3),
        .init("auto bias list", nameWords: 3),
        .init("auto bias set JSON [--camera-make MAKE] [--camera-model MODEL] [--profile PROFILE] [--kind still|video] [--strength N]", 1...1,
              values: ["camera-make", "camera-model", "profile", "kind", "strength"], nameWords: 3),
        .init("auto bias remove [--camera-make MAKE] [--camera-model MODEL] [--profile PROFILE] [--kind still|video]",
              values: ["camera-make", "camera-model", "profile", "kind"], nameWords: 3),
        .init("auto bias save-from [PATH]", 0...1, nameWords: 3),
        .init("auto bias update [--scope SCOPE]", values: ["scope"], nameWords: 3),
        .init("style auto [--method balanced|subtle|levels] [--controls LIST] [--file PATH | --scope SCOPE] [--time SECONDS] [--dry-run]",
              values: ["method", "controls", "file", "scope", "time"], flags: ["dry-run"]),
        .init("style methods"),
        .init("style suggest [--file PATH] [--limit N]", values: ["file", "limit"]),
        .init("style layers list [--file PATH]", values: ["file"], nameWords: 3),
        .init("style layers add LOOK [--strength N] [--at INDEX] [--file PATH]", 1...1,
              values: ["strength", "at", "file"], nameWords: 3),
        .init("style layers add-adjustment [--preset PRESET] [--name NAME] [--mask whole|brush|inverseBrush|smart:KIND] [--strength N] [--at INDEX] [--adjustments JSON] [--file PATH]",
              values: ["preset", "name", "mask", "strength", "at", "adjustments", "file"], nameWords: 3),
        .init("style layers move-adjustments [--controls LIST] [--fill] [--name NAME] [--file PATH]",
              values: ["controls", "name", "file"], flags: ["fill"], nameWords: 3),
        .init("style layers set ID JSON [--file PATH]", 2...2, values: ["file"], nameWords: 3),
        .init("style layers move ID INDEX [--file PATH]", 2...2, values: ["file"], nameWords: 3),
        .init("style layers remove ID [--file PATH]", 1...1, values: ["file"], nameWords: 3),
        .init("style custom list", nameWords: 3),
        .init("style custom save NAME [--layer ID] [--file PATH]", 1...1, values: ["layer", "file"], nameWords: 3),
        .init("style custom apply TARGET [--mode only|stack|brush|brush-out] [--file PATH]", 1...1,
              values: ["mode", "file"], nameWords: 3),
        .init("style custom rename TARGET NAME", 2...2, nameWords: 3),
        .init("style custom delete TARGET", 1...1, nameWords: 3),
        .init("mask objects [--time SECONDS] [--min-confidence N] [--file PATH]",
              values: ["time", "min-confidence", "file"]),
        .init("mask set --layer LAYER --kind whole|subject|person|click|object|depth|brush|hair|skin|sky [--person LIST] [--point X,Y,SIGN] [--points LIST] [--box X,Y,W,H] [--object INDEX] [--seed-point X,Y] [--name NAME] [--near N] [--far N] [--falloff N] [--invert] [--feather N] [--expand N] [--fine-edges on|off] [--time SECONDS] [--file PATH]",
              values: ["layer", "kind", "person", "point", "points", "box", "object", "seed-point", "name", "near", "far", "falloff", "feather", "expand", "fine-edges", "time", "file"],
              flags: ["invert"], repeatable: ["point"]),
        .init("mask click --layer LAYER [--point X,Y,SIGN] [--points LIST] [--box X,Y,W,H] [--clear-prompts] [--invert] [--feather N] [--expand N] [--fine-edges on|off] [--time SECONDS] [--file PATH]",
              values: ["layer", "point", "points", "box", "feather", "expand", "fine-edges", "time", "file"],
              flags: ["clear-prompts", "invert"], repeatable: ["point"]),
        .init("mask correct --layer LAYER --time SECONDS [--object INDEX | --box X,Y,W,H | --seed-point X,Y] [--file PATH]",
              values: ["layer", "time", "object", "box", "seed-point", "file"]),
        .init("mask track --layer LAYER [--scope segment|clip] [--time SECONDS] [--force] [--file PATH]",
              values: ["layer", "scope", "time", "file"], flags: ["force"]),
        .init("mask duplicate-inverted --layer LAYER [--file PATH]", values: ["layer", "file"]),
        .init("mask track-brush --layer LAYER [--scope segment|clip] [--time SECONDS] [--file PATH]",
              values: ["layer", "scope", "time", "file"]),
        .init("mask clear --layer LAYER [--file PATH]", values: ["layer", "file"]),
        .init("mask status --layer LAYER [--file PATH]", values: ["layer", "file"]),
        .init("mask export --layer LAYER OUTPUT [--time SECONDS] [--file PATH] [--raw]", 1...1,
              values: ["layer", "time", "file"], flags: ["raw"]),
        .init("depth analyze [--scope frame|shot|clip] [--time SECONDS] [--file PATH] [--force]",
              values: ["scope", "time", "file"], flags: ["force"]),
        .init("depth blur [--amount N] [--focus N] [--range N] [--focus-point X,Y] [--focus-mode auto-foreground|manual|point] [--highlight-boost N] [--aperture circular|7-blade|9-blade|oval] [--edge-protect N] [--reset] [--file PATH | --scope SCOPE] [--dry-run]",
              values: ["amount", "focus", "range", "focus-point", "focus-mode", "highlight-boost", "aperture", "edge-protect", "file", "scope"],
              flags: ["reset", "dry-run"]),
        .init("depth haze [--amount N] [--start N] [--falloff N] [--tint N] [--reset] [--file PATH | --scope SCOPE] [--dry-run]",
              values: ["amount", "start", "falloff", "tint", "file", "scope"],
              flags: ["reset", "dry-run"]),
        .init("depth export OUTPUT [--time SECONDS] [--file PATH]", 1...1,
              values: ["time", "file"]),
        .init("depth status [--file PATH]", values: ["file"]),
        .init("edit recipe [JSON] [--recipe-file PATH] [--scope current|selection|filtered|picked|all] [--groups LIST]", 0...1,
              values: ["scope", "recipe-file", "groups"]),
        .init("edit copy-from PATH [--groups LIST] [--scope SCOPE] [--dry-run]", 1...1,
              values: ["groups", "scope"], flags: ["dry-run"]),
        .init("edit enhance [--steps LIST | --off LIST | --on LIST] [--file PATH | --scope SCOPE] [--unedited] [--dry-run]",
              values: ["steps", "off", "on", "file", "scope"], flags: ["unedited", "dry-run"]),
        .init("edit reset [--file PATH]", values: ["file"]),
        .init("edit reel-cover [--time SECONDS] [--grid-offset X] [--clear] [--file PATH]",
              values: ["time", "grid-offset", "file"], flags: ["clear"]),
        .init("notes get [--file PATH]", values: ["file"]),
        .init("notes set [--caption TEXT] [--alt-text TEXT] [--file PATH]",
              values: ["caption", "alt-text", "file"]),
        .init("notes clear [--file PATH]", values: ["file"]),
        .init("history list"),
        .init("history undo [--scope SCOPE] [--to SEQUENCE]", values: ["scope", "to"]),
        .init("history redo"),
        .init("recipe save NAME OUTPUT [--groups LIST] [--auto-frame]", 2...2, values: ["groups"], flags: ["auto-frame"]),
        .init("automation list [--library PATH]", values: ["library"]),
        .init("automation inspect NAME_OR_ID [--library PATH]", 1...1, values: ["library"]),
        .init("automation export NAME_OR_ID OUTPUT [--library PATH]", 2...2, values: ["library"]),
        .init("automation validate WORKFLOW [--saved] [--library PATH]", 1...1, values: ["library"], flags: ["saved"]),
        .init("automation preview WORKFLOW [--saved] [--library PATH] [--scope SCOPE | --file PATH | --files-from PATH]",
              1...1, values: ["library", "scope", "file", "files-from"], flags: ["saved"]),
        .init("automation apply WORKFLOW [--saved] [--library PATH] [--scope SCOPE | --file PATH | --files-from PATH]",
              1...1, values: ["library", "scope", "file", "files-from"], flags: ["saved"]),
        .init("automation run WORKFLOW [DIRECTORY] [--saved] [--library PATH] [--scope SCOPE | --file PATH | --files-from PATH] [--preset ID]... [--set NAME] [--aspect keep|set] [--location include|omit] [--strip-gps] [--metadata include|omit] [--dpi N] [--settings JSON | --settings-file PATH] [--dry-run | --enqueue]",
              1...2, values: ["library", "scope", "file", "files-from", "preset", "set", "aspect", "location", "metadata", "dpi", "settings", "settings-file"],
              flags: ["saved", "strip-gps", "dry-run", "enqueue"], repeatable: ["preset"]),
        .init("automation graph inspect WORKFLOW [--saved] [--library PATH]",
              1...1, values: ["library"], flags: ["saved"], nameWords: 3),
        .init("automation graph templates", nameWords: 3),
        .init("automation graph set WORKFLOW OUTPUT [--saved] [--library PATH] [--graph JSON | --graph-file PATH] [--node-id UUID] [--condition JSON | --condition-file PATH] [--enabled true|false] [--tidy]",
              2...2, values: ["library", "graph", "graph-file", "node-id", "condition", "condition-file", "enabled"],
              flags: ["saved", "tidy"], nameWords: 3),
        .init("automation dry-run WORKFLOW [--saved] [--library PATH] [--scope SCOPE | --file PATH | --files-from PATH]",
              1...1, values: ["library", "scope", "file", "files-from"], flags: ["saved"]),
        .init("text presets"),
        .init("text list [--file PATH]", values: ["file"]),
        .init("text add [--preset NAME] [--content TEXT] [--x X] [--y Y] [--start S] [--end S] [--backing none|pill|lower-third-bar|frosted] [--backing-color HEX] [--backing-opacity N] [--accent-color HEX] [--stroke-color HEX] [--stroke-width PX] [--shadow-opacity N] [--enter-animation KIND] [--exit-animation KIND] [--enter-duration SECONDS] [--exit-duration SECONDS] [--file PATH]",
              values: ["preset", "content", "x", "y", "start", "end",
                       "backing", "backing-color", "backing-opacity", "accent-color",
                       "stroke-color", "stroke-width", "shadow-opacity",
                       "enter-animation", "exit-animation", "enter-duration", "exit-duration", "file"]),
        .init("text set ID [JSON] [--content TEXT] [--x X] [--y Y] [--start S] [--end S] [--backing none|pill|lower-third-bar|frosted] [--backing-color HEX] [--backing-opacity N] [--accent-color HEX] [--stroke-color HEX] [--stroke-width PX] [--shadow-opacity N] [--enter-animation KIND] [--exit-animation KIND] [--enter-duration SECONDS] [--exit-duration SECONDS] [--file PATH]",
              1...2,
              values: ["content", "x", "y", "start", "end",
                       "backing", "backing-color", "backing-opacity", "accent-color",
                       "stroke-color", "stroke-width", "shadow-opacity",
                       "enter-animation", "exit-animation", "enter-duration", "exit-duration", "file"]),
        .init("text remove ID [--file PATH]", 1...1, values: ["file"]),
        .init("shortcuts list [--profile PATH]", values: ["profile"]),
        .init("shortcuts validate PATH", 1...1),
        .init("shortcuts export OUTPUT [--profile PATH]", 1...1, values: ["profile"]),
        .init("palette search QUERY [--limit N]", 1...1, values: ["limit"]),
        .init("models list [--status installed|available|bundled|system|all] [--feature FEATURE]",
              values: ["status", "feature"]),
        .init("models fetch [ID...] [--all] [--force]", 0...10_000, flags: ["all", "force"]),
        .init("models remove [ID...] [--all]", 0...10_000, flags: ["all"]),
        .init("models verify [ID...]", 0...10_000),
        .init("analysis status [--feature FEATURE]", values: ["feature"]),
        .init("analysis clear [--feature FEATURE]", values: ["feature"]),
        .init("analysis resume [JOB_ID] [--all] [--reason low-power-mode|thermal|playing|user]",
              0...1, values: ["reason"], flags: ["all"]),
        .init("analysis run-now [JOB_ID] [--all] [--reason low-power-mode|thermal|playing|user]",
              0...1, values: ["reason"], flags: ["all"]),
        .init("shots detect PATH [--engine auto|heuristic] [--sensitivity low|balanced|high] [--min-shot-seconds N] [--no-cache]",
              1...1, values: ["engine", "sensitivity", "min-shot-seconds"], flags: ["no-cache"]),
        .init("shots split PATH [--at SECONDS,... | --from-detect] [--engine auto|heuristic] [--sensitivity low|balanced|high] [--min-shot-seconds N] [--no-cache]",
              1...1, values: ["at", "engine", "sensitivity", "min-shot-seconds"], flags: ["from-detect", "no-cache"]),
        .init("generate models [--kind image|video|svg] [--refresh]", values: ["kind"], flags: ["refresh"]),
        .init("generate plan REQUEST.json", 1...1),
        .init("generate cleanup SOURCE --target photo|frame|clip --model ID [--time SECONDS] [--input PROFILE] [--mode denoise|color|custom] [--prompt TEXT] [--max-cost-usd AMOUNT]", 1...1,
              values: ["target", "model", "time", "input", "mode", "prompt", "max-cost-usd"]),
        .init("generate submit REQUEST.json --max-cost-usd AMOUNT", 1...1, values: ["max-cost-usd"]),
        .init("generate jobs"),
        .init("generate status JOB", 1...1),
        .init("generate wait JOB", 1...1),
        .init("generate download JOB [--import]", 1...1, flags: ["import"]),
        .init("generate budget [--per-job-usd AMOUNT|off] [--period-usd AMOUNT|off] [--period-days DAYS]",
              values: ["per-job-usd", "period-usd", "period-days"]),
        .init("generate key-status"),
        .init("timeline list"),
        .init("timeline inspect [--file PATH]", values: ["file"]),
        .init("timeline split SECONDS", 1...1),
        .init("timeline speed ID|INDEX RATE [--pitch keep|varispeed|mute] [--method auto|nearest|blend|optical-flow] [--retime-overlays]", 2...2,
              values: ["pitch", "method"], flags: ["retime-overlays"]),
        .init("timeline ramp ID|INDEX [--points JSON] [--preset ease-in|ease-out|dip|off] [--pitch keep|varispeed|mute] [--method auto|nearest|blend|optical-flow] [--retime-overlays]", 1...1,
              values: ["points", "preset", "pitch", "method"], flags: ["retime-overlays"]),
        .init("timeline conform --fps off|23.976|24|25|29.97|30 [--retime-overlays]", 0...0,
              values: ["fps"], flags: ["retime-overlays"]),
        .init("timeline freeze SECONDS [--duration SECONDS] [--retime-overlays]", 1...1,
              values: ["duration"], flags: ["retime-overlays"]),
        .init("timeline trim ID|INDEX --edge leading|trailing --delta SECONDS [--keep-gap] [--retime-overlays]", 1...1,
              values: ["edge", "delta"], flags: ["keep-gap", "retime-overlays"]),
        .init("timeline remove-cut JOIN_ID|LEFT_ID [RIGHT_ID]", 1...2),
        .init("timeline close-gap ID|INDEX [--retime-overlays]", 1...1, flags: ["retime-overlays"]),
        .init("timeline delete ID [--keep-gap]", 1...1, flags: ["keep-gap"]),
        .init("timeline transition set SECTION_OR_CUT_INDEX --kind dissolve|dip-black|dip-white|slide|wipe|whip-blur|zoom-cut|flash|film-burn [--duration SECONDS] [--direction left|right|up|down] [--feather N] [--audio-crossfade SECONDS] [--audio-split SECONDS]",
              1...1,
              values: ["kind", "duration", "direction", "feather", "audio-crossfade", "audio-split"],
              nameWords: 3),
        .init("timeline transition clear SECTION_OR_CUT_INDEX", 1...1, nameWords: 3),
        .init("timeline audio-split set SECTION_OR_CUT_INDEX SECONDS", 2...2, nameWords: 3),
        .init("timeline reset"),
        .init("motion preset none|ken-burns-in|ken-burns-out|drift-left|drift-right|punch-in|dynamic-zoom [--playhead SECONDS] [--file PATH]",
              1...1, values: ["playhead", "file"]),
        .init("motion keyframe set scale|pan-x|pan-y|rotation|opacity --at SECONDS --value NUMBER [--easing linear|ease-in|ease-out|ease-in-out|smooth|hold] [--file PATH]",
              1...1, values: ["at", "value", "easing", "file"], nameWords: 3),
        .init("motion keyframe clear [scale|pan-x|pan-y|rotation|opacity] [--file PATH]",
              0...1, values: ["file"], nameWords: 3),
        .init("motion edge-clamp on|off [--file PATH]", 1...1, values: ["file"]),
        .init("motion clear [--file PATH]", values: ["file"]),
        .init("motion show [--file PATH]", values: ["file"]),
        .init("fx add camera-shake|zoom-pulse|light-leak|prism-split|blur|vhs-retro|glitch|glow-pulse|freeze-pop [--intensity N] [--start SECONDS] [--end SECONDS] [--fade-in SECONDS] [--fade-out SECONDS] [--rate N] [--blur-style gaussian|directional|radial] [--seed N] [--file PATH]",
              1...1, values: ["intensity", "start", "end", "fade-in", "fade-out", "rate", "blur-style", "seed", "file"]),
        .init("fx set ID [--enabled true|false] [--intensity N] [--start SECONDS] [--end SECONDS] [--fade-in SECONDS] [--fade-out SECONDS] [--rate N] [--blur-style gaussian|directional|radial] [--file PATH]",
              1...1, values: ["enabled", "intensity", "start", "end", "fade-in", "fade-out", "rate", "blur-style", "file"]),
        .init("fx remove ID [--file PATH]", 1...1, values: ["file"]),
        .init("fx list [--file PATH]", values: ["file"]),
        .init("fx clear [--file PATH]", values: ["file"]),
        .init("audio show [--file PATH]", values: ["file"]),
        .init("audio set JSON [--scope SCOPE]", 1...1, values: ["scope"]),
        .init("audio presets"),
        .init("audio preset NAME [--channel both|left|right] [--scope SCOPE]", 1...1, values: ["channel", "scope"]),
        .init("audio waveform [--file PATH] [--bins COUNT]", values: ["file", "bins"]),
        .init("audio profile [--file PATH | --scope SCOPE] [--track SPEC] [--no-cache]",
              values: ["file", "scope", "track"], flags: ["no-cache"]),
        .init("audio match [--file PATH | --scope SCOPE] [--mode off|levels|tone] [--reference PATH] [--keep-reference] [--speech-target LUFS] [--ambience-offset DB] [--max-boost DB] [--track SPEC] [--dry-run] [--no-cache]",
              values: ["file", "scope", "mode", "reference", "speech-target", "ambience-offset", "max-boost", "track"],
              flags: ["keep-reference", "dry-run", "no-cache"]),
        .init("picture show [--file PATH]", values: ["file"]),
        .init("picture set JSON [--file PATH | --scope SCOPE] [--dry-run]", 1...1, values: ["file", "scope"], flags: ["dry-run"]),
        .init("picture reset [--file PATH | --scope SCOPE] [--dry-run]", values: ["file", "scope"], flags: ["dry-run"]),
        .init("picture retouch list [--file PATH]", values: ["file"], nameWords: 3),
        .init("picture retouch add --x X --y Y --radius R [--mode heal|clone] [--feather F] [--opacity O] [--source-x X --source-y Y] [--start S] [--end E] [--file PATH]",
              values: ["x", "y", "radius", "mode", "feather", "opacity", "source-x", "source-y", "start", "end", "file"], nameWords: 3),
        .init("picture retouch add-stroke --tool spot-heal|heal|clone --points JSON [--source-x X --source-y Y] [--radius R] [--hardness H] [--spacing S] [--opacity O] [--flow F] [--aligned true|false] [--blend normal|replace] [--source-scale S] [--source-rotation DEG] [--flip-horizontal true|false] [--flip-vertical true|false] [--start S] [--end E] [--file PATH]",
              values: ["tool", "points", "source-x", "source-y", "radius", "hardness", "spacing", "opacity", "flow", "aligned", "blend", "source-scale", "source-rotation", "flip-horizontal", "flip-vertical", "start", "end", "file"], nameWords: 3),
        .init("picture retouch add-brush --tool dodge|burn|sponge|smooth|sharpen|blur|clarity|red-eye --points JSON [--range shadows|midtones|highlights] [--polarity saturate|desaturate] [--strength S] [--radius R] [--hardness H] [--spacing S] [--opacity O] [--flow F] [--protect-tones true|false] [--start S] [--end E] [--file PATH]",
              values: ["tool", "points", "range", "polarity", "strength", "radius", "hardness", "spacing", "opacity", "flow", "protect-tones", "start", "end", "file"], nameWords: 3),
        .init("picture retouch add-patch --contour JSON --source-x X --source-y Y [--mode source-to-dest|dest-to-source] [--feather F] [--opacity O] [--start S] [--end E] [--file PATH]",
              values: ["contour", "source-x", "source-y", "mode", "feather", "opacity", "start", "end", "file"], nameWords: 3),
        .init("picture retouch find-dust [--sensitivity S] [--accept] [--max N] [--file PATH]",
              values: ["sensitivity", "max", "file"], flags: ["accept"], nameWords: 3),
        .init("picture retouch set ID [--x X] [--y Y] [--radius R] [--mode heal|clone] [--feather F] [--hardness H] [--opacity O] [--flow F] [--visible true|false] [--strength S] [--start S] [--end E] [--source-x X --source-y Y] [--file PATH]",
              1...1, values: ["x", "y", "radius", "mode", "feather", "hardness", "opacity", "flow", "visible", "strength", "start", "end", "source-x", "source-y", "file"], nameWords: 3),
        .init("picture retouch remove ID [--file PATH]", 1...1, values: ["file"], nameWords: 3),
        .init("picture retouch clear [--file PATH]", values: ["file"], nameWords: 3),
        .init("picture crop [--aspect ASPECT] [--rect X,Y,W,H]", values: ["aspect", "rect"]),
        .init("picture nudge EDGE [--dx PIXELS] [--dy PIXELS]", 1...1, values: ["dx", "dy"]),
        .init("picture rotate left|right|90|180|270 [--scope SCOPE]", 1...1, values: ["scope"]),
        .init("picture flip horizontal|vertical [--scope SCOPE]", 1...1, values: ["scope"]),
        .init("picture auto-frame [--file PATH] [--aspect ASPECT] [--mode auto|level|frame|compose] [--dry-run]", 0...0, values: ["file", "aspect", "mode"], flags: ["dry-run"]),
        .init("picture straighten DEGREES [--scope SCOPE]", 1...1, values: ["scope"]),
        .init("picture perspective [--vertical DEGREES] [--horizontal DEGREES] [--focal MM] [--scope SCOPE]",
              values: ["vertical", "horizontal", "focal", "scope"]),
        .init("picture stretch FACTOR [--scope SCOPE]", 1...1, values: ["scope"]),
        .init("picture distortion AMOUNT [--scope SCOPE]", 1...1, values: ["scope"]),
        .init("picture lens [--vignetting on|off] [--fringing on|off] [--raw on|off] [--scope SCOPE]",
              values: ["vignetting", "fringing", "raw", "scope"]),
        .init("picture swap-orientation [--scope SCOPE]", values: ["scope"]),
        .init("picture variant save|select|delete|list [ASPECT]", 1...2),
        .init("picture geometry [show|reset] [--file PATH] [--scope SCOPE]", 0...1, values: ["file", "scope"]),
        .init("picture stabilize [--mode smooth|tripod] [--strength N] [--max-zoom N] [--framing crop-to-fill|keep-full-frame] [--rolling-shutter off|low|medium|high] [--reference-time SECONDS] [--reanalyse] [--status] [--off] [--file PATH]",
              values: ["mode", "strength", "max-zoom", "framing", "rolling-shutter", "reference-time", "file"],
              flags: ["reanalyse", "status", "off"]),
        .init("view page media|looks|touchup|picture|video|video-effects|audio|text|export|record|unify|batch|generation|automation|workflows|settings|help|updates [--section capture|composite|stream]",
              1...1, values: ["section"]),
        .init("view fullscreen on|off|toggle", 1...1),
        .init("view gallery filmstrip|grid", 1...1),
        .init("view selector hidden|strip|rows|grid [--fraction F]", 1...1, values: ["fraction"]),
        .init("view lanes on|off|toggle", 1...1),
        .init("view inspector on|off|toggle", 1...1),
        .init("view preview single|multi [--per-page 2|4|6|9] [--page N] [--style compare|profile-grid] [--grid-aspect 3:4|4:5|1:1]",
              1...1, values: ["per-page", "page", "style", "grid-aspect"]),
        .init("view overlay info [--anchor ANCHOR] [--hidden on|off]", 1...1, values: ["anchor", "hidden"]),
        .init("view safe-zone off|follow-export-preset|instagram-reel|instagram-story|instagram-grid-crop [--grid-crop on|off]",
              1...1, values: ["grid-crop"]),
        .init("view layout-reset"),
        .init("view layout [--width POINTS] [--height POINTS] [--preset ID] [--page PAGE] [--record-section capture|composite|stream] [--record-phase idle|countdown|recording|finalising|review] [--inspector-width POINTS|auto]",
              values: ["width", "height", "preset", "page", "record-section", "record-phase", "inspector-width"]),
        .init("view zoom fit|actual|toggle|FACTOR", 1...1),
        .init("view pan X Y", 2...2),
        .init("view status"),
        .init("view render OUTPUT [--width PIXELS] [--height PIXELS] [--time SECONDS]", 1...1, values: ["width", "height", "time"]),
        .init("transport status"),
        .init("transport seek SECONDS", 1...1),
        .init("transport scrub SECONDS [OUTPUT]", 1...2),
        .init("transport step FRAMES", 1...1),
        .init("transport speed RATE", 1...1),
        .init("transport play [--seconds SECONDS]", values: ["seconds"]),
        .init("transport pause"),
        .init("tutorial list [--group NAME]", values: ["group"]),
        .init("tutorial show GUIDE", 1...1),
        .init("tutorial check [GUIDE]", 0...1),
        .init("tutorial verify GUIDE EVENTS.json", 2...2),
        .init("docs generate shortcuts|settings|commands [OUTPUT]", 1...2),
        .init("updates list"),
        .init("updates show VERSION", 1...1),
        .init("unify styles"),
        .init("unify plan [PATH...] [--files-from PATH | --scope SCOPE] [--style \(UnifyCommands.styleChoices)] [--options JSON | --options-file PATH] \(unifyWorkflow)",
              0...5_000, values: unifyValues, flags: ["saved"]),
        .init("unify frame OUTPUT [PATH...] [--time SECONDS] [--files-from PATH | --scope SCOPE] [--style \(UnifyCommands.styleChoices)] [--options JSON | --options-file PATH] \(unifyWorkflow)",
              1...5_001, values: unifyValues + ["time"], flags: ["saved"]),
        .init("unify run OUTPUT.mp4 [PATH...] [--files-from PATH | --scope SCOPE] [--style \(UnifyCommands.styleChoices)] [--options JSON | --options-file PATH] \(unifyWorkflow)",
              1...5_001, values: unifyValues, flags: ["saved"]),
        .init("unify recipe DIRECTORY [PATH...] [--files-from PATH | --scope SCOPE] [--style \(UnifyCommands.styleChoices)] [--options JSON | --options-file PATH] \(unifyWorkflow)",
              1...5_001, values: unifyValues, flags: ["saved"]),
        .init("export formats"),
        .init("export presets [--kind photo|video|all]", values: ["kind"]),
        .init("export preset ID", 1...1),
        .init("export presets save NAME --kind photo|video [--base-preset ID] [--aspect keep|set] [--location include|omit] [--strip-gps] [--metadata include|omit] [--dpi N] [--settings JSON]",
              1...1, values: ["kind", "base-preset", "aspect", "location", "metadata", "dpi", "settings"],
              flags: ["strip-gps"], nameWords: 3),
        .init("export presets rename TARGET NEW_NAME", 2...2, nameWords: 3),
        .init("export presets remove TARGET", 1...1, nameWords: 3),
        .init("export sets list", nameWords: 3),
        .init("export sets show NAME", 1...1, nameWords: 3),
        .init("export sets save NAME --preset ID... [--aspect keep|set] [--location include|omit] [--settings JSON]",
              1...1, values: ["preset", "aspect", "location", "settings"], repeatable: ["preset"], nameWords: 3),
        .init("export sets remove NAME", 1...1, nameWords: 3),
        .init("export plan [DIRECTORY] [--preset ID]... [--set NAME] [--scope SCOPE] [--aspect keep|set] [--location include|omit] [--strip-gps] [--metadata include|omit] [--dpi N] [--settings JSON] [--carousel-slides N] [--carousel-align X]",
              0...1, values: ["preset", "set", "scope", "aspect", "location", "metadata", "dpi", "settings", "carousel-slides", "carousel-align"],
              flags: ["strip-gps"], repeatable: ["preset"]),
        .init("export preflight [DIRECTORY] [--preset ID] [--scope SCOPE] [--aspect keep|set] [--location include|omit] [--strip-gps] [--metadata include|omit] [--dpi N] [--settings JSON]",
              0...1, values: ["preset", "scope", "aspect", "location", "metadata", "dpi", "settings"],
              flags: ["strip-gps"]),
        .init("export run [DIRECTORY] [--preset ID]... [--set NAME] [--scope SCOPE] [--aspect keep|set] [--location include|omit] [--strip-gps] [--metadata include|omit] [--dpi N] [--settings JSON] [--carousel-slides N] [--carousel-align X] [--export-cover] [--write-caption] [--enqueue]",
              0...1, values: ["preset", "set", "scope", "aspect", "location", "metadata", "dpi", "settings", "carousel-slides", "carousel-align"],
              flags: ["strip-gps", "export-cover", "write-caption", "enqueue"], repeatable: ["preset"]),
        .init("export split [DIRECTORY] [--preset ID] [--slides N] [--align X] [--location include|omit] [--strip-gps] [--metadata include|omit] [--dpi N] [--settings JSON] [--write-caption] [--dry-run | --enqueue]",
              0...1, values: ["preset", "slides", "align", "location", "metadata", "dpi", "settings"],
              flags: ["strip-gps", "write-caption", "dry-run", "enqueue"]),
        .init("export carousel [DIRECTORY] [--scope SCOPE | --files-from PATH] [--frame 4:5|3:4|1:1] [--preset ID] [--aspect keep|set] [--fill color|blur|matte] [--matte-width F] [--matte-color HEX] [--fill-color HEX] [--number-prefix on|off] [--location include|omit] [--settings JSON | --settings-file PATH] [--recipe JSON | --recipe-file PATH | --workflow-file PATH | --workflow NAME_OR_ID] [--library PATH] [--groups LIST] [--write-caption] [--dry-run | --enqueue]",
              0...1, values: ["scope", "files-from", "frame", "preset", "aspect", "fill", "matte-width", "matte-color",
                            "fill-color", "number-prefix", "location", "settings", "settings-file", "recipe",
                            "recipe-file", "workflow-file", "workflow", "library", "groups"],
              flags: ["write-caption", "dry-run", "enqueue"]),
        .init("export quick [--scope SCOPE] [--dry-run | --enqueue]",
              values: ["scope"], flags: ["dry-run", "enqueue"]),
        .init("export batch [DIRECTORY] [--preset ID]... [--photo-preset ID] [--video-preset ID] [--set NAME] [--scope SCOPE | --files-from PATH] [--recipe JSON | --recipe-file PATH | --workflow-file PATH | --workflow NAME_OR_ID] [--library PATH] [--groups LIST] [--settings JSON | --settings-file PATH] [--aspect keep|set] [--location include|omit] [--strip-gps] [--metadata include|omit] [--dpi N] [--conform-high-fps off|23.976|24|25|29.97|30] [--carousel] [--carousel-frame 4:5|3:4|1:1] [--number-prefix on|off] [--write-caption] [--dry-run | --enqueue]",
              0...1, values: ["preset", "photo-preset", "video-preset", "set", "scope", "files-from", "recipe", "recipe-file", "workflow-file", "workflow", "library", "groups",
                            "settings", "settings-file", "aspect", "location", "metadata", "dpi", "conform-high-fps", "carousel-frame", "number-prefix"],
              flags: ["strip-gps", "carousel", "write-caption", "dry-run", "enqueue"], repeatable: ["preset"]),
        .init("export frame OUTPUT [--time SECONDS] [--include-frame-fx]", 1...1, values: ["time"], flags: ["include-frame-fx"]),
        .init("export preview OUTPUT [--time SECONDS] [--duration SECONDS] [--preset ID] [--aspect keep|set] [--strip-gps] [--metadata include|omit] [--dpi N] [--settings JSON] [--carousel-slides N] [--carousel-align X]",
              1...1, values: ["time", "duration", "preset", "aspect", "metadata", "dpi", "settings", "carousel-slides", "carousel-align"],
              flags: ["strip-gps"]),
        .init("export queue"),
        .init("export wait JOB... [--seconds SECONDS]", 1...10_000, values: ["seconds"]),
        .init("export cancel JOB", 1...1),
        .init("export retry JOB", 1...1),
        .init("cache stats"),
        .init("cache clear"),
        .init("cache benchmark [--runs N] [--file PATH]", values: ["runs", "file"]),
        .init("debug info OUTPUT", 1...1),
        .init("ui screenshot OUTPUT [--app BUNDLE] [--file PATH] [--look PATH] [--page PAGE] [--section capture|composite|stream] [--time SECONDS] [--backend auto|content|window] [--preview-fullscreen | --cleanup | --tutorial GUIDE | --generation-mode video|image] [--text-preset PRESET]",
              1...1, values: ["app", "file", "look", "page", "section", "time", "backend", "tutorial", "generation-mode", "text-preset"],
              flags: ["preview-fullscreen", "cleanup"]),
        .init("ui action ACTION [--app BUNDLE] [--value VALUE] [--profile PATH]", 1...1, values: ["app", "value", "profile"]),
        .init("record devices"),
        .init("record plan \(recordPlanOptions)", values: recordPlanValues, flags: recordPlanFlags),
        .init("record run \(recordPlanOptions) --duration SECONDS", values: recordPlanValues + ["duration"], flags: recordPlanFlags),
        .init("record screen-preview [--display ID | --window ID | --app BUNDLEID [--display ID]] [--duration SECONDS] [--frames COUNT] [--fps FPS] [--max-width PIXELS] [--max-height PIXELS] [--out OUTPUT.png] [--hide-cursor] [--check] [--force]",
              values: ["display", "window", "app", "duration", "frames", "fps", "max-width", "max-height", "out"],
              flags: ["hide-cursor", "check", "force"]),
        .init("record session show FOLDER", 1...1, nameWords: 3),
        .init("record session recover FOLDER", 1...1, nameWords: 3),
        .init("record attach --slot background|content|content1|content2|overlay|clear [--file PATH] [--clear]",
              0...0, values: ["slot", "file"], flags: ["clear"], nameWords: 2),
        .init("composite layouts [--project PROJECT.json]", values: ["project"]),
        .init("composite layout inspect TARGET [--scene ID] [--layout ID] [--aspect landscape|portrait|square]",
              1...1,
              values: ["scene", "layout", "aspect"],
              nameWords: 3),
        .init("composite layout slot set TARGET SLOT_ID [--scene ID] [--layout ID] [--aspect landscape|portrait|square] [--rect X,Y,W,H | --quick-resize PRESET] [--shape rectangle|rounded|circle|squircle|ellipse|pill] [--corner-fraction N] [--fit fill|fit] [--opacity N] [--backdrop none|frosted-glass|dark-card] [--border-width N] [--border-color HEX] [--shadow off|subtle|medium|deep] [--shadow-opacity N] [--shadow-blur N] [--shadow-offset-y N] [--border-image PATH | --border-asset ID] [--border-inset N] [--border-scale N] [--border-opacity N] [--border-tint HEX] [--clear-visual-border] [--import-asset] [--mirror true|false] [--z-index N] [--order front|forward|backward|back] [--lock true|false] [--hide true|false] [--emit-workflow PATH]",
              2...2,
              values: [
                  "scene", "layout", "aspect", "rect", "quick-resize", "shape", "corner-fraction",
                  "fit", "opacity", "backdrop", "border-width", "border-color",
                  "shadow", "shadow-opacity", "shadow-blur", "shadow-offset-y",
                  "border-image", "border-asset", "border-inset", "border-scale", "border-opacity", "border-tint",
                  "mirror", "z-index", "order", "lock", "hide", "emit-workflow",
              ],
              flags: ["clear-visual-border", "import-asset"],
              nameWords: 4),
        .init("composite layout order TARGET PART_ID front|forward|backward|back [--scene ID] [--layout ID] [--aspect landscape|portrait|square] [--emit-workflow PATH]",
              3...3,
              values: ["scene", "layout", "aspect", "emit-workflow"],
              nameWords: 3),
        .init("composite layout part add TARGET --kind image|text [--id ID] [--name NAME] [--scene ID] [--layout ID] [--path PATH] [--fit fill|fit] [--text TEXT] [--font NAME] [--font-path PATH] [--font-scale N] [--font-weight WEIGHT] [--text-color HEX] [--align left|center|right] [--bg-color HEX] [--bg-corner N] [--padding N] [--rect X,Y,W,H] [--shape rectangle|rounded|circle|squircle|ellipse|pill] [--corner-fraction N] [--z-index N] [--opacity N] [--backdrop none|frosted-glass|dark-card] [--border-width N] [--border-color HEX] [--shadow off|subtle|medium|deep] [--shadow-opacity N] [--shadow-blur N] [--shadow-offset-y N] [--border-image PATH | --border-asset ID] [--border-inset N] [--border-scale N] [--border-opacity N] [--border-tint HEX] [--style ID] [--styles-file PATH] [--mirror true|false] [--lock true|false] [--hide true|false] [--import-asset] [--emit-workflow PATH]",
              1...1,
              values: [
                  "kind", "id", "name", "scene", "layout", "path", "fit",
                  "text", "font", "font-path", "font-scale", "font-weight", "text-color", "align",
                  "bg-color", "bg-corner", "padding",
                  "rect", "shape", "corner-fraction", "z-index", "opacity", "backdrop",
                  "border-width", "border-color", "shadow", "shadow-opacity", "shadow-blur", "shadow-offset-y",
                  "border-image", "border-asset", "border-inset", "border-scale", "border-opacity", "border-tint",
                  "style", "styles-file", "mirror", "lock", "hide", "emit-workflow",
              ],
              flags: ["import-asset"],
              nameWords: 4),
        .init("composite layout part remove TARGET PART_ID [--scene ID] [--layout ID] [--emit-workflow PATH]",
              2...2,
              values: ["scene", "layout", "emit-workflow"],
              nameWords: 4),
        .init("composite layout style list [--styles-file PATH]",
              0...0,
              values: ["styles-file"],
              nameWords: 4),
        .init("composite layout style apply TARGET PART_ID STYLE_ID [--scene ID] [--layout ID] [--aspect landscape|portrait|square] [--styles-file PATH] [--emit-workflow PATH]",
              3...3,
              values: ["scene", "layout", "aspect", "styles-file", "emit-workflow"],
              nameWords: 4),
        .init("composite regions detect RECORDING [--samples N] [--out PATH] [--force]",
              1...1,
              values: ["samples", "out"],
              flags: ["force"],
              nameWords: 3),
        .init("composite regions list PROJECT.json",
              1...1,
              nameWords: 3),
        .init("composite regions set PROJECT.json ID [--x X --y Y --width W --height H] [--role screen|camera|content|ignore] [--start S --end S] [--clear-time-range] [--presenter true|false] [--label TEXT] [--hide-others blur|cover|off] [--preset tidy|presenter|screen-only|talking-head] [--remove] [--emit-workflow PATH]",
              2...2,
              values: ["x", "y", "width", "height", "role", "start", "end", "presenter", "label", "hide-others", "preset", "emit-workflow"],
              flags: ["clear-time-range", "remove"],
              nameWords: 3),
        .init("composite new PROJECT.json [--session FOLDER | --recording PATH [--preset tidy|presenter|screen-only|talking-head] [--regions-file PATH] [--samples N] [--hide-others blur|cover|off]] [--camera PATH] [--screen PATH] [--content PATH,...] [--background PATH] [--voice PATH] [--music PATH] [--layout ID] [--width N] [--height N] [--fps FPS] [--name NAME] [--force]",
              1...1,
              values: ["session", "recording", "preset", "regions-file", "samples", "hide-others", "camera", "screen", "content", "background", "voice", "music", "layout", "width", "height", "fps", "name"],
              flags: ["force"]),
        .init("composite source PROJECT.json --action add|update|remove [--id ID] [--path PATH] [--role ROLE] [--label LABEL] [--offset SECONDS] [--gain GAIN] [--mute true|false] [--input-profile PROFILE]",
              1...1,
              values: ["action", "id", "path", "role", "label", "offset", "gain", "mute", "input-profile"]),
        .init("composite sources add-selection [PROJECT.json] [--project PROJECT.json] [--fit-layout]",
              0...1,
              values: ["project"],
              flags: ["fit-layout"],
              nameWords: 3),
        .init("composite scene PROJECT.json --action add|update|set|remove|cut|focus|title-card|cut-redo [--id ID] [--time SECONDS] [--duration SECONDS] [--layout ID] [--focus ID] [--secondary ID | --content ID] [--focus-region X,Y,W,H|clear] [--name NAME] [--transition cut|crossfade] [--transition-seconds SECONDS] [--title TEXT] [--subtitle TEXT] [--speaker TEXT] [--date TEXT] [--background-hex HEX] [--redo-id ID]",
              1...1,
              values: ["action", "id", "time", "duration", "layout", "focus", "secondary", "content", "focus-region", "name", "transition", "transition-seconds", "title", "subtitle", "speaker", "date", "background-hex", "redo-id"]),
        .init("composite audio PROJECT.json [--primary-voice ID] [--music-duck-db DB] [--fade-in SECONDS] [--fade-out SECONDS] [--ceiling-db DB]",
              1...1,
              values: ["primary-voice", "music-duck-db", "fade-in", "fade-out", "ceiling-db"]),
        .init("composite output PROJECT.json [--width N] [--height N] [--fps FPS] [--container mp4|mov] [--codec h264|hevc|hevc10|prores|prores-hq] [--dynamic-range sdr|hlg] [--bitrate BPS] [--audio-codec aac|pcm24] [--end-policy hold|background] [--half-scale-preview true|false]",
              1...1,
              values: ["width", "height", "fps", "container", "codec", "dynamic-range", "bitrate", "audio-codec", "end-policy", "half-scale-preview"]),
        .init("composite plan PROJECT.json \(unifyWorkflow)",
              1...1,
              values: ["workflow", "library"],
              flags: ["saved"]),
        .init("composite frame OUTPUT.png PROJECT.json [--time SECONDS] \(unifyWorkflow) [--force]",
              2...2,
              values: ["time", "workflow", "library"],
              flags: ["saved", "force"]),
        .init("composite run OUTPUT.mp4 PROJECT.json \(unifyWorkflow) [--force]",
              2...2,
              values: ["workflow", "library"],
              flags: ["saved", "force"]),
        .init("stream sizes"),
        .init("stream status"),
        .init("stream help APP", 1...1),
        .init("settings list [--section NAME] [--changed] [--search QUERY]", 0...0, values: ["section", "search"], flags: ["changed"]),
        .init("settings get KEY", 1...1),
        .init("settings set KEY VALUE", 2...2),
        .init("settings reset [KEY | --section NAME | --all]", 0...1, values: ["section"], flags: ["all"]),
        .init("settings export OUTPUT", 1...1),
        .init("settings import PATH [--dry-run]", 1...1, flags: ["dry-run"]),
        .init("project init PATH --kind edit|reel|composite|stream [--name NAME] [--folder DIR] [--include-subfolders] [--media-mode referenced|managed] [--force]",
              1...1, values: ["kind", "name", "folder", "media-mode"], flags: ["include-subfolders", "force"], nameWords: 2),
        .init("project info", 0...0, nameWords: 2),
        .init("project rename NAME [--rename-package]", 1...1, flags: ["rename-package"], nameWords: 2),
        .init("project kind set KIND", 1...1, nameWords: 3),
        .init("project tabs list", 0...0, nameWords: 3),
        .init("project tabs set [--enable TAB] [--disable TAB] [--reset]",
              0...0, values: ["enable", "disable"], flags: ["reset"], repeatable: ["enable", "disable"], nameWords: 3),
        .init("project media add PATH...", 1...5_000, nameWords: 3),
        .init("project media remove PATH...", 1...5_000, nameWords: 3),
        .init("project media relink OLD NEW", 2...2, nameWords: 3),
        .init("project media status", 0...0, nameWords: 3),
        .init("project consolidate [--include-styles] [--dry-run]", 0...0, flags: ["include-styles", "dry-run"], nameWords: 2),
        .init("project save-as DEST [--name NAME] [--consolidate] [--include-styles] [--force]",
              1...1, values: ["name"], flags: ["consolidate", "include-styles", "force"], nameWords: 2),
        .init("project spawn DEST --kind edit|reel|composite|stream [--name NAME] [--scope selected|picked|all] [--force]",
              1...1, values: ["kind", "name", "scope"], flags: ["force"], nameWords: 2),
        .init("project export [OUTPUT] [--plan] [--destination DIR] [--overwrite]",
              0...1, values: ["destination"], flags: ["plan", "overwrite"], nameWords: 2),
        .init("project import-legacy DEST [--folder DIR] [--recursive] [--kind edit|reel] [--composite-json PATH] [--unify-folder DIR] [--name NAME] [--legacy-db PATH] [--force]",
              1...1, values: ["folder", "kind", "composite-json", "unify-folder", "name", "legacy-db"], flags: ["recursive", "force"], nameWords: 2),
        .init("project validate PATH", 1...1, nameWords: 2),
    ]
}

struct Invocation {
    let command: Command
    let arguments: [String]
    let options: [String: String]
    let multiOptions: [String: [String]]

    init(_ command: Command, tokens: ArraySlice<String>) throws {
        self.command = command
        var arguments: [String] = []
        var options: [String: String] = [:]
        var multiOptions: [String: [String]] = [:]
        var tokens = tokens
        while let token = tokens.popFirst() {
            if token == "--" { arguments.append(contentsOf: tokens); break }
            guard token.hasPrefix("--") else { arguments.append(token); continue }
            let key = String(token.dropFirst(2))
            let isRepeatable = command.repeatable.contains(key)
            guard let hasValue = command.options[key], isRepeatable || options[key] == nil else {
                throw CLIError.usage("Unknown or repeated option \(token).")
            }
            if hasValue {
                guard let value = tokens.popFirst(), !value.hasPrefix("--") else {
                    throw CLIError.usage("Missing value for \(token).")
                }
                if isRepeatable {
                    multiOptions[key, default: []].append(value)
                }
                if options[key] == nil {
                    options[key] = value
                }
            } else {
                options[key] = ""
            }
        }
        guard command.arguments.contains(arguments.count) else { throw CLIError.usage(command.usage) }
        self.arguments = arguments
        self.options = options
        self.multiOptions = multiOptions
    }

    subscript(_ key: String) -> String? { options[key] }

    func values(_ key: String) -> [String] {
        if let list = multiOptions[key] { return list }
        return options[key].map { [$0] } ?? []
    }

    func number(_ value: String, in range: ClosedRange<Double>, label: String) throws -> Double {
        guard let number = Double(value), number.isFinite, range.contains(number) else {
            throw CLIError.usage("\(label) must be between \(range.lowerBound) and \(range.upperBound).")
        }
        return number
    }

    func integer(_ value: String, in range: ClosedRange<Int>, label: String) throws -> Int {
        guard let number = Int(value), range.contains(number) else {
            throw CLIError.usage("\(label) must be an integer between \(range.lowerBound) and \(range.upperBound).")
        }
        return number
    }

    func choice(_ value: String, from values: [String], label: String) throws -> String {
        guard values.contains(value) else { throw CLIError.usage("\(label) must be one of \(values.joined(separator: ", ")).") }
        return value
    }
}

enum CLIError: Error {
    case usage(String)
    case pending(String)
    case failed(String, String)
    case partialFailure(String, String, Data)
    case structuredFailure(String, String, Data)

    var details: (String, String, Int32) {
        switch self {
        case .usage(let message): ("E_USAGE", message, 2)
        case .pending(let feature): ("E_NOT_IMPLEMENTED", feature, 3)
        case .failed(let code, let message): (code, message, 1)
        case .partialFailure(let code, let message, _): (code, message, 1)
        case .structuredFailure(let code, let message, _): (code, message, 1)
        }
    }
}
