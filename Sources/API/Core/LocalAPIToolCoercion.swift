import Foundation

extension LocalAPICore {
    // MARK: - Schema-Aware Parameter Coercion

    static func coerceXMLArguments(_ params: [(name: String, value: Substring)], tool: ToolDefinition) -> JSONValue {
        var rawDict: [String: JSONValue] = [:]
        for (name, slice) in params {
            var value = String(slice)
            // Trim at most one leading and one trailing newline (matches Qwen3 Coder reference parser).
            if value.hasPrefix("\n") { value.removeFirst() }
            if value.hasSuffix("\n") { value.removeLast() }
            rawDict[name] = .string(value)
        }
        return coerceObject(rawDict, tool: tool)
    }

    static func coerceObject(_ values: [String: JSONValue], tool: ToolDefinition) -> JSONValue {
        guard let schema = tool.parameters, case .object(let properties) = schema["properties"] else {
            return .object(values)
        }
        let defs: [String: JSONValue]? = if case .object(let d) = schema["$defs"] { d } else { nil }
        return .object(coerceProperties(values, properties: properties, extra: nil, defs: defs, depth: 0))
    }

    /// Maps keys case-insensitively to unique schema property names (exact matches always win) and coerces values.
    private static func coerceProperties(
        _ values: [String: JSONValue], properties: [String: JSONValue],
        extra: [String: JSONValue]?, defs: [String: JSONValue]?, depth: Int
    ) -> [String: JSONValue] {
        var lowerMap: [String: String?] = [:]
        for propKey in properties.keys {
            let low = propKey.lowercased()
            lowerMap[low] = lowerMap.keys.contains(low) ? nil : propKey
        }
        var out: [String: JSONValue] = [:]
        out.reserveCapacity(values.count)
        for (key, value) in values {
            let resolved: String
            if properties[key] != nil {
                resolved = key
            } else if let canonical = lowerMap[key.lowercased()] ?? nil, values[canonical] == nil {
                resolved = canonical
            } else {
                resolved = key
            }
            let propSchema: [String: JSONValue]? = if case .object(let ps) = properties[resolved] { ps } else { extra }
            out[resolved] = coerceValue(value, schema: propSchema, defs: defs, depth: depth)
        }
        return out
    }

    private static func coerceValue(
        _ value: JSONValue,
        schema: [String: JSONValue]?,
        defs: [String: JSONValue]?,
        depth: Int
    ) -> JSONValue {
        guard depth < 32, var schema else { return value }
        if case .string(let ref) = schema["$ref"], ref.hasPrefix("#/$defs/"),
           let def = defs?[String(ref.dropFirst("#/$defs/".count))],
           case .object(let defObj) = def {
            schema = defObj
        }
        guard let types = declaredTypes(in: schema, depth: depth) else { return value }

        var result = value
        if case .string(let text) = value {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if types.contains("null"), ["null", "none", "nil"].contains(trimmed.lowercased()) {
                return .null
            }
            // String guard: preserve raw text when the schema permits "string".
            if types.contains("string") {
                return value
            }
            var nonNull = types.subtracting(["null"])
            if nonNull.contains("number") { nonNull.remove("integer") }
            guard nonNull.count == 1, let target = nonNull.first else { return value }

            switch target {
            case "integer":
                result = parseNumber(trimmed, integerOnly: true) ?? value
            case "number":
                result = parseNumber(trimmed, integerOnly: false) ?? value
            case "boolean":
                switch trimmed.lowercased() {
                case "true", "1", "yes", "on": result = .bool(true)
                case "false", "0", "no", "off": result = .bool(false)
                default: break
                }
            case "object":
                if let data = trimmed.data(using: .utf8),
                   let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                   let jv = JSONValue(any: raw), case .object = jv {
                    result = jv
                }
            case "array":
                if let data = trimmed.data(using: .utf8),
                   let raw = (try? JSONSerialization.jsonObject(with: data)) as? [Any],
                   let jv = JSONValue(any: raw), case .array = jv {
                    result = jv
                }
            default:
                break
            }
        }

        switch result {
        case .object(let obj):
            let properties: [String: JSONValue] = if case .object(let p) = schema["properties"] { p } else { [:] }
            let extra: [String: JSONValue]? = if case .object(let e) = schema["additionalProperties"] { e } else { nil }
            guard !properties.isEmpty || extra != nil else { return result }
            return .object(coerceProperties(obj, properties: properties, extra: extra, defs: defs, depth: depth + 1))
        case .array(let arr):
            guard case .object(let itemsSchema) = schema["items"] else { return result }
            return .array(arr.map { coerceValue($0, schema: itemsSchema, defs: defs, depth: depth + 1) })
        default:
            return result
        }
    }

    private static func declaredTypes(in schema: [String: JSONValue], depth: Int) -> Set<String>? {
        guard depth < 32 else { return nil }
        for unsupported in ["$ref", "$dynamicRef", "not", "if", "then", "else"] where schema[unsupported] != nil {
            return nil
        }
        var result: Set<String>?
        if let rawType = schema["type"] {
            switch rawType {
            case .string(let s):
                result = [s.lowercased()]
            case .array(let arr):
                let names = arr.compactMap { v -> String? in
                    if case .string(let s) = v { return s.lowercased() }
                    return nil
                }
                guard !names.isEmpty, names.count == arr.count else { return nil }
                result = Set(names)
            default:
                return nil
            }
            if result?.contains("number") == true { result?.insert("integer") }
        }
        for key in ["anyOf", "oneOf", "allOf"] {
            guard case .array(let branches) = schema[key], !branches.isEmpty else { continue }
            let branchTypes = branches.compactMap { b -> Set<String>? in
                guard case .object(let obj) = b else { return nil }
                return declaredTypes(in: obj, depth: depth + 1)
            }
            guard branchTypes.count == branches.count else { return nil }
            let combined = branchTypes.dropFirst().reduce(branchTypes[0]) {
                key == "allOf" ? $0.intersection($1) : $0.union($1)
            }
            result = result.map { $0.intersection(combined) } ?? combined
        }
        return result
    }

    private static func parseNumber(_ text: String, integerOnly: Bool) -> JSONValue? {
        if let i = Int(text) { return .int(i) }
        if let u = UInt64(text) { return .uint(u) }
        guard let d = Double(text), d.isFinite else { return nil }
        if let i = decimalInteger(text) { return .int(i) }
        return integerOnly ? nil : .double(d)
    }

    /// Parses exact integral decimals/exponents (e.g. "10.0", "1e2") without floating-point rounding.
    private static func decimalInteger(_ text: String) -> Int? {
        var body = text[...]
        let negative = body.first == "-"
        if body.first == "-" || body.first == "+" { body.removeFirst() }
        let parts = body.split(omittingEmptySubsequences: false) { $0 == "e" || $0 == "E" }
        guard parts.count <= 2 else { return nil }
        let exponent: Int
        if parts.count == 2 {
            guard let parsed = Int(parts[1]) else { return nil }
            exponent = parsed
        } else { exponent = 0 }
        let mantissa = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        guard mantissa.count <= 2 else { return nil }
        let fracCount = mantissa.count == 2 ? mantissa[1].count : 0
        var digits = mantissa.joined()
        guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        digits = String(digits.drop(while: { $0 == "0" }))
        if digits.isEmpty { return 0 }
        let (scale, overflow) = exponent.subtractingReportingOverflow(fracCount)
        guard !overflow else { return nil }
        if scale >= 0 {
            guard scale <= 19, digits.count <= 19 - scale else { return nil }
            digits += String(repeating: "0", count: scale)
        } else {
            guard scale > -digits.count, digits.suffix(-scale).allSatisfy({ $0 == "0" }) else { return nil }
            digits.removeLast(-scale)
        }
        return Int((negative ? "-" : "") + digits)
    }
}
