import Foundation
import XCTest
@testable import WhatsANEHostCore

final class MockEngine: TranscriptionEngine, @unchecked Sendable {
    let info = EngineInfo(name: "mock", model: "mock-model", computeUnits: "none")
    var isInstalled = true
    var failure: EngineError?
    var blockUntilCancelled = false
    private let lock = NSLock()
    private var stored: [Float] = []
    private var storedLanguage: String?

    var received: [Float] { lock.lock(); defer { lock.unlock() }; return stored }
    var receivedLanguage: String? { lock.lock(); defer { lock.unlock() }; return storedLanguage }

    func load() async throws {
        if !isInstalled { throw EngineError.modelMissing }
    }

    func transcribe(
        samples: [Float], language: String?, shouldContinue: @escaping @Sendable () -> Bool
    ) async throws -> Transcript {
        lock.lock()
        stored = samples
        storedLanguage = language
        lock.unlock()
        if let failure { throw failure }
        while blockUntilCancelled && shouldContinue() {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return Transcript(text: "ola mundo", language: language ?? "pt")
    }
}

final class HostSessionTests: XCTestCase {
    private var engine: MockEngine!
    private var session: HostSession!
    private var replies: AsyncStream<Outbound>.Iterator!

    override func setUp() {
        engine = MockEngine()
        var limits = SessionLimits()
        limits.maxSamples = 8
        limits.heartbeat = .seconds(60)
        let (stream, continuation) = AsyncStream<Outbound>.makeStream()
        replies = stream.makeAsyncIterator()
        session = HostSession(engine: engine, limits: limits, send: { continuation.yield($0) })
    }

    /// Next reply that is not a progress heartbeat.
    private func reply() async -> Outbound {
        while let message = await replies.next() {
            if message.type != "progress" { return message }
        }
        XCTFail("stream ended")
        return Outbound(type: "none")
    }

    private func pcm(_ values: [Int16]) -> String {
        values.withUnsafeBufferPointer { Data(buffer: $0) }.base64EncodedString()
    }

    private func begin(_ id: String = "job-1", total: Int = 4, language: String? = "auto") async {
        await session.handle(Inbound(type: "begin", id: id, sampleRate: 16_000, totalSamples: total, language: language))
    }

    func testHelloReportsEngineAndState() async {
        await session.handle(Inbound(type: "hello", protocol: 1))
        let ready = await reply()
        XCTAssertEqual(ready.state, "ready")
        XCTAssertEqual(ready.engine, "mock")
        XCTAssertEqual(ready.protocol, 1)

        engine.isInstalled = false
        await session.handle(Inbound(type: "hello", protocol: 1))
        let missing = await reply()
        XCTAssertEqual(missing.state, "modelMissing")
    }

    func testHelloRejectsOtherProtocols() async {
        await session.handle(Inbound(type: "hello", protocol: 2))
        let out = await reply()
        XCTAssertEqual(out.code, "UNSUPPORTED_PROTOCOL")
    }

    func testChunkedUploadReachesEngineAsFloats() async {
        await begin(language: "pt")
        await session.handle(Inbound(type: "chunk", id: "job-1", seq: 0, pcm16: pcm([-32768, 16384])))
        await session.handle(Inbound(type: "chunk", id: "job-1", seq: 1, pcm16: pcm([0, 8192])))
        await session.handle(Inbound(type: "end", id: "job-1"))
        let out = await reply()
        XCTAssertEqual(out.type, "result")
        XCTAssertEqual(out.text, "ola mundo")
        XCTAssertEqual(out.language, "pt")
        XCTAssertEqual(out.model, "mock-model")
        XCTAssertEqual(engine.received, [-1.0, 0.5, 0.0, 0.25])
        XCTAssertEqual(engine.receivedLanguage, "pt")
    }

    func testAutoLanguageBecomesNil() async {
        await begin(total: 1)
        await session.handle(Inbound(type: "chunk", id: "job-1", seq: 0, pcm16: pcm([1])))
        await session.handle(Inbound(type: "end", id: "job-1"))
        _ = await reply()
        XCTAssertNil(engine.receivedLanguage)
    }

    func testOutOfOrderChunkDropsTheUpload() async {
        await begin()
        await session.handle(Inbound(type: "chunk", id: "job-1", seq: 1, pcm16: pcm([1, 2])))
        let failed = await reply()
        XCTAssertEqual(failed.code, "BAD_SEQUENCE")
        // The failed upload no longer blocks the next one.
        await begin("job-2", total: 1)
        await session.handle(Inbound(type: "chunk", id: "job-2", seq: 0, pcm16: pcm([1])))
        await session.handle(Inbound(type: "end", id: "job-2"))
        let ok = await reply()
        XCTAssertEqual(ok.type, "result")
        XCTAssertEqual(ok.id, "job-2")
    }

    func testSlotIsFreeAsSoonAsTheResultIsSeen() async {
        for round in 1...50 {
            let id = "job-\(round)"
            await begin(id, total: 1)
            await session.handle(Inbound(type: "chunk", id: id, seq: 0, pcm16: pcm([1])))
            await session.handle(Inbound(type: "end", id: id))
            let out = await reply()
            XCTAssertEqual(out.type, "result")
            XCTAssertEqual(out.id, id)
        }
    }

    func testSecondBeginIsBusy() async {
        await begin()
        await begin("job-2")
        let out = await reply()
        XCTAssertEqual(out.code, "BUSY")
        XCTAssertEqual(out.id, "job-2")
    }

    func testAnnouncedAudioOverLimitIsRefused() async {
        await begin(total: 9)
        let out = await reply()
        XCTAssertEqual(out.code, "TOO_LARGE")
    }

    func testMoreAudioThanAnnouncedIsRefused() async {
        await begin(total: 1)
        await session.handle(Inbound(type: "chunk", id: "job-1", seq: 0, pcm16: pcm([1, 2])))
        let out = await reply()
        XCTAssertEqual(out.code, "TOO_LARGE")
    }

    func testEndWithMissingSamplesIsRefused() async {
        await begin()
        await session.handle(Inbound(type: "chunk", id: "job-1", seq: 0, pcm16: pcm([1, 2])))
        await session.handle(Inbound(type: "end", id: "job-1"))
        let out = await reply()
        XCTAssertEqual(out.code, "BAD_SEQUENCE")
    }

    func testInvalidInputsAreRejected() async {
        await session.handle(Inbound(type: "begin", id: "job-1", sampleRate: 44_100, totalSamples: 4))
        var out = await reply()
        XCTAssertEqual(out.code, "BAD_MESSAGE")

        await begin(language: "../etc")
        out = await reply()
        XCTAssertEqual(out.code, "BAD_MESSAGE")

        await session.handle(Inbound(type: "begin", id: "bad id!", sampleRate: 16_000, totalSamples: 4))
        out = await reply()
        XCTAssertEqual(out.code, "BAD_MESSAGE")

        await begin(total: 2)
        await session.handle(Inbound(type: "chunk", id: "job-1", seq: 0, pcm16: "not base64 !!"))
        out = await reply()
        XCTAssertEqual(out.code, "BAD_MESSAGE")

        await session.handle(Inbound(type: "shutdown-the-mac"))
        out = await reply()
        XCTAssertEqual(out.code, "BAD_MESSAGE")
    }

    func testCancelStopsARunningTranscription() async {
        engine.blockUntilCancelled = true
        await begin(total: 1)
        await session.handle(Inbound(type: "chunk", id: "job-1", seq: 0, pcm16: pcm([1])))
        await session.handle(Inbound(type: "end", id: "job-1"))
        await session.handle(Inbound(type: "cancel", id: "job-1"))
        let out = await reply()
        XCTAssertEqual(out.code, "CANCELLED")
        XCTAssertEqual(out.id, "job-1")
    }

    func testCancelledRunFreesTheSlot() async {
        engine.blockUntilCancelled = true
        await begin(total: 1)
        await session.handle(Inbound(type: "chunk", id: "job-1", seq: 0, pcm16: pcm([1])))
        await session.handle(Inbound(type: "end", id: "job-1"))
        await session.handle(Inbound(type: "cancel", id: "job-1"))
        _ = await reply()
        engine.blockUntilCancelled = false
        await begin("job-2", total: 1)
        await session.handle(Inbound(type: "chunk", id: "job-2", seq: 0, pcm16: pcm([1])))
        await session.handle(Inbound(type: "end", id: "job-2"))
        let out = await reply()
        XCTAssertEqual(out.type, "result")
        XCTAssertEqual(out.id, "job-2")
    }

    func testMissingModelIsReported() async {
        engine.isInstalled = false
        await begin(total: 1)
        await session.handle(Inbound(type: "chunk", id: "job-1", seq: 0, pcm16: pcm([1])))
        await session.handle(Inbound(type: "end", id: "job-1"))
        let out = await reply()
        XCTAssertEqual(out.code, "MODEL_MISSING")
    }

    func testEngineFailureDoesNotLeakDetail() async {
        engine.failure = .failed("/Users/someone/private/path exploded")
        await begin(total: 1)
        await session.handle(Inbound(type: "chunk", id: "job-1", seq: 0, pcm16: pcm([1])))
        await session.handle(Inbound(type: "end", id: "job-1"))
        let out = await reply()
        XCTAssertEqual(out.code, "ENGINE_FAILED")
        XCTAssertEqual(out.message, "Transcription engine failed")
    }
}

final class FramingTests: XCTestCase {
    func testRoundTripThroughAPipe() throws {
        let pipe = Pipe()
        let writer = FrameWriter(fileDescriptor: pipe.fileHandleForWriting.fileDescriptor)
        writer.send(.progress("loading", id: "a"))
        writer.send(.error(.busy, "busy", id: "b"))
        try pipe.fileHandleForWriting.close()

        let reader = FrameReader(fileDescriptor: pipe.fileHandleForReading.fileDescriptor)
        let first = try XCTUnwrap(try reader.next())
        XCTAssertEqual(try JSONSerialization.jsonObject(with: first) as? [String: String],
                       ["type": "progress", "id": "a", "stage": "loading"])
        XCTAssertNotNil(try reader.next())
        XCTAssertNil(try reader.next())
    }

    func testOversizedInboundFrameIsRefusedBeforeReadingIt() throws {
        let pipe = Pipe()
        var length = UInt32(Framing.maxInboundBytes + 1)
        pipe.fileHandleForWriting.write(Data(bytes: &length, count: 4))
        try pipe.fileHandleForWriting.close()
        let reader = FrameReader(fileDescriptor: pipe.fileHandleForReading.fileDescriptor)
        XCTAssertThrowsError(try reader.next()) { error in
            XCTAssertEqual(error as? FrameError, .tooLarge(Framing.maxInboundBytes + 1))
        }
    }

    func testTruncatedFrameThrows() throws {
        let pipe = Pipe()
        var length = UInt32(10)
        var data = Data(bytes: &length, count: 4)
        data.append(Data("abc".utf8))
        pipe.fileHandleForWriting.write(data)
        try pipe.fileHandleForWriting.close()
        let reader = FrameReader(fileDescriptor: pipe.fileHandleForReading.fileDescriptor)
        XCTAssertThrowsError(try reader.next()) { XCTAssertEqual($0 as? FrameError, .truncated) }
    }

    func testOversizedReplyBecomesAnError() throws {
        var out = Outbound(type: "result", id: "big")
        out.text = String(repeating: "a", count: Framing.maxOutboundBytes + 1)
        let frame = try Framing.frame(out)
        XCTAssertLessThan(frame.count, 1024)
        let body = try JSONSerialization.jsonObject(with: frame.dropFirst(4)) as? [String: String]
        XCTAssertEqual(body?["code"], "TOO_LARGE")
        XCTAssertEqual(body?["id"], "big")
    }
}
