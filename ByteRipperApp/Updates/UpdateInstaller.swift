import Cocoa
import Localization
import Security

/// Why this copy of the app cannot put a newer version in its own place. The
/// update dialog then offers the release page instead, as it always did.
enum UpdateObstacle: Equatable {
    /// The running app is not signed with a Developer ID — a build made on a
    /// developer's Mac, or a release from before releases were signed. A
    /// download is accepted only from the team the running app is signed by,
    /// so there is nothing to compare it with.
    case notDeveloperID
    /// The app runs from the disk image, or from the copy macOS makes of an
    /// app it has not seen moved (App Translocation).
    case notInstalled
    /// The folder the app is in, or the app itself, cannot be written by this
    /// user.
    case notWritable
    /// The release carries no disk image the app recognises.
    case noImage

    var explanation: String {
        switch self {
        case .notDeveloperID:
            return L("This copy of ByteRipper cannot install updates itself. Download the new version from the release page.")
        case .notInstalled:
            return L("ByteRipper is running from the disk image. Move it to the Applications folder, start it from there, and the update can be installed.")
        case .notWritable:
            return L("You do not have permission to change the folder ByteRipper is in. Download the new version from the release page.")
        case .noImage:
            return L("This release has no disk image to install. Download the new version from the release page.")
        }
    }

    /// The rule, apart from the file system: a test states it with facts.
    static func judge(bundlePath: String, onReadOnlyVolume: Bool, folderWritable: Bool,
                      bundleWritable: Bool, signedWithDeveloperID: Bool, hasImage: Bool) -> UpdateObstacle? {
        if !signedWithDeveloperID { return .notDeveloperID }
        if onReadOnlyVolume || bundlePath.contains("/AppTranslocation/") { return .notInstalled }
        if !folderWritable || !bundleWritable { return .notWritable }
        if !hasImage { return .noImage }
        return nil
    }

    /// What stands in the way of the running app installing `release`, or
    /// `nil` when nothing does.
    static func forRunningApp(installing release: Release) -> UpdateObstacle? {
        let bundle = Bundle.main.bundleURL
        let readOnly = (try? bundle.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly ?? true
        let files = FileManager.default
        return judge(bundlePath: bundle.path,
                     onReadOnlyVolume: readOnly,
                     folderWritable: files.isWritableFile(atPath: bundle.deletingLastPathComponent().path),
                     bundleWritable: files.isWritableFile(atPath: bundle.path),
                     signedWithDeveloperID: UpdateSignature.runningTeam() != nil,
                     hasImage: release.download != nil)
    }
}

/// Why a download was not installed. Each says what happened in the reader's
/// terms; the details are for a bug report, not for the dialog.
enum UpdateFailure: Error, Equatable {
    case downloadAnswered(Int)
    case downloadFailed
    case imageUnreadable
    case noAppInImage
    case notGenuine
    case notNotarized
    case notNewer
    case copyFailed

    var explanation: String {
        switch self {
        case .downloadAnswered(let status):
            return L("github.com answered %1$@. Try again in a few minutes.", String(status))
        case .downloadFailed:
            return L("The download did not finish. Check the internet connection and try again.")
        case .imageUnreadable:
            return L("The downloaded disk image could not be opened.")
        case .noAppInImage:
            return L("The downloaded disk image holds no ByteRipper.")
        case .notGenuine:
            return L("The downloaded app is not signed by the developer of ByteRipper. It was not installed.")
        case .notNotarized:
            return L("macOS does not accept the downloaded app. It was not installed.")
        case .notNewer:
            return L("The downloaded app is not newer than the one running. It was not installed.")
        case .copyFailed:
            return L("The update could not be prepared on this Mac.")
        }
    }
}

/// Who signed an app, and whether a downloaded one is ours.
///
/// The team is never written into the source: the running app's own
/// signature names it (`Signing.xcconfig` keeps teams out of the repository).
/// A download is installed only when it is signed with a Developer ID of the
/// **same** team, carries the same bundle identifier and passes Gatekeeper,
/// which for a Developer ID app means it is notarized.
enum UpdateSignature {
    /// A Developer ID application certificate issued by Apple: the two marker
    /// extensions Apple's own documentation uses for this requirement.
    private static let developerID =
        "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"

    /// The team the running app is signed with, if it is signed with a
    /// Developer ID; `nil` for an ad-hoc or an Apple Development build.
    static func runningTeam() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              let requirement = requirement(developerID),
              SecCodeCheckValidity(code, [], requirement) == errSecSuccess
        else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        return team(of: staticCode)
    }

    /// Whether the app at `url` is ours: same team, same identifier, a valid
    /// Developer ID signature over every nested piece of code.
    static func isOurs(_ url: URL, team: String, identifier: String) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return false }
        // Both strings come from signatures and the bundle, not from the
        // download's say; quoted, as the requirement language wants.
        let text = "\(developerID) and certificate leaf[subject.OU] = \"\(team)\" and identifier \"\(identifier)\""
        guard let requirement = requirement(text) else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    /// Gatekeeper's own verdict, which is what a person opening the app would
    /// get: for a Developer ID app it includes the notarization ticket.
    static func passesGatekeeper(_ url: URL) -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/spctl")
        task.arguments = ["--assess", "--type", "execute", url.path]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return false }
        task.waitUntilExit()
        return task.terminationStatus == 0
    }

    private static func requirement(_ text: String) -> SecRequirement? {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess else { return nil }
        return requirement
    }

    private static func team(of code: SecStaticCode) -> String? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let info = info as? [String: Any]
        else { return nil }
        return info[kSecCodeInfoTeamIdentifier as String] as? String
    }
}

/// One `.dmg` coming down, with how far it has got.
///
/// A delegate rather than `URLSession.download(from:)`: the bar needs the
/// bytes as they arrive, and the file has to be moved out of the system's
/// temporary place before the delegate call returns.
private final class ImageDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let progress: @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var outcome: Result<Void, Error>?

    init(destination: URL, progress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.destination = destination
        self.progress = progress
    }

    func run(_ url: URL) async throws {
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue("ByteRipper", forHTTPHeaderField: "User-Agent")
        let task = session.downloadTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                self.continuation = continuation
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func finish(_ result: Result<Void, Error>) {
        lock.lock()
        if outcome == nil { outcome = result }
        let continuation = self.continuation
        self.continuation = nil
        let final = outcome
        lock.unlock()
        if let continuation, let final { continuation.resume(with: final) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        progress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            lock.lock(); outcome = .failure(UpdateFailure.downloadAnswered(http.statusCode)); lock.unlock()
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            lock.lock(); outcome = .success(()); lock.unlock()
        } catch {
            lock.lock(); outcome = .failure(UpdateFailure.copyFailed); lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            if (error as? URLError)?.code == .cancelled {
                finish(.failure(CancellationError()))
            } else {
                finish(.failure(UpdateFailure.downloadFailed))
            }
        } else {
            finish(.success(()))
        }
    }
}

/// Mounting and unmounting a disk image, out of sight.
private enum DiskImage {
    static func attach(_ image: URL, at mountPoint: URL) throws {
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        guard run(["attach", "-nobrowse", "-readonly", "-noautoopen",
                   "-mountpoint", mountPoint.path, image.path]) else {
            throw UpdateFailure.imageUnreadable
        }
    }

    static func detach(_ mountPoint: URL) {
        if !run(["detach", mountPoint.path]) { _ = run(["detach", "-force", mountPoint.path]) }
        try? FileManager.default.removeItem(at: mountPoint)
    }

    private static func run(_ arguments: [String]) -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        task.arguments = arguments
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return false }
        task.waitUntilExit()
        return task.terminationStatus == 0
    }
}

/// Downloads a release, checks it, and puts it in the running app's place
/// once the app has quit.
///
/// The app cannot replace itself while it runs: resources are read from the
/// bundle long after launch, and the quit itself may still ask about unsaved
/// changes. So the checked copy waits in the app's caches, and a small shell
/// script started as the app terminates waits for its process to end, moves
/// the old app to the Trash, moves the new one in, and opens it.
@MainActor
final class UpdateInstaller {
    static let shared = UpdateInstaller()

    /// Where a download goes, how far it has got.
    enum Phase: Equatable {
        case downloading(received: Int64, expected: Int64)
        case checking
    }

    /// A checked copy waiting for the quit.
    struct Staged {
        let app: URL
        let version: AppVersion
        let target: URL
        /// Start the new version once it is in place: the person asked for
        /// a relaunch, and the quit that followed was not cancelled.
        var relaunch: Bool
    }

    private(set) var staged: Staged?

    private var workFolder: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent(Bundle.main.bundleIdentifier ?? "ByteRipper")
            .appendingPathComponent("Update")
    }

    /// Downloads `release`'s image, checks the app in it, and keeps a copy
    /// ready for the quit. Throws `UpdateFailure`, or `CancellationError`
    /// when the task is cancelled.
    func prepare(_ release: Release, running: AppVersion,
                 progress: @escaping @MainActor (Phase) -> Void) async throws {
        guard let download = release.download,
              let team = UpdateSignature.runningTeam(),
              let identifier = Bundle.main.bundleIdentifier
        else { throw UpdateFailure.notGenuine }

        let work = workFolder
        let files = FileManager.default
        try? files.removeItem(at: work)
        staged = nil
        do {
            try files.createDirectory(at: work, withIntermediateDirectories: true)
        } catch {
            throw UpdateFailure.copyFailed
        }
        let image = work.appendingPathComponent(download.url.lastPathComponent)
        let expected = download.size
        progress(.downloading(received: 0, expected: expected))
        do {
            try await ImageDownload(destination: image) { received, total in
                let whole = total > 0 ? total : expected
                Task { @MainActor in progress(.downloading(received: received, expected: whole)) }
            }.run(download.url)
        } catch {
            try? files.removeItem(at: work)
            throw error
        }
        try Task.checkCancellation()

        progress(.checking)
        let mount = work.appendingPathComponent("Mount")
        let copy = work.appendingPathComponent("ByteRipper.app")
        let version: AppVersion
        do {
            version = try await Task.detached(priority: .userInitiated) {
                try DiskImage.attach(image, at: mount)
                defer { DiskImage.detach(mount) }
                let inside = mount.appendingPathComponent("ByteRipper.app")
                guard FileManager.default.fileExists(atPath: inside.path) else { throw UpdateFailure.noAppInImage }
                // Copied out of the image first and checked where it will be
                // installed from: a check of the mounted copy proves nothing
                // about the one that is moved into place.
                guard Self.ditto(inside, to: copy) else { throw UpdateFailure.copyFailed }
                return try Self.check(copy, team: team, identifier: identifier, newerThan: running)
            }.value
        } catch {
            try? files.removeItem(at: work)
            throw error
        }
        try? files.removeItem(at: image)
        try Task.checkCancellation()
        staged = Staged(app: copy, version: version, target: Bundle.main.bundleURL, relaunch: false)
    }

    /// The checks a copied app has to pass, in the order a failure is the
    /// most telling.
    nonisolated private static func check(_ app: URL, team: String, identifier: String,
                                          newerThan running: AppVersion) throws -> AppVersion {
        guard UpdateSignature.isOurs(app, team: team, identifier: identifier) else { throw UpdateFailure.notGenuine }
        guard UpdateSignature.passesGatekeeper(app) else { throw UpdateFailure.notNotarized }
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let written = info["CFBundleShortVersionString"] as? String,
              let version = AppVersion(written), version > running
        else { throw UpdateFailure.notNewer }
        return version
    }

    nonisolated private static func ditto(_ source: URL, to destination: URL) -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        task.arguments = [source.path, destination.path]
        guard (try? task.run()) != nil else { return false }
        task.waitUntilExit()
        return task.terminationStatus == 0
    }

    /// Install and Relaunch: quit, and come back as the new version.
    func installAndRelaunch() {
        guard staged != nil, !AppDefaults.isUnderTest else { return }
        staged?.relaunch = true
        NSApp.terminate(nil)
    }

    /// The quit was cancelled — a question about unsaved changes answered
    /// with Cancel. The copy still goes in at the next quit, but nothing is
    /// started then: that quit is the person's own.
    func quitCancelled() {
        staged?.relaunch = false
    }

    /// Called as the app terminates: starts the script that swaps the app
    /// once this process has ended.
    func finishAtQuit() {
        guard let staged, !AppDefaults.isUnderTest else { return }
        let backup = workFolder.appendingPathComponent("Previous.app")
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Every path is an argument, never part of the script's text.
        task.arguments = ["-c", Self.swapScript, "swap",
                          String(ProcessInfo.processInfo.processIdentifier),
                          staged.app.path, staged.target.path,
                          trashDestination(for: staged.target).path, backup.path,
                          staged.relaunch ? "1" : "0"]
        try? task.run()
    }

    /// Where the old app goes: the Trash, under a name that says which
    /// version it was, so it can be put back by hand.
    private func trashDestination(for target: URL) -> URL {
        let files = FileManager.default
        let trash = (try? files.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: target, create: false))
            ?? files.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        let base = "ByteRipper \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")"
            .trimmingCharacters(in: .whitespaces)
        var candidate = trash.appendingPathComponent(base + ".app")
        var number = 2
        while files.fileExists(atPath: candidate.path) {
            candidate = trash.appendingPathComponent("\(base) \(number).app")
            number += 1
        }
        return candidate
    }

    /// Waits for the app to end, then swaps it. When the new copy cannot be
    /// moved in, the old app goes back where it was, so a failed update
    /// leaves the Mac as it found it.
    static let swapScript = """
        pid=$1 new=$2 target=$3 trash=$4 backup=$5 relaunch=$6
        while kill -0 "$pid" 2>/dev/null; do sleep 0.2; done
        if mv "$target" "$trash" 2>/dev/null; then old=$trash
        elif mv "$target" "$backup"; then old=$backup
        else exit 1
        fi
        if ! mv "$new" "$target"; then
            rm -rf "$target"
            mv "$old" "$target"
        fi
        [ "$relaunch" = 1 ] && open "$target"
        exit 0
        """
}
