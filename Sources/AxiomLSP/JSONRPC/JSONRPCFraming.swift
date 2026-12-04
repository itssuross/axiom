import Foundation

public enum JSONRPCFramingError: Error, Sendable, Equatable {
    case invalidHeader
    case missingContentLength
    case invalidContentLength
    case invalidUTF8
}

public struct JSONRPCFramer: Sendable {
    public static func encode(_ message: JSONRPCMessage) throws -> Data {
        let encoder = JSONEncoder()
        let payload = try encoder.encode(message)
        // LSP Content-Length is the payload's UTF-8 byte count, not Swift Character count.
        let header = "Content-Length: \(payload.count)\r\n\r\n"
        var frame = Data(header.utf8)
        frame.append(payload)
        return frame
    }

    public static func decode(_ payload: Data) throws -> JSONRPCMessage {
        let decoder = JSONDecoder()
        return try decoder.decode(JSONRPCMessage.self, from: payload)
    }
}

public struct JSONRPCStreamBuffer: Sendable {
    private static let headerTerminator = Data([0x0D, 0x0A, 0x0D, 0x0A])

    private var buffer = Data()

    public init() {}

    public var bufferedByteCount: Int {
        buffer.count
    }

    public mutating func append(_ chunk: Data) {
        buffer.append(chunk)
    }

    public mutating func nextMessage() throws -> JSONRPCMessage? {
        guard let terminatorRange = buffer.range(of: Self.headerTerminator) else {
            return nil
        }

        let headerSlice = buffer[buffer.startIndex..<terminatorRange.lowerBound]
        guard let headerString = String(data: Data(headerSlice), encoding: .utf8) else {
            consumeThrough(terminatorRange.upperBound)
            throw JSONRPCFramingError.invalidUTF8
        }

        let contentLength: Int
        do {
            contentLength = try parseContentLength(from: headerString)
        } catch {
            consumeThrough(terminatorRange.upperBound)
            throw error
        }

        let bodyStart = terminatorRange.upperBound
        let availableBytes = buffer.distance(from: bodyStart, to: buffer.endIndex)
        guard availableBytes >= contentLength else {
            return nil
        }

        let bodyEnd = buffer.index(bodyStart, offsetBy: contentLength)
        let payload = Data(buffer[bodyStart..<bodyEnd])
        consumeThrough(bodyEnd)

        return try JSONRPCFramer.decode(payload)
    }

    private mutating func consumeThrough(_ endIndex: Data.Index) {
        if endIndex >= buffer.endIndex {
            buffer = Data()
        } else {
            buffer = Data(buffer[endIndex...])
        }
    }

    private func parseContentLength(from headerString: String) throws -> Int {
        guard !headerString.isEmpty else {
            throw JSONRPCFramingError.missingContentLength
        }

        var contentLength: Int?
        for line in headerString.components(separatedBy: "\r\n") {
            guard let colonIndex = line.firstIndex(of: ":") else {
                throw JSONRPCFramingError.invalidHeader
            }

            let name = line[..<colonIndex].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colonIndex)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else {
                throw JSONRPCFramingError.invalidHeader
            }

            if name.lowercased() == "content-length" {
                guard let parsed = Int(value), parsed >= 0 else {
                    throw JSONRPCFramingError.invalidContentLength
                }
                contentLength = parsed
            }
        }

        guard let contentLength else {
            throw JSONRPCFramingError.missingContentLength
        }
        return contentLength
    }
}
