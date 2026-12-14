import Foundation

public extension NSNumber {
    /// Whether this is JSON's `true` or `false`, and not a 1 or a 0: there is
    /// one object for each.
    var isBoolean: Bool { self === NSNumber(value: true) || self === NSNumber(value: false) }

    /// Whether it was written with a fraction or an exponent.
    var isFloatingPoint: Bool { ["d", "f"].contains(String(cString: objCType)) }
}
