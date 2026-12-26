import Foundation

public enum FrameError: Error, Equatable {
    case tooLarge(Int)
    case truncated
}

public enum Framing {
    /// Audio arrives in chunks of about 1.3 MB of base64; anything far above that is not ours.
    public static let maxInboundBytes = 8 << 20
    /// Chrome closes the port when a host message exceeds 1 MB.
    public static let maxOutboundBytes = 1 << 20

    /// Chrome's wire format: 32-bit length in native byte order, then UTF-8 JSON.
    public static func frame(_ message: Outbound) throws -> Data {
        let encoder = JSONEncoder()
        var body = try encoder.encode(message)
        if body.count > maxOutboundBytes {
            body = try encoder.encode(
                Outbound.error(.tooLarge, "Response exceeds the native messaging limit", id: message.id))
        }
        var length = UInt32(body.count)
        var data = Data(bytes: &length, count: 4)
        data.append(body)
        return data
    }
}

public struct FrameReader {
    private let fileDescriptor: Int32

    public init(fileDescriptor: Int32) {
        self.fileDescriptor = fileDescriptor
    }

    /// Returns nil at a clean end of stream (the browser closed the port).
    public func next() throws -> Data? {
        guard let header = readUpTo(4) else { return nil }
        guard header.count == 4 else { throw FrameError.truncated }
        let length = Int(header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        guard length <= Framing.maxInboundBytes else { throw FrameError.tooLarge(length) }
        guard length > 0 else { return Data() }
        guard let body = readUpTo(length), body.count == length else { throw FrameError.truncated }
        return body
    }

    private func readUpTo(_ count: Int) -> Data? {
        var buffer = [UInt8](repeating: 0, count: count)
        var filled = 0
        while filled < count {
            let received = buffer.withUnsafeMutableBytes {
                read(fileDescriptor, $0.baseAddress! + filled, count - filled)
            }
            if received > 0 {
                filled += received
            } else if received < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }
        return filled == 0 ? nil : Data(buffer[0..<filled])
    }
}

public final class FrameWriter: @unchecked Sendable {
    private let fileDescriptor: Int32
    private let lock = NSLock()

    public init(fileDescriptor: Int32) {
        self.fileDescriptor = fileDescriptor
    }

    public func send(_ message: Outbound) {
        guard let data = try? Framing.frame(message) else { return }
        lock.lock()
        defer { lock.unlock() }
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = write(fileDescriptor, raw.baseAddress! + offset, raw.count - offset)
                if written > 0 {
                    offset += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    return
                }
            }
        }
    }
}
