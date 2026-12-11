import AppKit
import SwiftUI

enum AppAppearance: String, CaseIterable {
    case system
    case light
    case dark

    var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

enum RecordingFormat: String, CaseIterable {
    case mp4
    case gif

    var label: String {
        switch self {
        case .mp4: return "MP4"
        case .gif: return "GIF"
        }
    }

    var fileExtension: String { rawValue }
}

final class AppPreferences: ObservableObject {
    static let shared = AppPreferences()

    private let appearanceKey = "grabby.appearance"
    private let includeCursorKey = "grabby.includeCursor"
    private let recordAudioKey = "grabby.recordAudio"
    private let microphoneIDKey = "grabby.microphoneID"
    private let saveDirectoryKey = "grabby.saveDirectory"
    private let recordingFormatKey = "grabby.recordingFormat"
    private let dismissedRecentsKey = "grabby.dismissedRecents"

    @Published var appearance: AppAppearance {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: appearanceKey)
            applyAppearance()
        }
    }

    @Published var includeCursor: Bool {
        didSet {
            UserDefaults.standard.set(includeCursor, forKey: includeCursorKey)
        }
    }

    @Published var recordAudio: Bool {
        didSet {
            UserDefaults.standard.set(recordAudio, forKey: recordAudioKey)
        }
    }

    /// Selected microphone AVCaptureDevice.uniqueID, or nil for System Default.
    @Published var microphoneID: String? {
        didSet {
            if let microphoneID, !microphoneID.isEmpty {
                UserDefaults.standard.set(microphoneID, forKey: microphoneIDKey)
            } else {
                UserDefaults.standard.removeObject(forKey: microphoneIDKey)
            }
        }
    }

    /// Custom save directory path, or nil for default ~/Pictures/Grabby.
    @Published var customSaveDirectory: String? {
        didSet {
            if let customSaveDirectory, !customSaveDirectory.isEmpty {
                UserDefaults.standard.set(customSaveDirectory, forKey: saveDirectoryKey)
            } else {
                UserDefaults.standard.removeObject(forKey: saveDirectoryKey)
            }
        }
    }

    @Published var recordingFormat: RecordingFormat {
        didSet {
            UserDefaults.standard.set(recordingFormat.rawValue, forKey: recordingFormatKey)
        }
    }

    @Published private(set) var dismissedRecentPaths: Set<String> {
        didSet {
            UserDefaults.standard.set(Array(dismissedRecentPaths), forKey: dismissedRecentsKey)
        }
    }

    private init() {
        let savedAppearance = UserDefaults.standard.string(forKey: appearanceKey)
            .flatMap(AppAppearance.init(rawValue:)) ?? .system
        self.appearance = savedAppearance

        if UserDefaults.standard.object(forKey: includeCursorKey) == nil {
            self.includeCursor = true
        } else {
            self.includeCursor = UserDefaults.standard.bool(forKey: includeCursorKey)
        }

        if UserDefaults.standard.object(forKey: recordAudioKey) == nil {
            self.recordAudio = true
        } else {
            self.recordAudio = UserDefaults.standard.bool(forKey: recordAudioKey)
        }

        let savedMic = UserDefaults.standard.string(forKey: microphoneIDKey)
        self.microphoneID = (savedMic?.isEmpty == false) ? savedMic : nil

        let savedDir = UserDefaults.standard.string(forKey: saveDirectoryKey)
        self.customSaveDirectory = (savedDir?.isEmpty == false) ? savedDir : nil

        let savedFormat = UserDefaults.standard.string(forKey: recordingFormatKey)
            .flatMap(RecordingFormat.init(rawValue:)) ?? .mp4
        self.recordingFormat = savedFormat

        let dismissed = UserDefaults.standard.stringArray(forKey: dismissedRecentsKey) ?? []
        self.dismissedRecentPaths = Set(dismissed)
    }

    func dismissRecent(_ url: URL) {
        dismissedRecentPaths.insert(url.path)
    }

    func dismissRecents(_ urls: [URL]) {
        for url in urls {
            dismissedRecentPaths.insert(url.path)
        }
    }

    func restoreDismissedRecents() {
        dismissedRecentPaths.removeAll()
    }

    func applyAppearance() {
        NSApp?.appearance = appearance.nsAppearance
    }

    var isEffectivelyDark: Bool {
        switch appearance {
        case .dark:
            return true
        case .light:
            return false
        case .system:
            let match = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
            return match == .darkAqua
        }
    }

    func toggleLightDark() {
        appearance = isEffectivelyDark ? .light : .dark
    }
}
