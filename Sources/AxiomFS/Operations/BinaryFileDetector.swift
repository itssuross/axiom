import Foundation

public enum BinaryFileDetector: Sendable {
    public static func isBinaryData(_ data: Data, sampleByteLimit: Int = 8_192) -> Bool {
        let sample = data.prefix(max(0, sampleByteLimit))
        guard !sample.isEmpty else { return false }
        if sample.contains(0) { return true }

        if sample.count < data.count {
            return String(bytes: trimmingIncompleteScalar(in: sample), encoding: .utf8) == nil
        }
        return String(bytes: sample, encoding: .utf8) == nil
    }

    public static func isBinaryFile(at url: URL, sampleByteLimit: Int = 8_192) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let limit = max(0, sampleByteLimit)
        guard limit > 0 else { return false }
        // One extra byte distinguishes a sample boundary from a truncated scalar at EOF.
        let prefix = try handle.read(upToCount: limit == Int.max ? limit : limit + 1) ?? Data()
        return isBinaryData(prefix, sampleByteLimit: limit)
    }

    private static func trimmingIncompleteScalar(in sample: Data) -> Data {
        guard let start = sample.suffix(3).lastIndex(where: { $0 & 0xC0 != 0x80 }) else {
            return sample
        }

        let lead = sample[start]
        let length: Int
        switch lead {
        case 0xC2...0xDF: length = 2
        case 0xE0...0xEF: length = 3
        case 0xF0...0xF4: length = 4
        default: return sample
        }

        let available = sample.endIndex - start
        guard available < length else { return sample }
        if available > 1 {
            let second = sample[start + 1]
            switch lead {
            case 0xE0 where second < 0xA0,
                 0xED where second > 0x9F,
                 0xF0 where second < 0x90,
                 0xF4 where second > 0x8F:
                return sample
            default:
                break
            }
        }
        return sample.prefix(start - sample.startIndex)
    }
}
