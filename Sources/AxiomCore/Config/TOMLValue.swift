public enum TOMLValue: Sendable, Equatable {
    case string(String)
    case integer(Int64)
    case float(Double)
    case boolean(Bool)
    case array([TOMLValue])
    case table([String: TOMLValue])

    public var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }

    public var intValue: Int64? {
        guard case .integer(let value) = self else { return nil }
        return value
    }

    public var doubleValue: Double? {
        guard case .float(let value) = self else { return nil }
        return value
    }

    public var boolValue: Bool? {
        guard case .boolean(let value) = self else { return nil }
        return value
    }

    public var arrayValue: [TOMLValue]? {
        guard case .array(let value) = self else { return nil }
        return value
    }

    public var tableValue: [String: TOMLValue]? {
        guard case .table(let value) = self else { return nil }
        return value
    }

    public subscript(_ key: String) -> TOMLValue? {
        guard case .table(let dict) = self else { return nil }
        return dict[key]
    }
}

public struct TOMLParseError: Error, Sendable, Equatable, CustomStringConvertible {
    public let line: Int
    public let message: String

    public init(line: Int, message: String) {
        self.line = line
        self.message = message
    }

    public var description: String {
        "TOML parse error at line \(line): \(message)"
    }
}
