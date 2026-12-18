import Foundation

/// A JSON value shared by command schemas, CLI arguments and the planner.
public enum ToolArgument: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([ToolArgument])
    case object([String: ToolArgument])
}

extension ToolArgument {
    public var boolValue: Bool? {
        guard case .bool(let value) = self else { return nil }
        return value
    }

    public var intValue: Int? {
        guard case .int(let value) = self else { return nil }
        return value
    }

    public var doubleValue: Double? {
        guard case .double(let value) = self else { return nil }
        return value
    }

    public var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }

    public var arrayValue: [ToolArgument]? {
        guard case .array(let value) = self else { return nil }
        return value
    }

    public var objectValue: [String: ToolArgument]? {
        guard case .object(let value) = self else { return nil }
        return value
    }
}

extension ToolArgument: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral,
    ExpressibleByDictionaryLiteral
{
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .int(value) }
    public init(floatLiteral value: Double) { self = .double(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }

    public init(arrayLiteral elements: ToolArgument...) { self = .array(elements) }

    public init(dictionaryLiteral elements: (String, ToolArgument)...) {
        self = .object(Dictionary(uniqueKeysWithValues: elements))
    }
}
