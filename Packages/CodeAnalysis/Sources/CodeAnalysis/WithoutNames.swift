import Foundation

// What the store's lists say where people outside read them
// (`Design/SERVER_ACCOUNTS.md` §9): the same, without who wrote a thing and
// without the file on somebody's computer it was read from. The objects stay
// as they are: their names are their hashes.

extension String {
    /// Without the paths of anybody's computer. From a folder such as `/Users`
    /// or `/data` all goes, to the closing quote or the end of the line: names
    /// of folders and files hold spaces, and what is left of one would be the
    /// file's name. Any other absolute path of two parts or more goes by
    /// itself. A route of the server and a path from a source tree stay.
    public var withoutPaths: String {
        guard contains(where: { $0 == "/" || $0 == "\\" }) else { return self }
        return Self.paths.reduce(self) {
            $1.0.stringByReplacingMatches(in: $0, range: NSRange($0.startIndex..., in: $0), withTemplate: $1.1)
        }
    }

    // A signal's name is no path: `~CS/WR`, `/RESET/PWRGD`.
    private static let paths: [(NSRegularExpression, String)] = {
        let root = #"(?:file://|~(?:[a-z_][\w.-]*)?/|/(?:Users|Volumes|home|data|tmp|private|var|root|mnt|media|srv|opt)/|(?<![A-Za-z])[A-Za-z]:\\)"#
        return [(#"(["`])"# + root + #"(?:(?!\1).)*"#, "$1<path>"), (#"“"# + root + #"[^”\n\r]*"#, "“<path>"), (#"«"# + root + #"[^»\n\r]*"#, "«<path>"),
                (#"(?:(?<![\w/.-])|(?<=-[FIL]))"# + root + ".*", "<path>"),
                (#"(?<![\w/.<>)])/(?!(?:cas|ghidra|site)/v1/)(?=[\w.@+~%/-]*[a-z])[\w.@+~%-]+(?:/[\w.@+~%-]*)+"#, "<path>")]
            .map { (try! NSRegularExpression(pattern: $0.0), $0.1) }
    }()
}

extension ServedModule {
    public var withoutNames: ServedModule {
        var module = self
        for at in module.manifests.indices {
            module.manifests[at].source = SourceIdentity()
            guard var said = module.manifests[at].reading?.interfaces else { continue }
            func bare(_ list: [ModuleInterfaces.Interface]?) -> [ModuleInterfaces.Interface]? {
                list?.map { var one = $0; one.purpose = one.purpose.withoutPaths; return one }
            }
            (said.installs, said.locates, said.notifies) = (bare(said.installs), bare(said.locates), bare(said.notifies))
            module.manifests[at].reading?.interfaces = said
        }
        module.history = history?.withoutNames
        return module
    }
}

extension ReviewHistory {
    public var withoutNames: ReviewHistory {
        var history = self
        history.revisions = revisions.map { revision in
            var bare = revision
            // Whether it was the server's own job is no name, and a reader
            // tells a review from a republish by it.
            bare.publisher = revision.isJobs ? revision.publisher ?? .republish : nil
            bare.by = revision.by == "agent" ? "agent" : nil
            return bare
        }
        return history
    }
}

extension GuidRegistry {
    public var withoutNames: GuidRegistry {
        var registry = self
        registry.entries = entries.mapValues { entry in
            var entry = entry
            entry.by = nil
            (entry.note, entry.reason) = (entry.note?.withoutPaths, entry.reason?.withoutPaths)
            entry.source.file = entry.source.file?.withoutPaths
            entry.history = entry.history?.map {
                var version = $0
                version.by = nil
                (version.note, version.reason) = (version.note?.withoutPaths, version.reason?.withoutPaths)
                version.source.file = version.source.file?.withoutPaths
                return version
            }
            return entry
        }
        return registry
    }
}

extension ECRegisterFile {
    public var withoutNames: ECRegisterFile {
        func bare(_ state: ECRegisterState) -> ECRegisterState {
            var state = state
            state.by = nil
            (state.reason, state.description) = (state.reason?.withoutPaths, state.description?.withoutPaths)
            if let text = state.evidence?.text { state.evidence?.text = text.withoutPaths }
            state.bits = state.bits?.map {
                var bit = $0
                (bit.meaning, bit.source) = (bit.meaning?.withoutPaths, bit.source?.withoutPaths)
                return bit
            }
            return state
        }
        func bare(_ entry: ECRegisterEntry) -> ECRegisterEntry {
            var entry = entry
            entry.current = bare(entry.current)
            entry.history = entry.history?.map(bare)
            return entry
        }
        var file = self
        (file.registers, file.irqs) = (registers.mapValues(bare), irqs.mapValues(bare))
        return file
    }
}

extension LibraryCitation {
    var withoutNames: LibraryCitation {
        var citation = self
        citation.by = nil
        (citation.file, citation.note) = (citation.file.withoutPaths, citation.note?.withoutPaths)
        citation.also = also?.map(\.withoutNames)
        return citation
    }
}

extension LibraryIndex {
    public var withoutNames: LibraryIndex {
        var index = self
        index.entries = entries.mapValues { var entry = $0; entry.source.by = nil; return entry }
        index.takenOut = takenOut?.mapValues { var out = $0; (out.by, out.source.by, out.reason) = (nil, nil, out.reason.withoutPaths); return out }
        index.sources = sources?.mapValues(\.withoutNames)
        index.sourceChanges = sourceChanges?.mapValues { changes in
            changes.map { var change = $0; (change.by, change.old) = (nil, change.old.withoutNames); return change }
        }
        return index
    }
}

extension LibraryHistory {
    public var withoutNames: LibraryHistory {
        var history = self
        history.versions = versions.map { var version = $0; (version.source.by, version.reason) = (nil, version.reason?.withoutPaths); return version }
        return history
    }
}
