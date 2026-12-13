import Foundation

/// How both clients read a typed number and show a stored one (`gherkin/ui/vectors/numberInput.json` holds the cases).
public enum NumberInput {
    /// The canonical text `Int(_:)` / `Double(_:)` accept for [text], or nil when it is not a number.  Whitespace is trimmed; a single
    /// comma stands for the point when there is no point; any other character makes it invalid (nothing is stripped).
    public static func normalized(_ text: String, allowDecimal: Bool) -> String? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if allowDecimal, !s.contains("."), s.filter({ $0 == "," }).count == 1 {
            s = s.replacingOccurrences(of: ",", with: ".")
        }
        let bytes = Array(s.utf8)
        func isDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }
        if !allowDecimal {
            return !bytes.isEmpty && bytes.allSatisfy(isDigit) ? s : nil
        }
        let dots = bytes.filter { $0 == 0x2E }.count
        guard dots <= 1, bytes.allSatisfy({ isDigit($0) || $0 == 0x2E }) else { return nil }
        let intPart = bytes.prefix { $0 != 0x2E }
        let fracPart = dots == 1 ? bytes.suffix(from: intPart.count + 1) : []
        if intPart.isEmpty && fracPart.isEmpty { return nil }
        var out = intPart.isEmpty ? "0" : String(decoding: intPart, as: UTF8.self)
        if !fracPart.isEmpty { out += "." + String(decoding: fracPart, as: UTF8.self) }
        return out
    }

    /// [value] as a plain decimal, never in exponent form: "8", "0.0005", "12.5".
    public static func plain(_ value: Double) -> String {
        guard value.isFinite, let d = Decimal(string: String(value)) else { return String(value) }
        return NSDecimalNumber(decimal: d).description(withLocale: Locale(identifier: "en_US_POSIX"))
    }
}
