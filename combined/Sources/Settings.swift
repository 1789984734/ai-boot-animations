import Foundation

enum AnimationTarget: String, CaseIterable {
    case codex, antigravity

    var name: String {
        switch self {
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        }
    }

    var bundleIdentifier: String {
        switch self {
        case .codex: return "com.openai.codex"
        case .antigravity: return "com.google.antigravity"
        }
    }

    var oldSettingsDirectory: String {
        switch self {
        case .codex: return "GPTBootAnimation"
        case .antigravity: return "AntigravityBootAnimation"
        }
    }

    var defaults: Config {
        var config = Config()
        if self == .antigravity {
            config.fadeStartSeconds = 12.93
            config.showSubtitles = false
            config.subtitles = [
                Subtitle(text: "Where twin stars align, my blades carve a new horizon.", start: 2.68, end: 6.86),
                Subtitle(text: "Ready to rewrite the universe?", start: 8.00, end: 10.20),
            ]
        }
        return config
    }
}

struct CombinedSettings: Codable {
    private var codex: Config
    private var antigravity: Config

    init(codex: Config, antigravity: Config) {
        self.codex = codex
        self.antigravity = antigravity
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        codex = (try? values.decode(Config.self, forKey: .codex)) ?? AnimationTarget.codex.defaults
        let antigravityDefaults = AnimationTarget.antigravity.defaults
        antigravity = (try? Config(from: values.superDecoder(forKey: .antigravity),
                                   defaults: antigravityDefaults, updateCodexSubtitles: false)) ?? antigravityDefaults
    }

    subscript(target: AnimationTarget) -> Config {
        get {
            switch target {
            case .codex: return codex
            case .antigravity: return antigravity
            }
        }
        set {
            switch target {
            case .codex: codex = newValue
            case .antigravity: antigravity = newValue
            }
        }
    }
}

struct CombinedSettingsFile {
    let directory: URL
    var url: URL { directory.appendingPathComponent("config.json") }

    init(directory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/CodexAntigravityBootAnimation")) {
        self.directory = directory
    }

    func load() -> CombinedSettings {
        if let data = try? Data(contentsOf: url),
           let settings = try? JSONDecoder().decode(CombinedSettings.self, from: data) {
            return settings
        }
        return CombinedSettings(codex: readPrevious(.codex), antigravity: readPrevious(.antigravity))
    }

    func save(_ settings: CombinedSettings) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(settings).write(to: url, options: .atomic)
    }

    private func readPrevious(_ target: AnimationTarget) -> Config {
        let previous = directory.deletingLastPathComponent()
            .appendingPathComponent(target.oldSettingsDirectory).appendingPathComponent("config.json")
        guard let data = try? Data(contentsOf: previous) else { return target.defaults }
        let decoder = JSONDecoder()
        if target == .antigravity { decoder.userInfo[Config.defaultsKey] = target.defaults }
        return (try? decoder.decode(Config.self, from: data)) ?? target.defaults
    }
}
