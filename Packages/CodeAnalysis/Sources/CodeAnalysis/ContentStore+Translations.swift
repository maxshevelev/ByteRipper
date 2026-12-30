import Foundation

/// The translations of the modules' descriptions: `translations/<module>.json`,
/// one record a module, each write one file under the store's lock. The English
/// they are made from is the store's own, read inside the same lock.
extension ContentStore {
    public var translationsURL: URL { root.appendingPathComponent("translations", isDirectory: true) }

    func translationsURL(_ module: SHA256Digest) -> URL {
        translationsURL.appendingPathComponent("\(module.hex).json", isDirectory: false)
    }

    /// A module's record; nil when it has none. One that cannot be read, a
    /// newer build's too, is an error: a write over it would lose it.
    public func translations(of module: SHA256Digest) throws -> ModuleTranslations? {
        let url = translationsURL(module)
        guard hasFile(url) else { return nil }
        do {
            let record = try decoder.decode(ModuleTranslations.self, from: readFile(url))
            guard record.module == module else {
                throw CodeAnalysisError.io("the record names the module \(record.module.hex)")
            }
            return record
        } catch {
            throw CodeAnalysisError.storeUnreadable(file: url.path, module: module.hex, why: "\(error)")
        }
    }

    /// The modules that have a record.
    public func translatedModules() -> [SHA256Digest] {
        contents(of: translationsURL)
            .filter { $0.pathExtension == "json" }
            .compactMap { SHA256Digest(hex: $0.deletingPathExtension().lastPathComponent) }
            .sorted { $0.hex < $1.hex }
    }

    /// The English description of a module, for every caller: that of its
    /// newest analysis, which the app and the catalogue read too.
    public func descriptionObject(of module: SHA256Digest) throws -> SHA256Digest? {
        try analysis(module: module)?.reading?.description
    }

    /// The text of a description, by its object.
    public func descriptionText(_ object: SHA256Digest) throws -> String {
        do {
            return String(decoding: try self.object(object), as: UTF8.self)
        } catch {
            throw CodeAnalysisError.storeUnreadable(file: objectURL(object).path, module: nil,
                                                    why: "a module's description: \(error)")
        }
    }

    /// The English a translation is made from now.
    public func translationSource(of module: SHA256Digest) throws -> TranslationSource {
        guard let object = try descriptionObject(of: module) else {
            throw TranslationRefusal(.noDescription, "the module has no published English description")
        }
        return try TranslationSource(description: try descriptionText(object), object: object)
    }

    /// Changes one language of a module's record. The record and the English
    /// are read inside the lock; a refusal, a dry run and a change of nothing
    /// write nothing. `change` asks for the English only when it needs it: a
    /// text can be withdrawn whatever became of the English.
    public func changeTranslation<T>(
        of module: SHA256Digest, language: String, dryRun: Bool = false,
        _ change: (inout DescriptionTranslation, () throws -> TranslationSource) throws -> T
    ) throws -> (result: T, record: ModuleTranslations) {
        try withLock {
            let before = try translations(of: module)
            var record = before ?? ModuleTranslations(module: module)
            var translation = record.languages[language] ?? DescriptionTranslation()
            let result = try change(&translation) { try translationSource(of: module) }
            record.languages[language] = translation == DescriptionTranslation() ? nil : translation
            guard !dryRun, record != before ?? ModuleTranslations(module: module) else { return (result, record) }
            if record.languages.isEmpty {
                try removeFile(translationsURL(module))
            } else {
                try placeFile(try encoder.encode(record), at: translationsURL(module))
            }
            return (result, record)
        }
    }

    /// The English texts the translations were made from, kept by a collection
    /// so that a reader can be shown what has changed since. A record that
    /// cannot be read stops the collection.
    func translationObjects() throws -> Set<SHA256Digest> {
        var named: Set<SHA256Digest> = []
        for module in translatedModules() {
            named.formUnion(try translations(of: module)?.englishObjects ?? [])
        }
        return named
    }

    /// Records of modules the store has neither an analysis nor a history of.
    /// Inside the lock.
    func dropStrayTranslations() throws {
        for module in translatedModules()
        where recipes(ofModule: module).isEmpty && !hasFile(reviewsURL.appendingPathComponent(module.hex)) {
            try removeFile(translationsURL(module))
        }
    }

    func verifyTranslations() -> [String] {
        contents(of: translationsURL).compactMap { url in
            let name = url.lastPathComponent
            guard url.pathExtension == "json",
                  let module = SHA256Digest(hex: url.deletingPathExtension().lastPathComponent) else {
                return "translations/\(name): not a module's record"
            }
            do {
                _ = try translations(of: module)
                return nil
            } catch {
                return "translations/\(name): \(error)"
            }
        }
    }

    /// What `verify` notes and does not count as damage: an earlier English
    /// text that only a translation named, and that an older build collected.
    public func remarks() -> [String] {
        translatedModules().flatMap { module in
            ((try? translations(of: module))?.englishObjects ?? []).filter { !hasObject($0) }.map(\.hex).sorted().map {
                "translations/\(module.hex).json: the earlier English text \($0) is no longer kept"
            }
        }
    }
}
