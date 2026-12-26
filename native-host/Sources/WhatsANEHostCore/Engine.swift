import Foundation

public struct EngineInfo: Sendable, Equatable {
    public var name: String
    public var model: String
    public var computeUnits: String

    public init(name: String, model: String, computeUnits: String) {
        self.name = name
        self.model = model
        self.computeUnits = computeUnits
    }
}

public struct Transcript: Sendable, Equatable {
    public var text: String
    public var language: String

    public init(text: String, language: String) {
        self.text = text
        self.language = language
    }
}

public enum EngineError: Error, Equatable {
    case modelMissing
    case failed(String)
}

/// The seam between the wire protocol and whatever runs the model.
///
/// WhisperKit (Core ML) is the only implementation today. An ONNX Runtime engine using its
/// Core ML execution provider, or a FluidAudio/Parakeet engine, would conform to the same
/// protocol; an MLX engine would too, but MLX runs on the GPU and never reaches the ANE.
public protocol TranscriptionEngine: Sendable {
    var info: EngineInfo { get }
    /// True when every file needed to run offline is already on disk.
    var isInstalled: Bool { get }
    func load() async throws
    /// `samples` are 16 kHz mono in [-1, 1]. `language` nil means detect.
    func transcribe(
        samples: [Float], language: String?, shouldContinue: @escaping @Sendable () -> Bool
    ) async throws -> Transcript
}
