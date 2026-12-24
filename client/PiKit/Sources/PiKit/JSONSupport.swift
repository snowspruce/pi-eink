import Foundation

/// Decodes `T` when possible and keeps going when an array element is malformed.
internal struct Lossy<T: Decodable>: Decodable {
    let value: T?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        value = try? container.decode(T.self)
    }
}

/// An int that accepts JSON numbers and numeric strings.
internal struct LenientInt: Decodable {
    let value: Int

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let int = try? container.decode(Int.self) {
            value = int
        } else if let double = try? container.decode(Double.self), double.isFinite {
            value = Int(double)
        } else if let raw = try? container.decode(String.self) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let int = Int(trimmed) {
                value = int
            } else if let double = Double(trimmed), double.isFinite {
                value = Int(double)
            } else {
                throw DecodingError.typeMismatch(
                    Int.self,
                    DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Not an int or numeric string")
                )
            }
        } else if let bool = try? container.decode(Bool.self) {
            value = bool ? 1 : 0
        } else {
            throw DecodingError.typeMismatch(
                Int.self,
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Not an int")
            )
        }
    }
}

/// A string that accepts JSON strings and scalar numbers/bools.
internal struct LenientString: Decodable {
    let value: String

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let string = try? container.decode(String.self) {
            value = string
        } else if let int = try? container.decode(Int.self) {
            value = String(int)
        } else if let double = try? container.decode(Double.self) {
            value = String(double)
        } else if let bool = try? container.decode(Bool.self) {
            value = bool ? "true" : "false"
        } else {
            throw DecodingError.typeMismatch(
                String.self,
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Not a string or scalar")
            )
        }
    }
}

/// Extra key names accepted by tolerant decoders when the server or bridge uses an alias.
internal enum AliasKey: String, CodingKey {
    case accounting
    case active
    case args
    case blocked
    case content
    case costUsd
    case description
    case deviceId
    case durationMs
    case error
    case id
    case insert
    case label
    case mimeType
    case name
    case runId
    case token
    case usage
    case workflowName
}

/// Arbitrary JSON value used for `tool_call.arguments`, which is usually a JSON-encoded
/// string but occasionally arrives as an object.
internal enum JSONValue: Decodable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case null
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let number = try? container.decode(Double.self) {
            self = .number(number)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let array = try? container.decode([JSONValue].self) {
            self = .array(array)
        } else if let object = try? container.decode([String: JSONValue].self) {
            self = .object(object)
        } else {
            throw DecodingError.typeMismatch(
                JSONValue.self,
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Unsupported JSON value")
            )
        }
    }

    var compactJSON: String {
        switch self {
        case .null:
            return "null"
        case .bool(let value):
            return value ? "true" : "false"
        case .number(let value):
            if value.isFinite, value == value.rounded(), abs(value) < 1e15 {
                return String(Int(value))
            }
            return String(value)
        case .string(let value):
            return Self.escape(value)
        case .array(let values):
            return "[" + values.map(\.compactJSON).joined(separator: ",") + "]"
        case .object(let values):
            let pairs = values.keys.sorted().map { key in
                Self.escape(key) + ":" + (values[key]?.compactJSON ?? "null")
            }
            return "{" + pairs.joined(separator: ",") + "}"
        }
    }

    private static func escape(_ string: String) -> String {
        var output = "\""
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"":
                output += "\\\""
            case "\\":
                output += "\\\\"
            case "\n":
                output += "\\n"
            case "\r":
                output += "\\r"
            case "\t":
                output += "\\t"
            default:
                if scalar.value < 0x20 {
                    output += String(format: "\\u%04x", scalar.value)
                } else {
                    output.unicodeScalars.append(scalar)
                }
            }
        }
        return output + "\""
    }
}

extension KeyedDecodingContainer {
    internal func hasValue(_ key: Key) -> Bool {
        contains(key) && (try? decodeNil(forKey: key)) != true
    }

    internal func string(_ key: Key, default defaultValue: String = "") -> String {
        if let value = try? decode(String.self, forKey: key) { return value }
        if let value = try? decode(Int.self, forKey: key) { return String(value) }
        if let value = try? decode(Double.self, forKey: key) { return String(value) }
        if let value = try? decode(Bool.self, forKey: key) { return value ? "true" : "false" }
        return defaultValue
    }

    internal func optionalString(_ key: Key) -> String? {
        guard hasValue(key) else { return nil }
        if let value = try? decode(String.self, forKey: key) { return value }
        if let value = try? decode(Int.self, forKey: key) { return String(value) }
        if let value = try? decode(Double.self, forKey: key) { return String(value) }
        if let value = try? decode(Bool.self, forKey: key) { return value ? "true" : "false" }
        return nil
    }

    internal func int(_ key: Key, default defaultValue: Int = 0) -> Int {
        if let value = try? decode(Int.self, forKey: key) { return value }
        if let value = try? decode(Double.self, forKey: key), value.isFinite { return Int(value) }
        if let raw = try? decode(String.self, forKey: key) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = Int(trimmed) { return value }
            if let value = Double(trimmed), value.isFinite { return Int(value) }
        }
        if let value = try? decode(Bool.self, forKey: key) { return value ? 1 : 0 }
        return defaultValue
    }

    internal func optionalInt(_ key: Key) -> Int? {
        guard hasValue(key) else { return nil }
        if let value = try? decode(Int.self, forKey: key) { return value }
        if let value = try? decode(Double.self, forKey: key), value.isFinite { return Int(value) }
        if let raw = try? decode(String.self, forKey: key) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = Int(trimmed) { return value }
            if let value = Double(trimmed), value.isFinite { return Int(value) }
        }
        return nil
    }

    internal func double(_ key: Key, default defaultValue: Double = 0) -> Double {
        if let value = try? decode(Double.self, forKey: key) { return value }
        if let value = try? decode(Int.self, forKey: key) { return Double(value) }
        if let raw = try? decode(String.self, forKey: key) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = Double(trimmed) { return value }
        }
        if let value = try? decode(Bool.self, forKey: key) { return value ? 1 : 0 }
        return defaultValue
    }

    internal func optionalDouble(_ key: Key) -> Double? {
        guard hasValue(key) else { return nil }
        if let value = try? decode(Double.self, forKey: key) { return value }
        if let value = try? decode(Int.self, forKey: key) { return Double(value) }
        if let raw = try? decode(String.self, forKey: key) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = Double(trimmed) { return value }
        }
        return nil
    }

    internal func bool(_ key: Key, default defaultValue: Bool = false) -> Bool {
        if let value = try? decode(Bool.self, forKey: key) { return value }
        if let value = try? decode(Int.self, forKey: key) { return value != 0 }
        if let value = try? decode(Double.self, forKey: key) { return value != 0 }
        if let raw = try? decode(String.self, forKey: key) {
            switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes", "on":
                return true
            case "false", "0", "no", "off", "":
                return false
            default:
                break
            }
        }
        return defaultValue
    }

    internal func optionalBool(_ key: Key) -> Bool? {
        guard hasValue(key) else { return nil }
        if let value = try? decode(Bool.self, forKey: key) { return value }
        if let value = try? decode(Int.self, forKey: key) { return value != 0 }
        if let value = try? decode(Double.self, forKey: key) { return value != 0 }
        if let raw = try? decode(String.self, forKey: key) {
            switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes", "on":
                return true
            case "false", "0", "no", "off":
                return false
            default:
                break
            }
        }
        return nil
    }

    internal func lossyArray<T: Decodable>(_ type: T.Type, forKey key: Key) -> [T] {
        guard let wrapped = try? decode([Lossy<T>].self, forKey: key) else { return [] }
        return wrapped.compactMap(\.value)
    }

    internal func intArray(_ key: Key) -> [Int] {
        guard let wrapped = try? decode([Lossy<LenientInt>].self, forKey: key) else { return [] }
        return wrapped.compactMap { $0.value?.value }
    }

    internal func stringArray(_ key: Key) -> [String] {
        guard let wrapped = try? decode([Lossy<LenientString>].self, forKey: key) else { return [] }
        return wrapped.compactMap { $0.value?.value }
    }
}

internal enum PiPaths {
    internal static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base.appendingPathComponent("pi-native", isDirectory: true)
    }
}
