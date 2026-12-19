import Foundation

public enum HUDPosition: String, CaseIterable, Codable, Sendable, Identifiable {
    case underNotch
    case topRight
    case center

    public var id: Self { self }

    public var title: String {
        switch self {
        case .underNotch: "Under Notch"
        case .topRight: "Top Right"
        case .center: "Center"
        }
    }
}

public enum HUDSize: String, CaseIterable, Codable, Sendable, Identifiable {
    case compact
    case regular

    public var id: Self { self }

    public var title: String {
        switch self {
        case .compact: "Compact"
        case .regular: "Regular"
        }
    }
}

public enum DisplayScope: String, CaseIterable, Codable, Sendable, Identifiable {
    case activeDisplay
    case allDisplays

    public var id: Self { self }

    public var title: String {
        switch self {
        case .activeDisplay: "Active Display"
        case .allDisplays: "All Displays"
        }
    }
}

public struct YKBarSettings: Equatable, Codable, Sendable {
    public var hudPosition: HUDPosition = .underNotch
    public var hudSize: HUDSize = .regular
    public var displayScope: DisplayScope = .allDisplays
    public var screenEdgeGlow: Bool = true
    public var hideFromScreenShares: Bool = true
    public var soundName: String = "Glass"
    public var repeatSoundSeconds: Int = 5
    public var monitorOpenPGP: Bool = true
    public var keyNicknames: [String: String] = [:]

    public static let availableSounds: [String] = [
        "",
        "Glass",
        "Pop",
        "Ping",
        "Hero",
        "Submarine",
        "Tink",
        "Funk",
        "Morse",
        "Purr",
        "Bottle",
    ]

    public init() {}

    public mutating func setNickname(_ nickname: String, for keyID: String) {
        let trimmed = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            keyNicknames.removeValue(forKey: keyID)
        } else {
            keyNicknames[keyID] = trimmed
        }
    }

    public func applying(_ patch: PartialYKBarSettings) -> YKBarSettings {
        var copy = self
        if let v = patch.hudPosition { copy.hudPosition = v }
        if let v = patch.hudSize { copy.hudSize = v }
        if let v = patch.displayScope { copy.displayScope = v }
        if let v = patch.screenEdgeGlow { copy.screenEdgeGlow = v }
        if let v = patch.hideFromScreenShares { copy.hideFromScreenShares = v }
        if let v = patch.soundName { copy.soundName = v }
        if let v = patch.repeatSoundSeconds { copy.repeatSoundSeconds = v }
        if let v = patch.monitorOpenPGP { copy.monitorOpenPGP = v }
        if let names = patch.keyNicknames {
            for (k, v) in names {
                copy.setNickname(v, for: k)
            }
        }
        return copy
    }

    public func diff(from base: YKBarSettings) -> PartialYKBarSettings {
        var patch = PartialYKBarSettings()
        if hudPosition != base.hudPosition { patch.hudPosition = hudPosition }
        if hudSize != base.hudSize { patch.hudSize = hudSize }
        if displayScope != base.displayScope { patch.displayScope = displayScope }
        if screenEdgeGlow != base.screenEdgeGlow { patch.screenEdgeGlow = screenEdgeGlow }
        if hideFromScreenShares != base.hideFromScreenShares { patch.hideFromScreenShares = hideFromScreenShares }
        if soundName != base.soundName { patch.soundName = soundName }
        if repeatSoundSeconds != base.repeatSoundSeconds { patch.repeatSoundSeconds = repeatSoundSeconds }
        if monitorOpenPGP != base.monitorOpenPGP { patch.monitorOpenPGP = monitorOpenPGP }

        var nameDiff: [String: String] = [:]
        let allKeys = Set(keyNicknames.keys).union(base.keyNicknames.keys)
        for key in allKeys {
            let cur = keyNicknames[key] ?? ""
            let orig = base.keyNicknames[key] ?? ""
            if cur != orig {
                nameDiff[key] = cur
            }
        }
        if !nameDiff.isEmpty {
            patch.keyNicknames = nameDiff
        }
        return patch
    }
}

/// Optional-field overlay used for both `~/.config/ykbar/defaults.json` and UserDefaults overrides.
public struct PartialYKBarSettings: Equatable, Codable, Sendable {
    public var hudPosition: HUDPosition?
    public var hudSize: HUDSize?
    public var displayScope: DisplayScope?
    public var screenEdgeGlow: Bool?
    public var hideFromScreenShares: Bool?
    public var soundName: String?
    public var repeatSoundSeconds: Int?
    public var monitorOpenPGP: Bool?
    public var keyNicknames: [String: String]?

    public init() {}

    public var isEmpty: Bool {
        hudPosition == nil
            && hudSize == nil
            && displayScope == nil
            && screenEdgeGlow == nil
            && hideFromScreenShares == nil
            && soundName == nil
            && repeatSoundSeconds == nil
            && monitorOpenPGP == nil
            && (keyNicknames == nil || keyNicknames?.isEmpty == true)
    }
}

public final class SettingsStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let baseConfigURL: URL?
    private let overridesKey = "dev.ykbar.overrides.v1"
    private let legacyKey = "dev.ykbar.settings.v1"

    public static var defaultBaseConfigURL: URL {
        let env = ProcessInfo.processInfo.environment
        if let xdg = env["XDG_CONFIG_HOME"], !xdg.isEmpty {
            return URL(fileURLWithPath: xdg).appendingPathComponent("ykbar/defaults.json")
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/ykbar/defaults.json")
    }

    public init(
        defaults: UserDefaults = .standard,
        baseConfigURL: URL? = SettingsStore.defaultBaseConfigURL
    ) {
        self.defaults = defaults
        self.baseConfigURL = baseConfigURL
    }

    public func loadBase() -> YKBarSettings {
        var settings = YKBarSettings()
        if let url = baseConfigURL,
           let data = try? Data(contentsOf: url),
           let patch = try? JSONDecoder().decode(PartialYKBarSettings.self, from: data)
        {
            settings = settings.applying(patch)
        }
        return settings
    }

    public func load() -> YKBarSettings {
        var settings = loadBase()
        if let data = defaults.data(forKey: overridesKey),
           let patch = try? JSONDecoder().decode(PartialYKBarSettings.self, from: data)
        {
            settings = settings.applying(patch)
        } else if let legacyData = defaults.data(forKey: legacyKey),
                  let legacy = try? JSONDecoder().decode(YKBarSettings.self, from: legacyData)
        {
            // Migrate legacy full snapshot cleanly while preserving any new base nicknames.
            var merged = legacy
            for (k, v) in settings.keyNicknames where merged.keyNicknames[k] == nil {
                merged.keyNicknames[k] = v
            }
            settings = merged
        }
        return settings
    }

    public func save(_ settings: YKBarSettings) {
        let patch = settings.diff(from: loadBase())
        defaults.removeObject(forKey: legacyKey)
        if patch.isEmpty {
            defaults.removeObject(forKey: overridesKey)
            return
        }
        guard let data = try? JSONEncoder().encode(patch) else { return }
        defaults.set(data, forKey: overridesKey)
    }
}
