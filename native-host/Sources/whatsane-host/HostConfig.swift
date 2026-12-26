import Foundation

/// Written by `prepare` and `allow`, read by the host. Holds paths and origins, never audio.
struct HostConfig: Codable {
    var model: String?
    var modelFolder: String?
    var tokenizerFolder: String?
    var tokenizerFile: String?
    /// "neuralEngine" (default) keeps the GPU free; "all" lets Core ML pick.
    var computeUnits: String?
    var allowedOrigins: [String]?

    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WhatsANE", isDirectory: true)
    }

    static var url: URL {
        if let override = ProcessInfo.processInfo.environment["WHATSANE_CONFIG"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return directory.appendingPathComponent("host.json")
    }

    static func load() -> HostConfig {
        guard let data = try? Data(contentsOf: url),
              let config = try? JSONDecoder().decode(HostConfig.self, from: data)
        else { return HostConfig() }
        return config
    }

    func save() throws {
        let target = Self.url
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: target, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    }
}
