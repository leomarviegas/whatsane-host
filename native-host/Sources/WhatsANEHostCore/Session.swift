import Foundation

public struct SessionLimits: Sendable {
    public var sampleRate = 16_000
    /// 15 minutes; the extension itself refuses audio longer than 10.
    public var maxSamples = 16_000 * 60 * 15
    public var maxChunkBytes = 2 << 20
    public var heartbeat: Duration = .seconds(5)

    public init() {}
}

final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set() {
        lock.lock()
        value = true
        lock.unlock()
    }

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// One upload, then one transcription, at a time. Audio lives only in this process's memory.
public actor HostSession {
    private struct Upload {
        let id: String
        let expected: Int
        let language: String?
        var samples: [Float]
        var nextSeq = 0
    }

    private struct Run {
        let id: String
        let task: Task<Void, Never>
        let flag: CancelFlag
    }

    private let engine: any TranscriptionEngine
    private let limits: SessionLimits
    private let send: @Sendable (Outbound) -> Void
    private let diagnostics: @Sendable (String) -> Void
    private var upload: Upload?
    private var run: Run?

    public init(
        engine: any TranscriptionEngine,
        limits: SessionLimits = SessionLimits(),
        send: @escaping @Sendable (Outbound) -> Void,
        diagnostics: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.engine = engine
        self.limits = limits
        self.send = send
        self.diagnostics = diagnostics
    }

    public func handle(_ message: Inbound) {
        switch message.type {
        case "hello": hello(message)
        case "begin": begin(message)
        case "chunk": chunk(message)
        case "end": end(message)
        case "cancel": cancel(message)
        default: send(.error(.badMessage, "Unknown message type", id: Self.validID(message.id)))
        }
    }

    public func shutdown() {
        upload = nil
        run?.flag.set()
        run?.task.cancel()
    }

    private func hello(_ message: Inbound) {
        guard message.protocol == HostProtocol.version else {
            send(.error(.unsupportedProtocol, "Host speaks protocol \(HostProtocol.version)"))
            return
        }
        let info = engine.info
        var out = Outbound(type: "hello")
        out.protocol = HostProtocol.version
        out.host = HostProtocol.hostVersion
        out.engine = info.name
        out.model = info.model
        out.computeUnits = info.computeUnits
        out.state = engine.isInstalled ? "ready" : "modelMissing"
        send(out)
    }

    private func begin(_ message: Inbound) {
        guard let id = Self.validID(message.id) else {
            send(.error(.badMessage, "Missing or invalid id"))
            return
        }
        guard upload == nil, run == nil else {
            send(.error(.busy, "A transcription is already in progress", id: id))
            return
        }
        guard message.sampleRate == limits.sampleRate else {
            send(.error(.badMessage, "sampleRate must be \(limits.sampleRate)", id: id))
            return
        }
        guard let total = message.totalSamples, total > 0 else {
            send(.error(.badMessage, "totalSamples must be positive", id: id))
            return
        }
        guard total <= limits.maxSamples else {
            send(.error(.tooLarge, "Audio is longer than the host accepts", id: id))
            return
        }
        let language: String?
        switch message.language {
        case nil, "auto": language = nil
        case let code? where Self.isLanguageCode(code): language = code
        default:
            send(.error(.badMessage, "Invalid language code", id: id))
            return
        }
        var samples = [Float]()
        samples.reserveCapacity(total)
        upload = Upload(id: id, expected: total, language: language, samples: samples)
    }

    private func chunk(_ message: Inbound) {
        guard var current = upload, current.id == message.id else {
            send(.error(.badSequence, "No matching upload", id: Self.validID(message.id)))
            return
        }
        // Release the stored copy so appending below does not copy the whole buffer.
        upload = nil
        guard message.seq == current.nextSeq, let encoded = message.pcm16 else {
            send(.error(.badSequence, "Chunk out of order", id: current.id))
            return
        }
        guard encoded.utf8.count <= limits.maxChunkBytes / 3 * 4 + 4,
              let bytes = Data(base64Encoded: encoded), !bytes.isEmpty, bytes.count % 2 == 0
        else {
            send(.error(.badMessage, "Chunk is not 16-bit PCM in base64", id: current.id))
            return
        }
        guard bytes.count <= limits.maxChunkBytes,
              current.samples.count + bytes.count / 2 <= current.expected
        else {
            send(.error(.tooLarge, "More audio than announced", id: current.id))
            return
        }
        bytes.withUnsafeBytes { raw in
            for offset in stride(from: 0, to: raw.count, by: 2) {
                let value = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: Int16.self))
                current.samples.append(Float(value) / 32768)
            }
        }
        current.nextSeq += 1
        upload = current
    }

    private func end(_ message: Inbound) {
        guard let current = upload, current.id == message.id else {
            send(.error(.badSequence, "No matching upload", id: Self.validID(message.id)))
            return
        }
        upload = nil
        guard current.samples.count == current.expected else {
            send(.error(.badSequence, "Sample count does not match totalSamples", id: current.id))
            return
        }
        let flag = CancelFlag()
        let id = current.id
        let task = Task { [engine, limits, send, diagnostics] in
            let outcome = await Self.execute(
                id: id, samples: current.samples, language: current.language, flag: flag,
                engine: engine, limits: limits, send: send, diagnostics: diagnostics)
            await self.finish(id, with: outcome)
        }
        run = Run(id: id, task: task, flag: flag)
    }

    private func cancel(_ message: Inbound) {
        if let current = upload, current.id == message.id {
            upload = nil
            send(.error(.cancelled, "Cancelled", id: current.id))
        } else if let run, run.id == message.id {
            run.flag.set()
            run.task.cancel()
        }
    }

    /// Frees the slot before answering, so a `begin` sent on receipt of the answer is never BUSY.
    private func finish(_ id: String, with outcome: Outbound) {
        if run?.id == id { run = nil }
        send(outcome)
    }

    private static func execute(
        id: String, samples: [Float], language: String?, flag: CancelFlag,
        engine: any TranscriptionEngine, limits: SessionLimits,
        send: @escaping @Sendable (Outbound) -> Void,
        diagnostics: @escaping @Sendable (String) -> Void
    ) async -> Outbound {
        let clock = ContinuousClock()
        let started = clock.now
        // The extension treats silence as a hung host; keep its idle timer alive while we work.
        let heartbeat = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: limits.heartbeat)
                if Task.isCancelled { break }
                send(.progress("working", id: id))
            }
        }
        defer { heartbeat.cancel() }
        do {
            send(.progress("loading", id: id))
            try await engine.load()
            guard !flag.isSet else { return .error(.cancelled, "Cancelled", id: id) }
            send(.progress("transcribing", id: id))
            let transcript = try await engine.transcribe(samples: samples, language: language) { !flag.isSet }
            guard !flag.isSet else { return .error(.cancelled, "Cancelled", id: id) }
            let elapsed = clock.now - started
            let info = engine.info
            var out = Outbound(type: "result", id: id)
            out.text = transcript.text
            out.language = transcript.language
            out.audioSeconds = Double(samples.count) / Double(limits.sampleRate)
            out.elapsedMs = Int(elapsed.components.seconds * 1000)
                + Int(elapsed.components.attoseconds / 1_000_000_000_000_000)
            out.engine = info.name
            out.model = info.model
            out.computeUnits = info.computeUnits
            return out
        } catch EngineError.modelMissing {
            return .error(.modelMissing, "No model is installed for the host", id: id)
        } catch is CancellationError {
            return .error(.cancelled, "Cancelled", id: id)
        } catch {
            // Engine detail stays in the local log; it can carry file paths.
            diagnostics("engine failure: \(error)")
            return .error(.engineFailed, "Transcription engine failed", id: id)
        }
    }

    static func validID(_ id: String?) -> String? {
        guard let id, !id.isEmpty, id.utf8.count <= 64,
              id.utf8.allSatisfy({ byte in
                  (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                      || byte == 45 || byte == 95
              })
        else { return nil }
        return id
    }

    static func isLanguageCode(_ code: String) -> Bool {
        (2...3).contains(code.utf8.count) && code.utf8.allSatisfy { (97...122).contains($0) }
    }
}
