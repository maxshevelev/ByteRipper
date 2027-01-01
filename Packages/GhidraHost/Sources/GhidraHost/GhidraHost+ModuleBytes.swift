import CodeAnalysis
import ECImage
import Foundation

/// The module's bytes for the store's code index, which reads a table's
/// values from them. A module created since the store keeps them has them
/// from its creation; one made before gets them from its program here — an
/// EC module as its flash block reads back, any other as the file Ghidra
/// imported. A TE image was imported as the PE it stands for: those bytes
/// are not the module's, and are not kept.
extension GhidraHost {
    /// Gives the store the module's bytes from its program when it lacks
    /// them. Nothing is lost when it cannot: the index reads without them,
    /// and is made again once they arrive.
    func keepModuleBytes(_ module: SHA256Digest) async {
        guard (try? await writer.keepsModuleBytes(module)) == false,
              let bytes = try? await programModuleBytes(module), SHA256Digest(data: bytes) == module else { return }
        try? await writer.writeModuleBytes(bytes, module: module)
    }

    /// The module's bytes as its program holds them; nil when they do not
    /// read back as the module.
    func programModuleBytes(_ module: SHA256Digest, second: Bool = false) async throws -> Data? {
        let project = self.project(module)
        guard project.exists else { return nil }
        let state = try project.state()
        beginCall(module)
        defer { endCall(module) }
        let record = try await owner(of: module, second: second)
        // An 8051 program holds its banks as overlays, not the image in one
        // block: its bytes are the ones the store keeps from the create.
        if Self.ecFamily(state)?.architecture == .i8051 { return nil }
        if state.module.kind == "EC", let facts = state.module.ec {
            let read = try await Self.call(record.port, "GET", "/v1/ec/image").data
            guard let object = try JSONSerialization.jsonObject(with: read) as? [String: Any],
                  let text = object["base64"] as? String, let image = Data(base64Encoded: text) else { return nil }
            let firmware = try Self.ecFirmware(image: image, facts: facts)
            return firmware.sha256 == module.hex ? firmware.image : nil
        }
        let read = try await Self.call(record.port, "GET", "/v1/source/bytes").data
        guard let object = try JSONSerialization.jsonObject(with: read) as? [String: Any],
              let text = object["base64"] as? String, let bytes = Data(base64Encoded: text) else { return nil }
        return SHA256Digest(data: bytes) == module ? bytes : nil
    }
}
