import CoreML
import Foundation
import WhatsANEHostCore
import WhisperKit

private struct Pipeline: @unchecked Sendable {
    let kit: WhisperKit
}

func computeUnits(named name: String?) -> (units: MLComputeUnits, label: String) {
    name == "all" ? (.all, "all") : (.cpuAndNeuralEngine, "cpuAndNeuralEngine")
}

/// Whisper on Core ML. Core ML is the only public route to the Neural Engine; asking for
/// `.cpuAndNeuralEngine` excludes the GPU but Core ML still decides per layer between ANE and CPU.
actor WhisperKitEngine: TranscriptionEngine {
    nonisolated let info: EngineInfo
    private nonisolated let modelFolder: String?
    private nonisolated let tokenizerFolder: String?
    private nonisolated let tokenizerFile: String?
    private nonisolated let units: MLComputeUnits
    private var pipeline: Pipeline?
    private var loading: Task<Pipeline, Error>?

    init(config: HostConfig) {
        let compute = computeUnits(named: config.computeUnits)
        units = compute.units
        modelFolder = config.modelFolder
        tokenizerFolder = config.tokenizerFolder
        tokenizerFile = config.tokenizerFile
        info = EngineInfo(name: "whisperkit", model: config.model ?? "", computeUnits: compute.label)
    }

    /// WhisperKit fetches a missing tokenizer from the network. Requiring it on disk here is
    /// what keeps the running host offline.
    nonisolated var isInstalled: Bool {
        guard let modelFolder, let tokenizerFile else { return false }
        let files = FileManager.default
        let folder = URL(fileURLWithPath: modelFolder)
        // Checked up front so a broken install is reported before any audio is uploaded.
        let components = ["MelSpectrogram", "AudioEncoder", "TextDecoder"].allSatisfy { name in
            ["mlmodelc", "mlpackage"].contains { kind in
                var isDirectory: ObjCBool = false
                let bundle = folder.appendingPathComponent("\(name).\(kind)").path
                return files.fileExists(atPath: bundle, isDirectory: &isDirectory) && isDirectory.boolValue
                    && !((try? files.contentsOfDirectory(atPath: bundle)) ?? []).isEmpty
            }
        }
        let tokenizer = try? files.attributesOfItem(atPath: tokenizerFile)
        let tokenizerIsFile = tokenizer?[.type] as? FileAttributeType == .typeRegular
            && (tokenizer?[.size] as? Int ?? 0) > 0
        return components && tokenizerIsFile
    }

    func load() async throws {
        _ = try await loaded()
    }

    private func loaded() async throws -> Pipeline {
        if let pipeline { return pipeline }
        if let loading { return try await loading.value }
        guard isInstalled, let modelFolder else { throw EngineError.modelMissing }
        let task = Task { [units, tokenizerFolder] in
            let config = WhisperKitConfig(
                modelFolder: modelFolder,
                tokenizerFolder: tokenizerFolder.map { URL(fileURLWithPath: $0) },
                computeOptions: ModelComputeOptions(audioEncoderCompute: units, textDecoderCompute: units),
                verbose: false,
                logLevel: .none,
                prewarm: false,
                load: true,
                download: false
            )
            return Pipeline(kit: try await WhisperKit(config))
        }
        loading = task
        defer { loading = nil }
        do {
            let ready = try await task.value
            pipeline = ready
            return ready
        } catch {
            throw EngineError.failed("load: \(error)")
        }
    }

    func transcribe(
        samples: [Float], language: String?, shouldContinue: @escaping @Sendable () -> Bool
    ) async throws -> Transcript {
        let kit = try await loaded().kit
        let options = DecodingOptions(
            task: .transcribe,
            language: language,
            usePrefillPrompt: true,
            detectLanguage: language == nil,
            skipSpecialTokens: true
        )
        let results: [TranscriptionResult]
        do {
            // Labelled on purpose: as a trailing closure it would bind to `segmentCallback`.
            let stopWhenCancelled: TranscriptionCallback = { _ in shouldContinue() ? nil : false }
            results = try await kit.transcribe(
                audioArray: samples, decodeOptions: options, callback: stopWhenCancelled)
        } catch {
            throw EngineError.failed("transcribe: \(error)")
        }
        let text = results.map(\.text).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Transcript(text: text, language: results.first?.language ?? language ?? "")
    }
}
