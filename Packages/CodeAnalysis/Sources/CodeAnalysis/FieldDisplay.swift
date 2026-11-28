import Foundation

/// How a review says a structure field's value is shown, as the owner checks
/// and keeps it (`ghidra_type`'s `display`): shown = raw × scale + offset, in
/// `base`, followed by `unit`; a raw value listed in `none` means no value.
public struct FieldDisplay: Equatable, Sendable {
    public enum Kind: String, Sendable { case number, enum_ = "enum", hex, text }
    public var kind: Kind
    public var unit: String?
    public var scale: Double
    public var offset: Double
    public var signed: Bool
    public var base: Int
    public var none: [Int64]

    public init(kind: Kind, unit: String? = nil, scale: Double = 1, offset: Double = 0, signed: Bool = false,
                base: Int = 10, none: [Int64] = []) {
        self.kind = kind
        self.unit = unit
        self.scale = scale
        self.offset = offset
        self.signed = signed
        self.base = base
        self.none = none
    }

    /// From the review document's JSON; nil for one that is not a display.
    public init?(_ json: [String: Any]) {
        guard let kind = (json["kind"] as? String).flatMap(Kind.init(rawValue:)) else { return nil }
        self.init(kind: kind, unit: json["unit"] as? String,
                  scale: (json["scale"] as? NSNumber)?.doubleValue ?? 1,
                  offset: (json["offset"] as? NSNumber)?.doubleValue ?? 0,
                  signed: json["signed"] as? Bool ?? false,
                  base: (json["base"] as? NSNumber)?.intValue ?? 10,
                  none: (json["none"] as? [NSNumber])?.map(\.int64Value) ?? [])
    }

    /// The value `raw`, `width` bytes wide, as text; nil when it means no
    /// value. `enum` and `text` are left to the caller.
    public func text(_ raw: UInt64, width: Int) -> String? {
        let bits = UInt64(max(1, min(width, 8)) * 8)
        var value = Int64(bitPattern: raw)
        if signed, bits < 64, raw & (1 << (bits - 1)) != 0 { value = Int64(bitPattern: raw | ~((1 << bits) - 1)) }
        if none.contains(value) || none.contains(Int64(bitPattern: raw)) { return nil }
        let shown: String
        switch kind {
        case .hex:
            shown = String(format: "0x%0\(width * 2)llX", raw)
        case .number, .enum_, .text:
            let scaled = Double(value) * scale + offset
            if base == 16, scaled == scaled.rounded() {
                shown = "0x" + String(Int64(scaled), radix: 16, uppercase: true)
            } else if scaled == scaled.rounded(), abs(scaled) < 1e15 {
                shown = String(Int64(scaled))
            } else {
                shown = String(format: "%g", scaled)
            }
        }
        return unit.map { "\(shown) \($0)" } ?? shown
    }
}
