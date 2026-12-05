import CanvasKit
import Foundation

/// The outline's persisted display options (F-OUT-5). App-level, like
/// the inspector's visibility: the choice applies to every window, and
/// the View ▸ Outline Options menu is its editor.
@MainActor
enum OutlinePreferences {
    /// The menu's option tags.
    enum Option: Int, CaseIterable {
        case notes = 0
        case images = 1
        case tags = 2
        case openTasksOnly = 3
    }

    /// The defaults suite; injectable so hosted tests never touch the
    /// user's real preferences.
    static var defaults = UserDefaults.standard

    /// The current option set. Notes are off by default (the outline
    /// stays dense); images and tags follow the canvas's defaults.
    static var options: OutlineOptions {
        get {
            OutlineOptions(
                showsNotes: bool(for: .notes, default: false),
                showsImages: bool(for: .images, default: true),
                showsTags: bool(for: .tags, default: true),
                showsOpenTasksOnly: bool(for: .openTasksOnly, default: false))
        }
        set {
            set(.notes, value: newValue.showsNotes)
            set(.images, value: newValue.showsImages)
            set(.tags, value: newValue.showsTags)
            set(.openTasksOnly, value: newValue.showsOpenTasksOnly)
        }
    }

    static func isOn(_ option: Option) -> Bool {
        switch option {
        case .notes: options.showsNotes
        case .images: options.showsImages
        case .tags: options.showsTags
        case .openTasksOnly: options.showsOpenTasksOnly
        }
    }

    /// Flips `option`, persists it and returns the new value.
    @discardableResult
    static func toggle(_ option: Option) -> Bool {
        let value = !isOn(option)
        set(option, value: value)
        return value
    }

    static func set(_ option: Option, value: Bool) {
        defaults.set(value, forKey: key(for: option))
    }

    /// The UserDefaults key behind an option (also the tests' seam).
    static func key(for option: Option) -> String {
        switch option {
        case .notes: "arbor.outline.showNotes"
        case .images: "arbor.outline.showImages"
        case .tags: "arbor.outline.showTags"
        case .openTasksOnly: "arbor.outline.openTasksOnly"
        }
    }

    /// Restores the shipped defaults (Settings-style reset and tests).
    static func reset() {
        for option in Option.allCases {
            defaults.removeObject(forKey: key(for: option))
        }
    }

    private static func bool(for option: Option, default fallback: Bool) -> Bool {
        defaults.object(forKey: key(for: option)) as? Bool ?? fallback
    }
}
