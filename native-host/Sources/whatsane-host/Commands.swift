import Foundation
import WhatsANEHostCore
import WhisperKit

func note(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

func matches(_ value: String, _ pattern: String) -> Bool {
    value.range(of: pattern, options: .regularExpression) != nil
}

/// Chrome starts the host with the calling extension's origin as the first argument.
func runHost(origin: String?) async -> Never {
    let config = HostConfig.load()
    // Dependencies print to stdout; move the protocol to a private descriptor so nothing
    // but framed JSON can reach the browser.
    let wire = dup(STDOUT_FILENO)
    dup2(STDERR_FILENO, STDOUT_FILENO)
    let writer = FrameWriter(fileDescriptor: wire)

    guard let origin, (config.allowedOrigins ?? []).contains(origin) else {
        writer.send(.error(.originNotAllowed, "Caller is not registered with this host"))
        exit(2)
    }

    let session = HostSession(
        engine: WhisperKitEngine(config: config),
        send: { writer.send($0) },
        diagnostics: { note("whatsane-host: \($0)") }
    )

    let (frames, continuation) = AsyncStream<Data>.makeStream()
    let reader = Thread {
        let source = FrameReader(fileDescriptor: STDIN_FILENO)
        do {
            while let frame = try source.next() { continuation.yield(frame) }
        } catch FrameError.tooLarge {
            // The stream cannot be resynchronised after an oversized frame.
            writer.send(.error(.tooLarge, "Message exceeds the host limit"))
        } catch {
            note("whatsane-host: input stream ended mid-frame")
        }
        continuation.finish()
    }
    reader.start()

    let decoder = JSONDecoder()
    for await frame in frames {
        guard let message = try? decoder.decode(Inbound.self, from: frame) else {
            writer.send(.error(.badMessage, "Malformed message"))
            continue
        }
        await session.handle(message)
    }
    await session.shutdown()
    exit(0)
}

/// Install-time only: the one place this binary uses the network.
func runPrepare(model: String, compute: String?) async throws {
    guard matches(model, "^[A-Za-z0-9._-]{1,96}$") else {
        throw CommandError.usage("Invalid model name")
    }
    let base = HostConfig.directory.appendingPathComponent("models", isDirectory: true)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

    note("Downloading \(model) …")
    let folder = try await WhisperKit.download(variant: model, downloadBase: base)

    var config = HostConfig.load()
    let chosen = computeUnits(named: compute ?? config.computeUnits)
    note("Compiling for this Mac (\(chosen.label)); the first load can take several minutes …")
    let started = Date()
    _ = try await WhisperKit(WhisperKitConfig(
        modelFolder: folder.path,
        tokenizerFolder: base,
        computeOptions: ModelComputeOptions(audioEncoderCompute: chosen.units, textDecoderCompute: chosen.units),
        verbose: false,
        logLevel: .none,
        prewarm: false,
        load: true,
        download: false
    ))
    note(String(format: "Loaded in %.1f s", Date().timeIntervalSince(started)))

    guard let tokenizer = findTokenizer(under: [folder, base]) else {
        throw CommandError.failed("Tokenizer was not stored under \(base.path)")
    }
    config.model = folder.lastPathComponent
    config.modelFolder = folder.path
    config.tokenizerFolder = base.path
    config.tokenizerFile = tokenizer.path
    config.computeUnits = chosen.label == "all" ? "all" : "neuralEngine"
    try config.save()
    note("Model ready: \(folder.lastPathComponent)")
}

private func findTokenizer(under roots: [URL]) -> URL? {
    for root in roots {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
        for case let file as URL in walker where file.lastPathComponent == "tokenizer.json" {
            return file
        }
    }
    return nil
}

func runAllow(extensionID: String) throws {
    guard matches(extensionID, "^[a-p]{32}$") else {
        throw CommandError.usage("Extension id must be 32 letters a-p")
    }
    var config = HostConfig.load()
    let origin = "chrome-extension://\(extensionID)/"
    var origins = config.allowedOrigins ?? []
    if !origins.contains(origin) { origins.append(origin) }
    config.allowedOrigins = origins
    try config.save()
    note("Allowed \(origin)")
}

/// Points the host at a model the installer already placed on disk. Uses no network.
func runAdopt(models: String, model: String) throws {
    guard matches(model, "^[A-Za-z0-9._-]{1,96}$") else {
        throw CommandError.usage("Invalid model name")
    }
    let base = URL(fileURLWithPath: models, isDirectory: true)
    let folder = base.appendingPathComponent("models/argmaxinc/whisperkit-coreml/\(model)", isDirectory: true)
    guard let tokenizer = findTokenizer(under: [folder, base]) else {
        throw CommandError.failed("No tokenizer under \(base.path)")
    }
    var config = HostConfig.load()
    config.model = model
    config.modelFolder = folder.path
    config.tokenizerFolder = base.path
    config.tokenizerFile = tokenizer.path
    config.computeUnits = config.computeUnits ?? "neuralEngine"
    guard WhisperKitEngine(config: config).isInstalled else {
        throw CommandError.failed("Incomplete model at \(folder.path)")
    }
    try config.save()
    note("Model ready: \(model)")
}

/// Writes the browser's native messaging manifest for this binary and its allowed origins.
/// Done here because a Mac without developer tools has no python3 to write JSON safely.
func runRegister(name: String, directory: String) throws {
    guard matches(name, "^[a-z0-9_]+([.][a-z0-9_]+)*$") else {
        throw CommandError.usage("Invalid host name")
    }
    let origins = HostConfig.load().allowedOrigins ?? []
    guard !origins.isEmpty, let binary = Bundle.main.executableURL else {
        throw CommandError.failed("No extension is allowed yet; run allow first")
    }
    let manifest: [String: Any] = [
        "name": name,
        "description": "WhatsANE local transcription host (Whisper on Core ML)",
        "path": binary.path,
        "type": "stdio",
        "allowed_origins": origins,
    ]
    let folder = URL(fileURLWithPath: directory, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let data = try JSONSerialization.data(
        withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    let target = folder.appendingPathComponent("\(name).json")
    try data.write(to: target, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target.path)
    note("Registered \(target.path)")
}

func runStatus() {
    let config = HostConfig.load()
    let engine = WhisperKitEngine(config: config)
    print("host \(HostProtocol.hostVersion) · protocol \(HostProtocol.version)")
    print("config \(HostConfig.url.path)")
    print("model \(config.model ?? "-") · installed \(engine.isInstalled) · compute \(engine.info.computeUnits)")
    print("origins \((config.allowedOrigins ?? []).joined(separator: " "))")
}

enum CommandError: Error {
    case usage(String)
    case failed(String)
}
