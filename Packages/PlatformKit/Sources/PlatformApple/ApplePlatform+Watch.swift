import CoreServices
import Foundation
import PlatformInterface

extension ApplePlatform {
    public static func times(of info: stat) -> (changed: timespec, modified: timespec) {
        (info.st_ctimespec, info.st_mtimespec)
    }

    public static func watch(_ path: URL, latency: TimeInterval,
                             onChange: @escaping @Sendable () -> Void) -> any PlatformWatch {
        EventStreamWatch(path, latency: latency, onChange: onChange)
    }
}

/// FSEvents on the nearest folder that exists: immediate, and costing nothing
/// while nothing is written.
final class EventStreamWatch: PlatformWatch, @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let path: String
    private let onChange: @Sendable () -> Void

    init(_ path: URL, latency: TimeInterval, onChange: @escaping @Sendable () -> Void) {
        // FSEvents reports real paths: `/private/var/…` for a temporary folder.
        let resolved = resolvedForWatch(path)
        self.path = resolved.path
        self.onChange = onChange
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault, Self.callback, &context,
            [resolved.folder] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency, flags)
        else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    deinit { stop() }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    /// Whether one of the paths reported is the one watched or inside it — or
    /// is a folder above it, which FSEvents names when it had to coalesce.
    func concerns(_ paths: [String]) -> Bool {
        paths.contains { $0 == path || $0.hasPrefix(path + "/") || path.hasPrefix($0 + "/") }
    }

    private static let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
        guard let info else { return }
        let watch = Unmanaged<EventStreamWatch>.fromOpaque(info).takeUnretainedValue()
        let reported = unsafeBitCast(paths, to: NSArray.self)
        let list = (0..<count).compactMap { reported[$0] as? String }
        if watch.concerns(list) { watch.onChange() }
    }
}
