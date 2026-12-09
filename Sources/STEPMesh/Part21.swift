import Foundation

/// One parameter of a STEP record, as ISO 10303-21 writes it.
enum Parameter: Sendable {
    case integer(Int)
    case real(Double)
    case string(String)
    /// `.T.`, `.F.`, `.MILLI.` and the like, without the dots.
    case enumeration(String)
    /// `#12`
    case reference(Int)
    case list([Parameter])
    /// A value with its type named, such as `LENGTH_MEASURE(1.)`.
    case typed(String, [Parameter])
    /// `$`
    case unset
    /// `*`
    case derived
    case binary(String)

    var number: Double? {
        switch self {
        case .real(let value): value
        case .integer(let value): Double(value)
        case .typed(_, let inner): inner.first?.number
        default: nil
        }
    }
}

/// A record: an entity name and its parameters.
struct Record: Sendable {
    var name: String
    var parameters: [Parameter]

    subscript(index: Int) -> Parameter {
        index < parameters.count ? parameters[index] : .unset
    }

    func reference(_ index: Int) -> Int? {
        if case .reference(let id) = self[index] { return id }
        return nil
    }

    func number(_ index: Int) -> Double? { self[index].number }

    func integer(_ index: Int) -> Int? {
        switch self[index] {
        case .integer(let value): value
        case .real(let value): value.isFinite && abs(value) < 1e15 ? Int(value) : nil
        default: nil
        }
    }

    /// Whole numbers in a list; nil if any is missing, not whole or out of range.
    func integers(_ index: Int) -> [Int]? {
        var out: [Int] = []
        for item in list(index) {
            switch item {
            case .integer(let value): out.append(value)
            case .real(let value) where value.isFinite && abs(value) < 1e15 && value.rounded() == value: out.append(Int(value))
            default: return nil
            }
        }
        return out
    }

    func list(_ index: Int) -> [Parameter] {
        if case .list(let items) = self[index] { return items }
        return []
    }

    func references(_ index: Int) -> [Int] {
        list(index).compactMap { if case .reference(let id) = $0 { id } else { nil } }
    }

    func numbers(_ index: Int) -> [Double] { list(index).compactMap(\.number) }

    /// `.T.` is true, `.F.` false; anything else gives the fallback.
    func bool(_ index: Int, otherwise fallback: Bool = true) -> Bool {
        if case .enumeration(let value) = self[index] {
            if value == "T" { return true }
            if value == "F" { return false }
        }
        return fallback
    }

    func enumeration(_ index: Int) -> String? {
        if case .enumeration(let value) = self[index] { return value }
        return nil
    }
}

/// An entity instance: one record, or several for a complex instance such as
/// `(BOUNDED_CURVE() B_SPLINE_CURVE(...) ...)`.
struct Instance: Sendable {
    var records: [Record]
    var isComplex: Bool

    /// The name of a simple instance; complex instances answer with their first record's name.
    var name: String { records.first?.name ?? "" }

    func record(_ name: String) -> Record? { records.first { $0.name == name } }

    func has(_ name: String) -> Bool { records.contains { $0.name == name } }
}

/// The parsed exchange structure of a STEP file.
struct Part21File: Sendable {
    var instances: [Int: Instance] = [:]
    var header: [String: Record] = [:]

    subscript(id: Int?) -> Instance? {
        guard let id else { return nil }
        return instances[id]
    }

    /// The simple record of an instance, or the named record of a complex one.
    func record(_ id: Int?, _ name: String? = nil) -> Record? {
        guard let instance = self[id] else { return nil }
        if let name { return instance.record(name) }
        return instance.isComplex ? nil : instance.records.first
    }
}

enum Part21Error: Error, Equatable {
    case notAStepFile
    case syntax(offset: Int)
}

/// Reads the clear-text encoding of ISO 10303-21 (STEP physical files).
struct Part21Parser {
    private let bytes: [UInt8]
    private var index = 0
    /// How deeply lists may nest; deeper input is refused rather than overflowing the stack.
    private var depth = 0
    private static let maximumDepth = 200

    static func parse(_ data: Data) throws -> Part21File {
        var parser = Part21Parser(bytes: [UInt8](data))
        return try parser.parseFile()
    }

    private init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    private mutating func parseFile() throws -> Part21File {
        skipSpace()
        guard startsWith("ISO-10303-21") else { throw Part21Error.notAStepFile }
        var file = Part21File()
        file.instances.reserveCapacity(bytes.count / 60)
        while true {
            skipSpace()
            guard index < bytes.count else { break }
            let byte = bytes[index]
            if byte == UInt8(ascii: "#") {
                index += 1
                let id = readDigits()
                skipSpace()
                try expect(UInt8(ascii: "="))
                skipSpace()
                let instance: Instance
                if peek() == UInt8(ascii: "(") {
                    index += 1
                    var records: [Record] = []
                    while true {
                        skipSpace()
                        if peek() == UInt8(ascii: ")") { index += 1; break }
                        guard index < bytes.count else { throw Part21Error.syntax(offset: index) }
                        records.append(try readRecord())
                    }
                    instance = Instance(records: records, isComplex: true)
                } else {
                    instance = Instance(records: [try readRecord()], isComplex: false)
                }
                skipSpace()
                try expect(UInt8(ascii: ";"))
                file.instances[id] = instance
            } else if isKeywordStart(byte) {
                let keyword = readKeyword()
                skipSpace()
                if peek() == UInt8(ascii: "(") {
                    let parameters = try readList()
                    file.header[keyword] = Record(name: keyword, parameters: parameters)
                }
                skipSpace()
                if peek() == UInt8(ascii: ";") { index += 1 }
                if keyword == "END-ISO-10303-21" { break }
            } else {
                throw Part21Error.syntax(offset: index)
            }
        }
        return file
    }

    // MARK: Pieces

    private mutating func readRecord() throws -> Record {
        guard index < bytes.count, isKeywordStart(bytes[index]) else { throw Part21Error.syntax(offset: index) }
        let name = readKeyword()
        skipSpace()
        let parameters = peek() == UInt8(ascii: "(") ? try readList() : []
        return Record(name: name, parameters: parameters)
    }

    /// Reads `( a, b, ... )` starting at the opening bracket.
    private mutating func readList() throws -> [Parameter] {
        depth += 1
        defer { depth -= 1 }
        guard depth <= Part21Parser.maximumDepth else { throw Part21Error.syntax(offset: index) }
        try expect(UInt8(ascii: "("))
        var items: [Parameter] = []
        skipSpace()
        if peek() == UInt8(ascii: ")") {
            index += 1
            return items
        }
        while true {
            skipSpace()
            items.append(try readParameter())
            skipSpace()
            guard index < bytes.count else { throw Part21Error.syntax(offset: index) }
            let byte = bytes[index]
            index += 1
            if byte == UInt8(ascii: ",") { continue }
            if byte == UInt8(ascii: ")") { break }
            throw Part21Error.syntax(offset: index - 1)
        }
        return items
    }

    private mutating func readParameter() throws -> Parameter {
        guard index < bytes.count else { throw Part21Error.syntax(offset: index) }
        let byte = bytes[index]
        switch byte {
        case UInt8(ascii: "#"):
            index += 1
            return .reference(readDigits())
        case UInt8(ascii: "$"):
            index += 1
            return .unset
        case UInt8(ascii: "*"):
            index += 1
            return .derived
        case UInt8(ascii: "'"):
            return .string(try readString())
        case UInt8(ascii: "\""):
            index += 1
            let start = index
            while index < bytes.count, bytes[index] != UInt8(ascii: "\"") { index += 1 }
            let text = String(decoding: bytes[start..<min(index, bytes.count)], as: UTF8.self)
            index += 1
            return .binary(text)
        case UInt8(ascii: "("):
            return .list(try readList())
        case UInt8(ascii: "."):
            if index + 1 < bytes.count, isKeywordStart(bytes[index + 1]) {
                index += 1
                let start = index
                while index < bytes.count, bytes[index] != UInt8(ascii: ".") { index += 1 }
                let text = String(decoding: bytes[start..<min(index, bytes.count)], as: UTF8.self)
                index += 1
                return .enumeration(text)
            }
            return try readNumber()
        default:
            if isKeywordStart(byte) {
                let name = readKeyword()
                skipSpace()
                return .typed(name, try readList())
            }
            return try readNumber()
        }
    }

    private mutating func readNumber() throws -> Parameter {
        let start = index
        var isReal = false
        while index < bytes.count {
            let byte = bytes[index]
            if (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")) || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "+") {
                index += 1
            } else if byte == UInt8(ascii: ".") || byte == UInt8(ascii: "E") || byte == UInt8(ascii: "e") {
                isReal = true
                index += 1
            } else {
                break
            }
        }
        guard index > start else { throw Part21Error.syntax(offset: start) }
        let value: Double? = bytes.withUnsafeBufferPointer { buffer in
            parseDouble(UnsafeBufferPointer(rebasing: buffer[start..<index]))
        }
        guard let value else { throw Part21Error.syntax(offset: start) }
        if !isReal, abs(value) < 9e15 { return .integer(Int(value)) }
        return .real(value)
    }

    /// Reads a quoted string; `''` stands for one quote. Encodings like `\X2\` stay as they are.
    private mutating func readString() throws -> String {
        index += 1
        var out: [UInt8] = []
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            if byte == UInt8(ascii: "'") {
                if index < bytes.count, bytes[index] == UInt8(ascii: "'") {
                    out.append(byte)
                    index += 1
                    continue
                }
                return String(decoding: out, as: UTF8.self)
            }
            out.append(byte)
        }
        throw Part21Error.syntax(offset: index)
    }

    private mutating func readDigits() -> Int {
        var value = 0
        while index < bytes.count, bytes[index] >= UInt8(ascii: "0"), bytes[index] <= UInt8(ascii: "9") {
            value = value &* 10 &+ Int(bytes[index] - UInt8(ascii: "0"))
            index += 1
        }
        return value
    }

    private mutating func readKeyword() -> String {
        let start = index
        while index < bytes.count {
            let byte = bytes[index]
            if isKeywordStart(byte) || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")) || byte == UInt8(ascii: "-") {
                index += 1
            } else {
                break
            }
        }
        return String(decoding: bytes[start..<index], as: UTF8.self).uppercased()
    }

    private func isKeywordStart(_ byte: UInt8) -> Bool {
        (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z")) || (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
            || byte == UInt8(ascii: "_") || byte == UInt8(ascii: "!")
    }

    private func peek() -> UInt8? { index < bytes.count ? bytes[index] : nil }

    private func startsWith(_ text: String) -> Bool {
        let utf8 = Array(text.utf8)
        guard index + utf8.count <= bytes.count else { return false }
        return Array(bytes[index..<index + utf8.count]) == utf8
    }

    private mutating func expect(_ byte: UInt8) throws {
        guard index < bytes.count, bytes[index] == byte else { throw Part21Error.syntax(offset: index) }
        index += 1
    }

    /// Skips white space and `/* comments */`.
    private mutating func skipSpace() {
        while index < bytes.count {
            let byte = bytes[index]
            if byte == 32 || byte == 9 || byte == 10 || byte == 13 {
                index += 1
            } else if byte == UInt8(ascii: "/"), index + 1 < bytes.count, bytes[index + 1] == UInt8(ascii: "*") {
                index += 2
                while index + 1 < bytes.count, !(bytes[index] == UInt8(ascii: "*") && bytes[index + 1] == UInt8(ascii: "/")) {
                    index += 1
                }
                index = min(index + 2, bytes.count)
            } else {
                break
            }
        }
    }
}

/// Parses a decimal number such as `-1.5E-03` or `2.` without allocating.
private func parseDouble(_ buffer: UnsafeBufferPointer<UInt8>) -> Double? {
    var i = 0
    let n = buffer.count
    var negative = false
    if i < n, buffer[i] == UInt8(ascii: "-") || buffer[i] == UInt8(ascii: "+") {
        negative = buffer[i] == UInt8(ascii: "-")
        i += 1
    }
    var mantissa: UInt64 = 0
    var exponent = 0
    var digits = 0
    var sawDigit = false
    while i < n, buffer[i] >= 48, buffer[i] <= 57 {
        sawDigit = true
        if digits < 18 {
            mantissa = mantissa * 10 + UInt64(buffer[i] - 48)
            if mantissa != 0 { digits += 1 }
        } else {
            exponent += 1
        }
        i += 1
    }
    if i < n, buffer[i] == UInt8(ascii: ".") {
        i += 1
        while i < n, buffer[i] >= 48, buffer[i] <= 57 {
            sawDigit = true
            if digits < 18 {
                mantissa = mantissa * 10 + UInt64(buffer[i] - 48)
                if mantissa != 0 { digits += 1 }
                exponent -= 1
            }
            i += 1
        }
    }
    guard sawDigit else { return nil }
    if i < n, buffer[i] == UInt8(ascii: "E") || buffer[i] == UInt8(ascii: "e") {
        i += 1
        var expNegative = false
        if i < n, buffer[i] == UInt8(ascii: "-") || buffer[i] == UInt8(ascii: "+") {
            expNegative = buffer[i] == UInt8(ascii: "-")
            i += 1
        }
        var value = 0
        while i < n, buffer[i] >= 48, buffer[i] <= 57 {
            value = min(value * 10 + Int(buffer[i] - 48), 10_000)
            i += 1
        }
        exponent += expNegative ? -value : value
    }
    guard i == n else { return nil }
    var result = Double(mantissa)
    if exponent != 0 {
        // Exact powers of ten up to 1e22; beyond that pow is good enough for geometry.
        if exponent > 0, exponent <= 22 {
            result *= exactPowers[exponent]
        } else if exponent < 0, exponent >= -22 {
            result /= exactPowers[-exponent]
        } else {
            result *= pow(10, Double(exponent))
        }
    }
    return negative ? -result : result
}

private let exactPowers: [Double] = (0...22).map { pow(10, Double($0)) }
