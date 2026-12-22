import Foundation

/// A setting that chooses between a few ways for Lutty to behave. Each type is the one list of its values:
/// `SettingsRegistry` builds the setting from it, and the rule that decides the behaviour takes it as a parameter.
public protocol WorkflowChoice: RawRepresentable, CaseIterable, Equatable, Sendable where RawValue == String {
    static var settingKey: String { get }
    /// What Lutty does until the person chooses otherwise. Also used when a stored value is unknown.
    static var standard: Self { get }
    var title: String { get }
    var summary: String { get }
}

public extension WorkflowChoice {
    static var settingChoices: [SettingChoice] {
        allCases.map { SettingChoice(value: $0.rawValue, title: $0.title, summary: $0.summary) }
    }

    /// The person's choice, or the standard one.
    static func current(in store: SettingsStore = .shared) -> Self {
        store.string(for: settingKey).flatMap(Self.init(rawValue:)) ?? standard
    }
}

/// What Don’t Save does with a project that was never saved.
public enum DontSaveChoice: String, WorkflowChoice {
    case moveToTrash = "trash"
    case keepCopy

    public static let settingKey = "general.dontSave"
    public static let standard = Self.moveToTrash

    public var title: String {
        switch self {
        case .moveToTrash: "Move to the Trash"
        case .keepCopy: "Keep a copy"
        }
    }

    public var summary: String {
        switch self {
        case .moveToTrash: "You can take the project back out of the Trash until you empty it."
        case .keepCopy: "The project stays in the Project Hub until you save or delete it."
        }
    }
}

/// The zoom a photo or video opens at in the preview.
public enum MediaOpeningZoom: String, WorkflowChoice {
    case fit
    case actualSize

    public static let settingKey = "appearance.viewer.openingZoom"
    public static let standard = Self.fit

    public var title: String {
        switch self {
        case .fit: "Fit"
        case .actualSize: "Actual size, never enlarged"
        }
    }

    public var summary: String {
        switch self {
        case .fit: "Fits the picture to the preview. A small picture can grow to one point for each pixel."
        case .actualSize: "Shows a small picture pixel for pixel, and fits a larger one to the preview."
        }
    }
}

/// Whether exports carry the place a photo or video was taken, unless the export says otherwise.
public enum ExportLocationChoice: String, WorkflowChoice {
    case omit
    case include

    public static let settingKey = "export.location"
    public static let standard = Self.omit

    public var includesLocation: Bool { self == .include }

    public var title: String {
        switch self {
        case .omit: "Leave out"
        case .include: "Include"
        }
    }

    public var summary: String {
        switch self {
        case .omit: "Exported files don’t say where they were taken."
        case .include: "Anyone you send an exported file to can see where it was taken."
        }
    }
}

/// What scrolling does while the pointer is over a slider or another value control.
public enum ValueScrollChoice: String, WorkflowChoice {
    case panel
    case value

    public static let settingKey = "general.scrollOverControls"
    public static let standard = Self.panel

    public var title: String {
        switch self {
        case .panel: "Scrolls the panel"
        case .value: "Changes the value"
        }
    }

    public var summary: String {
        switch self {
        case .panel: "Hold ⌥, scroll sideways, or click the control first to change its value."
        case .value: "Scroll with the pointer beside the controls to move the panel."
        }
    }
}

/// What the Stop cue ends when a recording runs while Lutty is on air.
public enum StopCueChoice: String, WorkflowChoice {
    case recording
    case recordingAndBroadcast

    public static let settingKey = "record.stopCue.onAir"
    public static let standard = Self.recording

    public var title: String {
        switch self {
        case .recording: "Ends the recording only"
        case .recordingAndBroadcast: "Also ends the broadcast"
        }
    }

    public var summary: String {
        switch self {
        case .recording: "You stay on air. Press Stop again to go off air."
        case .recordingAndBroadcast: "Finishes the recording and goes off air together."
        }
    }
}

/// What Expand Preview hides.
public enum ExpandPreviewChoice: String, WorkflowChoice {
    case everything
    case inspector

    public static let settingKey = "appearance.layout.expandPreviewHides"
    public static let standard = Self.everything

    public var title: String {
        switch self {
        case .everything: "Everything else"
        case .inspector: "Inspector only"
        }
    }

    public var summary: String {
        switch self {
        case .everything: "The picture takes the whole window. The Inspector, timeline and Media Tray come back afterwards."
        case .inspector: "The timeline and Media Tray stay where they are."
        }
    }
}

/// The export preset a new project starts with, chosen separately for photos and for video.
public enum FirstExportPreset: Equatable, Sendable {
    case original
    case lastUsed
    /// A built-in preset, or one the person saved.
    case preset(String)

    public static let photoSettingKey = "export.newProject.photoPreset"
    public static let videoSettingKey = "export.newProject.videoPreset"
    public static let standard = Self.original

    static let originalValue = "original"
    static let lastUsedValue = "lastUsed"
    /// Presets the person saved have IDs of this form. They aren't in the setting's list of values.
    static let savedPresetPrefix = "user:"

    public init(settingValue: String?) {
        switch settingValue {
        case nil, Self.originalValue: self = .original
        case Self.lastUsedValue: self = .lastUsed
        case .some(let id): self = .preset(id)
        }
    }

    public var settingValue: String {
        switch self {
        case .original: Self.originalValue
        case .lastUsed: Self.lastUsedValue
        case .preset(let id): id
        }
    }

    public static func photo(in store: SettingsStore = .shared) -> Self {
        Self(settingValue: store.string(for: photoSettingKey))
    }

    public static func video(in store: SettingsStore = .shared) -> Self {
        Self(settingValue: store.string(for: videoSettingKey))
    }

    /// The built-in photo presets, as `ExportPresetCatalog.presets(for: .photo)` lists them. A test compares the two.
    static let photoChoices: [SettingChoice] = leadingChoices + [
        SettingChoice(value: "instagram-feed", title: "Instagram Feed (4:5)"),
        SettingChoice(value: "instagram-portrait", title: "Instagram Feed (3:4)"),
        SettingChoice(value: "instagram-square", title: "Instagram Square (1:1)"),
        SettingChoice(value: "instagram-story", title: "Instagram Story"),
        SettingChoice(value: "whatsapp", title: "WhatsApp"),
        SettingChoice(value: "social-wide", title: "X / Threads / Social"),
        SettingChoice(value: "web-2048", title: "Web Crisp 2048"),
        SettingChoice(value: "web-email", title: "Web Light / Email"),
        SettingChoice(value: "portfolio-4k", title: "Portfolio 4K"),
        SettingChoice(value: "png-alpha", title: "Transparent PNG"),
        SettingChoice(value: "print-4x6", title: "Print 4×6 in"),
        SettingChoice(value: "print-5x7", title: "Print 5×7 in"),
        SettingChoice(value: "print-8x10", title: "Print 8×10 in"),
        SettingChoice(value: "print-a4", title: "Print A4"),
        SettingChoice(value: "high-def-image", title: "High-def image"),
        SettingChoice(value: "archival-tiff", title: "Archival TIFF 16-bit"),
        SettingChoice(value: "hdr-heif", title: "HDR Still (HEIF 10-bit)"),
        SettingChoice(value: "custom-photo", title: "Custom Photo"),
    ]

    /// The built-in video presets, as `ExportPresetCatalog.presets(for: .video)` lists them.
    static let videoChoices: [SettingChoice] = leadingChoices + [
        SettingChoice(value: "instagram-reel", title: "Instagram Reel"),
        SettingChoice(value: "instagram-story", title: "Instagram Story"),
        SettingChoice(value: "instagram-feed", title: "Instagram Feed (4:5)"),
        SettingChoice(value: "vertical-hd", title: "Shorts / TikTok 9:16"),
        SettingChoice(value: "youtube-1080p", title: "YouTube 1080p"),
        SettingChoice(value: "youtube-4k", title: "YouTube 4K"),
        SettingChoice(value: "whatsapp", title: "WhatsApp"),
        SettingChoice(value: "whatsapp-480p", title: "WhatsApp 480p"),
        SettingChoice(value: "high-def-video", title: "High-def video"),
        SettingChoice(value: "poster-frame", title: "Poster Frame"),
        SettingChoice(value: "custom-video", title: "Custom Video"),
    ]

    private static let leadingChoices: [SettingChoice] = [
        SettingChoice(value: originalValue, title: "Original",
                      summary: "Keeps the picture’s own shape and full size."),
        SettingChoice(value: lastUsedValue, title: "Last used",
                      summary: "Starts with the preset of your last finished export of this kind."),
    ]
}
