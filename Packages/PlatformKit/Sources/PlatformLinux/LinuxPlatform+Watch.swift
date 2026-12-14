import Foundation
import Glibc
import PlatformInterface

extension LinuxPlatform {
    public static func times(of info: stat) -> (changed: timespec, modified: timespec) {
        (info.st_ctim, info.st_mtim)
    }

    public static func watch(_ path: URL, latency: TimeInterval,
                             onChange: @escaping @Sendable () -> Void) -> any PlatformWatch {
        InotifyWatch(path, latency: latency, onChange: onChange)
    }
}

/// inotify, which watches one folder and not what is under it: every folder of
/// the tree gets a watch, and a new one its own as it appears. Until the path
/// exists, the nearest folder that does is watched for the next step to it.
///
/// What is mutable is touched on `queue` alone.
final class InotifyWatch: PlatformWatch, @unchecked Sendable {
    private let queue = DispatchQueue(label: "InotifyWatch")
    private let target: URL
    private let latency: TimeInterval
    private let onChange: @Sendable () -> Void
    private let descriptor: Int32
    private var source: (any DispatchSourceRead)?
    private var folders: [Int32: String] = [:]
    /// Whether the tree itself is watched, and not only the way to it.
    private var isThere = false
    private var told = false

    init(_ path: URL, latency: TimeInterval, onChange: @escaping @Sendable () -> Void) {
        target = path
        self.latency = latency
        self.onChange = onChange
        descriptor = inotify_init1(Int32(IN_NONBLOCK | IN_CLOEXEC))
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { [weak self] in self?.read() }
        source.setCancelHandler { [descriptor] in close(descriptor) }
        self.source = source
        queue.sync { _ = arm() }
        source.resume()
    }

    deinit { source?.cancel() }

    func stop() { queue.sync { source?.cancel(); source = nil } }

    /// Watches the tree when it is there, else the nearest folder; says
    /// whether the tree has just appeared.
    private func arm() -> Bool {
        guard !isThere else { return false }
        while true {
            let resolved = resolvedForWatch(target)
            if resolved.folder == resolved.path {
                addTree(resolved.path)
                isThere = true
                return true
            }
            add(resolved.folder)
            // Made between the look and the watch: look again.
            if resolvedForWatch(target).folder == resolved.folder { return false }
        }
    }

    private func add(_ folder: String) {
        let events = UInt32(IN_CREATE | IN_MOVED_TO | IN_MOVED_FROM | IN_DELETE | IN_CLOSE_WRITE | IN_ONLYDIR)
        let watch = inotify_add_watch(descriptor, folder, events)
        if watch >= 0 { folders[watch] = folder }
    }

    private func addTree(_ folder: String) {
        // The watch before the look inside, so nothing is made unseen between.
        add(folder)
        let inside = FileManager.default.enumerator(at: URL(fileURLWithPath: folder),
                                                    includingPropertiesForKeys: [.isDirectoryKey])
        while let item = inside?.nextObject() as? URL {
            if (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { add(item.path) }
        }
    }

    private func read() {
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        var concerns = false
        while true {
            let count = Glibc.read(descriptor, &buffer, buffer.count)
            guard count > 0 else { break }
            concerns = concerns || isThere
            var offset = 0
            let header = MemoryLayout<inotify_event>.size
            while offset + header <= count {
                let event = buffer.withUnsafeBytes {
                    $0.loadUnaligned(fromByteOffset: offset, as: inotify_event.self)
                }
                let end = offset + header + Int(event.len)
                let name = String(decoding: buffer[(offset + header)..<min(end, count)].prefix { $0 != 0 },
                                  as: UTF8.self)
                offset = end
                if event.mask & UInt32(IN_IGNORED) != 0 {
                    folders[event.wd] = nil
                } else if event.mask & UInt32(IN_Q_OVERFLOW) != 0 {
                    isThere = false   // Folders may have been missed: arm anew.
                } else if isThere, event.mask & UInt32(IN_ISDIR) != 0,
                          event.mask & UInt32(IN_CREATE | IN_MOVED_TO) != 0, let folder = folders[event.wd] {
                    addTree(folder + "/" + name)
                }
            }
        }
        if arm() { concerns = true }
        if concerns { tell() }
    }

    private func tell() {
        guard !told else { return }
        told = true
        queue.asyncAfter(deadline: .now() + latency) { [weak self] in
            guard let self, self.source != nil else { return }
            self.told = false
            DispatchQueue.main.async(execute: self.onChange)
        }
    }
}
