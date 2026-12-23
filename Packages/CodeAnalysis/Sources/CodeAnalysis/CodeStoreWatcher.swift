import Foundation
import PlatformKit

/// Says when the store's analyses may have changed, whoever changed them.
///
/// The store is written by the Ghidra skill in another process, by a project
/// import here, or by a CLI. Every one of them ends a write by renaming a
/// manifest into `analyses/`, so a watch on that folder is the change
/// notification the store has no other way to give. The event is a hint: the
/// caller reads the index again, and the index decides.
///
/// A store the skill creates after launch is seen too.
public final class CodeStoreWatcher: Sendable {
    private let watch: any PlatformWatch

    /// - Parameters:
    ///   - latency: how long events are gathered before they are reported; a
    ///     manifest, its folder and its temp file arrive as one call.
    ///   - onChange: called on the main queue.
    /// - folder: the store's folder to watch — `analyses`, or `catalog`
    ///   for the catalogue's book, which the console and the tools write.
    public init(root: URL, folder: String = "analyses", latency: TimeInterval = 0.3,
                onChange: @escaping @Sendable () -> Void) {
        watch = Platform.watch(root.appendingPathComponent(folder, isDirectory: true),
                               latency: latency, onChange: onChange)
    }

    deinit { stop() }

    /// Ends the watch. Safe to call twice; the watcher is inert after it.
    public func stop() { watch.stop() }
}
