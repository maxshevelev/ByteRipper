import Foundation
import LocalizedText
import ToolModuleCore
import UEFIImage

/// The access rights a flash descriptor gives, as the tables a panel draws. The
/// table's kind of link is the panel's own: no row here leads anywhere.
public enum DescriptorAccessTables {

    /// The masks each master carries. Nil where the descriptor has no master
    /// section that can be read.
    public static func masters<Target>(
        _ descriptor: DescriptorInfo, in language: AppLanguage
    ) -> DetailTable<Target>? {
        guard !descriptor.masters.isEmpty else { return nil }
        // As the descriptor writes it: a byte on an old one, twelve bits on a new
        // one, and the width is the difference a reader can see.
        func mask(_ value: UInt32) -> String {
            let digits = String(value, radix: 16, uppercase: true)
            return "0x" + String(repeating: "0", count: max(0, descriptor.maskDigits - digits.count)) + digits
        }
        return DetailTable(
            title: L("Region access settings", in: language),
            symbol: "key",
            columns: [L("Master", in: language), L("Read", in: language), L("Write", in: language)],
            rows: descriptor.masters.map { [.init($0.name), .init(mask($0.read)), .init(mask($0.write))] }
        )
    }

    /// What the BIOS master may do to each region, without the line that sums it
    /// up. Nil as above.
    public static func biosAccess<Target>(
        _ descriptor: DescriptorInfo, in language: AppLanguage
    ) -> DetailTable<Target>? {
        guard !descriptor.biosAccess.isEmpty else { return nil }
        return DetailTable(
            title: L("BIOS access table", in: language),
            symbol: "lock.shield",
            columns: [L("Region", in: language), L("Read", in: language), L("Write", in: language)],
            rows: descriptor.biosAccess.map { access in
                [.init(access.region),
                 .permission(access.read, in: language),
                 .permission(access.write, in: language)]
            }
        )
    }
}
