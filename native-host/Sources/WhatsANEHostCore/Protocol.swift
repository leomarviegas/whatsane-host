import Foundation

public enum HostProtocol {
    public static let version = 1
    public static let hostVersion = "0.2.0"
}

public enum HostErrorCode: String, Sendable {
    case badMessage = "BAD_MESSAGE"
    case unsupportedProtocol = "UNSUPPORTED_PROTOCOL"
    case originNotAllowed = "ORIGIN_NOT_ALLOWED"
    case busy = "BUSY"
    case badSequence = "BAD_SEQUENCE"
    case tooLarge = "TOO_LARGE"
    case modelMissing = "MODEL_MISSING"
    case engineFailed = "ENGINE_FAILED"
    case cancelled = "CANCELLED"
}

/// Extension → host. One flat shape keeps decoding strict and allocation-free of `Any`.
public struct Inbound: Decodable, Sendable {
    public var type: String
    public var `protocol`: Int?
    public var id: String?
    public var sampleRate: Int?
    public var totalSamples: Int?
    public var language: String?
    public var seq: Int?
    public var pcm16: String?

    public init(
        type: String, protocol: Int? = nil, id: String? = nil, sampleRate: Int? = nil,
        totalSamples: Int? = nil, language: String? = nil, seq: Int? = nil, pcm16: String? = nil
    ) {
        self.type = type
        self.protocol = `protocol`
        self.id = id
        self.sampleRate = sampleRate
        self.totalSamples = totalSamples
        self.language = language
        self.seq = seq
        self.pcm16 = pcm16
    }
}

/// Host → extension. Nil fields are omitted from the JSON.
public struct Outbound: Encodable, Sendable, Equatable {
    public var type: String
    public var id: String?
    public var `protocol`: Int?
    public var host: String?
    public var engine: String?
    public var model: String?
    public var computeUnits: String?
    public var state: String?
    public var text: String?
    public var language: String?
    public var audioSeconds: Double?
    public var elapsedMs: Int?
    public var stage: String?
    public var code: String?
    public var message: String?

    public init(type: String, id: String? = nil) {
        self.type = type
        self.id = id
    }

    public static func error(_ code: HostErrorCode, _ message: String, id: String? = nil) -> Outbound {
        var out = Outbound(type: "error", id: id)
        out.code = code.rawValue
        out.message = message
        return out
    }

    public static func progress(_ stage: String, id: String) -> Outbound {
        var out = Outbound(type: "progress", id: id)
        out.stage = stage
        return out
    }
}
