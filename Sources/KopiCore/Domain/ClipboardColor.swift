import Foundation

/// An explicitly formatted color value. Bare numbers and fragments of prose are
/// deliberately left as text, so ordinary clipboard content is never reclassified.
public struct ClipboardColor: Sendable, Hashable {
    public let red: Int
    public let green: Int
    public let blue: Int
    public let alpha: Double

    public static func parse(_ input: String) -> ClipboardColor? {
        guard input.utf8.count <= 80 else { return nil }
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        // Copied from a style sheet along with the end of its line.
        if text.hasSuffix(";") { text.removeLast() }
        return text.hasPrefix("#") ? hexadecimal(text.dropFirst()) : function(text.lowercased())
    }

    // MARK: - #RRGGBB

    private static func hexadecimal(_ digits: Substring) -> ClipboardColor? {
        guard [3, 4, 6, 8].contains(digits.count), digits.utf8.count == digits.count, digits.allSatisfy(\.isHexDigit), !isTag(digits) else { return nil }
        let expanded = digits.count <= 4 ? digits.map { "\($0)\($0)" } : stride(from: 0, to: digits.count, by: 2).map { String(digits.dropFirst($0).prefix(2)) }
        let bytes = expanded.compactMap { Int($0, radix: 16) }
        guard bytes.count == expanded.count else { return nil }
        return ClipboardColor(red: bytes[0], green: bytes[1], blue: bytes[2], alpha: bytes.count == 4 ? Double(bytes[3]) / 255 : 1)
    }

    /// `#123` and `#4821` are numbers of issues, unless all their digits are the same as in
    /// `#333`, and `#cafe` is something people write about.
    private static func isTag(_ digits: Substring) -> Bool {
        if digits.count <= 4, digits.allSatisfy(\.isNumber) { return Set(digits).count > 1 }
        return words.contains(digits.lowercased())
    }

    private static let words: Set<String> = [
        "ace", "ada", "add", "bad", "bed", "bee", "cab", "dab", "dad", "fab", "fed", "fee",
        "babe", "bead", "beef", "cafe", "dead", "deaf", "deed", "face", "fade", "feed", "decade", "facade"
    ]

    // MARK: - rgb(), hsl() and oklch()

    private static func function(_ text: String) -> ClipboardColor? {
        guard text.hasSuffix(")"), let open = text.firstIndex(of: "(") else { return nil }
        let name = text[..<open], inside = text[text.index(after: open)...].dropLast()
        // `255, 0, 0, 0.5`, or as it is written today `255 0 0 / 50%`.
        let halves = inside.split(separator: "/", omittingEmptySubsequences: false)
        guard halves.count <= 2 else { return nil }
        let usesCommas = inside.contains(",")
        guard !usesCommas || halves.count == 1 else { return nil }
        var parts = usesCommas ? inside.split(separator: ",", omittingEmptySubsequences: false).map(String.init) : halves[0].split(whereSeparator: \.isWhitespace).map(String.init)
        if halves.count == 2 { parts.append(String(halves[1])) }
        let values = parts.compactMap { Value($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard values.count == parts.count, values.count == 3 || values.count == 4 else { return nil }
        guard let alpha = values.count == 4 ? values[3].fraction(of: 1) : 1, (0...1).contains(alpha) else { return nil }
        switch name {
        case "rgb", "rgba": return rgb(values, alpha: alpha)
        case "hsl", "hsla": return hsl(values, alpha: alpha)
        case "oklch": return oklch(values, alpha: alpha)
        default: return nil
        }
    }

    /// A number with the unit behind it.
    private struct Value {
        let number: Double
        let unit: Substring

        init?(_ text: String) {
            let digits = text.prefix { $0.isASCII && ($0.isNumber || "+-.".contains($0)) }
            guard let number = Double(digits), number.isFinite else { return nil }
            unit = text.dropFirst(digits.count)
            guard ["", "%", "deg", "turn", "rad"].contains(unit) else { return nil }
            self.number = number
        }

        func fraction(of whole: Double) -> Double? {
            unit == "%" ? number / 100 : unit.isEmpty ? number / whole : nil
        }

        /// In degrees from 0 to 360.
        var angle: Double? {
            let degrees: Double
            switch unit {
            case "", "deg": degrees = number
            case "turn": degrees = number * 360
            case "rad": degrees = number * 180 / .pi
            default: return nil
            }
            let turned = degrees.truncatingRemainder(dividingBy: 360)
            return turned < 0 ? turned + 360 : turned
        }
    }

    private static func rgb(_ values: [Value], alpha: Double) -> ClipboardColor? {
        let channels = values.prefix(3).compactMap { value -> Int? in
            // Halves of a step are not a color anybody wrote down.
            guard let part = value.fraction(of: 255), (0...1).contains(part), value.unit == "%" || value.number == value.number.rounded() else { return nil }
            return Int((part * 255).rounded())
        }
        guard channels.count == 3 else { return nil }
        return ClipboardColor(red: channels[0], green: channels[1], blue: channels[2], alpha: alpha)
    }

    private static func hsl(_ values: [Value], alpha: Double) -> ClipboardColor? {
        guard let hue = values[0].angle, let saturation = values[1].fraction(of: 100), let lightness = values[2].fraction(of: 100),
              (0...1).contains(saturation), (0...1).contains(lightness) else { return nil }
        let amplitude = saturation * min(lightness, 1 - lightness)
        func channel(_ offset: Double) -> Double {
            let position = (offset + hue / 30).truncatingRemainder(dividingBy: 12)
            return lightness - amplitude * max(-1, min(position - 3, 9 - position, 1))
        }
        return color(channel(0), channel(8), channel(4), alpha: alpha)
    }

    /// What newer style sheets use. Colors a screen cannot show become the nearest one it can.
    private static func oklch(_ values: [Value], alpha: Double) -> ClipboardColor? {
        guard let lightness = values[0].fraction(of: 1), (0...1).contains(lightness), let hue = values[2].angle, values[1].number >= 0 else { return nil }
        let chroma = values[1].unit == "%" ? values[1].number / 100 * 0.4 : values[1].number
        let a = chroma * cos(hue * .pi / 180), b = chroma * sin(hue * .pi / 180)
        let l = pow(lightness + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m = pow(lightness - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s = pow(lightness - 0.0894841775 * a - 1.2914855480 * b, 3)
        func encoded(_ value: Double) -> Double { value <= 0.0031308 ? 12.92 * value : 1.055 * pow(value, 1 / 2.4) - 0.055 }
        return color(encoded(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s), encoded(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
                     encoded(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s), alpha: alpha)
    }

    private static func color(_ red: Double, _ green: Double, _ blue: Double, alpha: Double) -> ClipboardColor {
        func byte(_ part: Double) -> Int { Int((min(max(part, 0), 1) * 255).rounded()) }
        return ClipboardColor(red: byte(red), green: byte(green), blue: byte(blue), alpha: alpha)
    }

    // MARK: - Writing

    public var hexString: String {
        let rgb = String(format: "#%02X%02X%02X", red, green, blue)
        return alpha == 1 ? rgb : rgb + String(format: "%02X", Int((alpha * 255).rounded()))
    }

    public var rgbString: String {
        if alpha == 1 { return "rgb(\(red), \(green), \(blue))" }
        let opacity = String(format: "%.4g", locale: Locale(identifier: "en_US_POSIX"), alpha)
        return "rgba(\(red), \(green), \(blue), \(opacity))"
    }

    public var hslString: String {
        let parts = [red, green, blue].map { Double($0) / 255 }
        let high = parts.max() ?? 0, low = parts.min() ?? 0, spread = high - low, lightness = (high + low) / 2
        let saturation = spread == 0 ? 0 : spread / (1 - abs(2 * lightness - 1))
        let hue: Double = switch high {
        case _ where spread == 0: 0
        case parts[0]: 60 * ((parts[1] - parts[2]) / spread).truncatingRemainder(dividingBy: 6)
        case parts[1]: 60 * ((parts[2] - parts[0]) / spread + 2)
        default: 60 * ((parts[0] - parts[1]) / spread + 4)
        }
        let numbers = "\(Int(hue.rounded()) + (hue.rounded() < 0 ? 360 : 0)), \(Int((saturation * 100).rounded()))%, \(Int((lightness * 100).rounded()))%"
        guard alpha < 1 else { return "hsl(\(numbers))" }
        return "hsla(\(numbers), \(String(format: "%.4g", locale: Locale(identifier: "en_US_POSIX"), alpha)))"
    }
}
