import Foundation

extension ContentStore {
    /// One analysis whose manifest got the counts it was written without.
    public struct Recounted: Codable, Equatable, Sendable {
        public var module: SHA256Digest
        public var name: String
        public var recipe: String
        public var reviewLevels: [String: Int]?
        /// What no group holds, named (`CodeNodes.ungrouped`); its count goes
        /// into the manifest.
        public var ungrouped: [String]?

        private enum CodingKeys: String, CodingKey {
            case module, name, recipe, ungrouped
            case reviewLevels = "review_levels"
        }
    }

    /// The manifests written before `review_levels` or `ungrouped` was
    /// counted get them, read from their own artifact. Nothing else in a
    /// manifest moves: the artifact, the reading and the time stay what the
    /// publish wrote. A field a manifest has already, or that its artifact
    /// does not give, is left as it is.
    @discardableResult
    public func recountStats(dryRun: Bool = false) throws -> [Recounted] {
        var done: [Recounted] = []
        for found in analyses() where found.stats.reviewLevels == nil || found.stats.ungrouped == nil {
            guard let key = found.key, let artifact = try? object(found.artifact.sha256) else { continue }
            let levels = found.stats.reviewLevels == nil ? ArtifactStats.count(in: artifact).reviewLevels : nil
            let ungrouped = found.stats.ungrouped == nil ? ArtifactStats.ungrouped(in: artifact) : nil
            guard levels != nil || ungrouped != nil else { continue }
            done.append(Recounted(module: found.module.sha256, name: found.module.name,
                                  recipe: found.recipe.id, reviewLevels: levels, ungrouped: ungrouped))
            if dryRun { continue }
            try withLock {
                // A publish that came in meanwhile wrote its own counts.
                var manifest = try decodeManifest(at: manifestURL(key))
                guard manifest.artifact.sha256 == found.artifact.sha256 else { return }
                var changed = false
                if let levels, manifest.stats.reviewLevels == nil { manifest.stats.reviewLevels = levels; changed = true }
                if let ungrouped, manifest.stats.ungrouped == nil { manifest.stats.ungrouped = ungrouped.count; changed = true }
                if changed { try amendManifest(manifest, at: manifestURL(key)) }
            }
        }
        return done
    }
}
