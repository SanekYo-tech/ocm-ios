/// Resolving entity references, the way cmark does it and the spec's examples show:
/// `&name;` for the 2231 HTML5 names, `&#35;` and `&#X22;` for numeric references.
extension MarkdownEntities {
    /// The longest named reference that is looked up, `;` included.
    private static let maximumNameLength = 32
    /// A named reference has at least this many bytes, so the `;` is searched from here.
    private static let minimumNameLength = 2

    /// The reference that starts at `start`, right after its `&`: what it stands for,
    /// as UTF-8, and how many bytes it occupies, `;` included. `nil` when the bytes are
    /// not a reference at all, which makes them literal text.
    ///
    /// A decimal reference has one to seven digits, a hexadecimal one one to six. Zero,
    /// the surrogates and anything beyond U+10FFFF are the replacement character. A
    /// named reference needs its semicolon: HTML5 also allows `&copy`, the spec does not.
    static func resolve(_ bytes: [UInt8], from start: Int, to end: Int) -> (value: [UInt8], consumed: Int)? {
        let size = end - start
        guard size >= 1 else { return nil }
        if bytes[start] == 0x23 {
            guard size >= 3 else { return nil }
            return numeric(bytes, from: start, to: end)
        }
        return named(bytes, from: start, length: Swift.min(size, maximumNameLength))
    }

    /// The bytes with every reference replaced by what it stands for; `nil` when there
    /// is none to replace, so that the caller can keep the original.
    static func decode(_ bytes: ArraySlice<UInt8>) -> [UInt8]? {
        let array = Array(bytes)
        guard array.contains(0x26) else { return nil }
        var result: [UInt8] = []
        result.reserveCapacity(array.count)
        var index = 0
        var decoded = false
        while index < array.count {
            if array[index] == 0x26, let (value, consumed) = resolve(array, from: index + 1, to: array.count) {
                result += value
                index += consumed + 1
                decoded = true
            } else {
                result.append(array[index])
                index += 1
            }
        }
        return decoded ? result : nil
    }

    /// `&#1234;` or `&#x4d2;`, with the digits read as cmark reads them: all of them
    /// are consumed and the value saturates, so that a run of digits can never overflow.
    private static func numeric(_ bytes: [UInt8], from start: Int, to end: Int) -> (value: [UInt8], consumed: Int)? {
        var codePoint: UInt32 = 0
        var digits = 0
        var maximumDigits = 7
        var index = start + 1
        let hexadecimal = bytes[index] == 0x78 || bytes[index] == 0x58
        let decimal = MarkdownBytes.isDigit(bytes[index])
        if hexadecimal {
            index += 1
            while index < end, let digit = hexDigit(bytes[index]) {
                codePoint = Swift.min(codePoint * 16 + digit, 0x110000)
                index += 1
            }
            digits = index - start - 2
            maximumDigits = 6
        } else if decimal {
            while index < end, MarkdownBytes.isDigit(bytes[index]) {
                codePoint = Swift.min(codePoint * 10 + UInt32(bytes[index] - 0x30), 0x110000)
                index += 1
            }
            digits = index - start - 1
        }
        guard digits >= 1, digits <= maximumDigits, index < end, bytes[index] == 0x3B else { return nil }
        if codePoint == 0 || (0xD800...0xDFFF).contains(codePoint) || codePoint >= 0x110000 {
            codePoint = 0xFFFD
        }
        var value: [UInt8] = []
        value.reserveCapacity(4)
        encode(codePoint, into: &value)
        return (value, index + 1 - start)
    }

    /// `name;`, of at most `length` bytes from `start`. A space ends the search, as
    /// does a `;` that closes no known name.
    private static func named(_ bytes: [UInt8], from start: Int, length: Int) -> (value: [UInt8], consumed: Int)? {
        var index = start + minimumNameLength
        let limit = start + length
        while index < limit {
            let byte = bytes[index]
            if byte == 0x20 { return nil }
            if byte == 0x3B {
                // the name is spelled with its `;`, as the table holds it
                guard let (first, second) = named(bytes[start...index]) else { return nil }
                var value: [UInt8] = []
                value.reserveCapacity(8)
                encode(first, into: &value)
                if second != 0 { encode(second, into: &value) }
                return (value, index + 1 - start)
            }
            index += 1
        }
        return nil
    }

    /// The code points of a name with its `;`, found by a binary search over the table.
    private static func named(_ name: ArraySlice<UInt8>) -> (UInt32, UInt32)? {
        let key = String(decoding: name, as: UTF8.self)
        var low = 0
        var high = names.count - 1
        while low <= high {
            let middle = (low + high) / 2
            let candidate = names[middle]
            if candidate == key {
                return (codePoints[middle * 2], codePoints[middle * 2 + 1])
            }
            if key < candidate {
                high = middle - 1
            } else {
                low = middle + 1
            }
        }
        return nil
    }

    private static func hexDigit(_ byte: UInt8) -> UInt32? {
        switch byte {
        case 0x30...0x39: UInt32(byte - 0x30)
        case 0x41...0x46: UInt32(byte - 0x37)
        case 0x61...0x66: UInt32(byte - 0x57)
        default: nil
        }
    }

    /// UTF-8 encodes a code point the way the spec's reference implementation does;
    /// one that cannot be encoded becomes the replacement character.
    static func encode(_ codePoint: UInt32, into bytes: inout [UInt8]) {
        switch codePoint {
        case 0..<0x80:
            bytes.append(UInt8(codePoint))
        case 0x80..<0x800:
            bytes.append(UInt8(0xC0 + (codePoint >> 6)))
            bytes.append(UInt8(0x80 + (codePoint & 0x3F)))
        case 0x800..<0x10000:
            bytes.append(UInt8(0xE0 + (codePoint >> 12)))
            bytes.append(UInt8(0x80 + ((codePoint >> 6) & 0x3F)))
            bytes.append(UInt8(0x80 + (codePoint & 0x3F)))
        case 0x10000..<0x110000:
            bytes.append(UInt8(0xF0 + (codePoint >> 18)))
            bytes.append(UInt8(0x80 + ((codePoint >> 12) & 0x3F)))
            bytes.append(UInt8(0x80 + ((codePoint >> 6) & 0x3F)))
            bytes.append(UInt8(0x80 + (codePoint & 0x3F)))
        default:
            bytes.append(contentsOf: [0xEF, 0xBF, 0xBD])
        }
    }
}
