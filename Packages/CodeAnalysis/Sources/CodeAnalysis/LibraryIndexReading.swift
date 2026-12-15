import Foundation

/// The registry's index as last decoded, for each store read in this process.
/// A publish asks for it a dozen times, and decoding it costs far more than
/// reading the file: the file is read every time and compared, so an index
/// another process wrote is never missed.
final class LibraryIndexReading: @unchecked Sendable {
    static let shared = LibraryIndexReading()

    private let lock = NSLock()
    private var kept: [String: (data: Data, index: LibraryIndex)] = [:]

    func index(of data: Data, at path: String) -> LibraryIndex? {
        lock.lock()
        defer { lock.unlock() }
        guard let held = kept[path], held.data == data else { return nil }
        return held.index
    }

    func keep(_ index: LibraryIndex, of data: Data, at path: String) {
        lock.lock()
        defer { lock.unlock() }
        // A process serves one store, a test run hundreds: few are kept.
        if kept.count >= 4, kept[path] == nil { kept.removeAll() }
        kept[path] = (data, index)
    }
}
