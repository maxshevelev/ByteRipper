import AgentKit
import CodeAnalysis
import Foundation
import GhidraHost
import UEFIImage
import UEFITool

/// `ghidra_create` by a node of an open dump, or by `module` for one with a
/// project already (`Design/SERVER_HEADLESS_PLAN.md` §4.1): the node's body
/// is read from the document's tree and its bytes go to Ghidra.
///
/// Both hosts serve the shared Ghidra tools without their `ghidra_create` by
/// base64 and with this one in its place — two tools of one name in one list
/// is a defect, so `tools` replaces rather than adds.
public enum GhidraNodeOpen {
    /// `GhidraTools`' list over `backend`, its `ghidra_create` this one.
    ///
    /// - Parameters:
    ///   - description: what the tool says — where Ghidra runs is the host's
    ///     to say.
    ///   - document: what the schema says of the `document` argument.
    public static func tools(backend: GhidraBackend, documents: any AgentDocumentSet,
                             description: String, document: String) -> [AgentTool] {
        GhidraTools.tools(backend: backend, includeOpenByImage: false).map { tool in
            tool.name == "ghidra_create"
                ? self.tool(backend: backend, documents: documents, description: description, document: document)
                : tool
        }
    }

    public static func tool(backend: GhidraBackend, documents: any AgentDocumentSet,
                            description: String, document: String) -> AgentTool {
        AgentTool(
            name: "ghidra_create",
            title: "Create a module in Ghidra",
            description: description,
            inputSchema: AgentSchema.object([
                "document": AgentSchema.string(document),
                "node": AgentSchema.string("The PE32 or TE image node, e.g. \"0.6.4.0.0.199.3\" — or a node holding an ITE EC firmware image, made a module of kind EC."),
                "name": AgentSchema.string("What to call the module. Default: the file it is in."),
                "module": AgentSchema.string("Or a module already opened, by its SHA-256.")
            ]),
            annotations: AgentTool.Annotations(readOnly: false, idempotent: true)
        ) { call in
            let arguments = call.arguments
            // One way to name the module, as the schema says "or": the other
            // was read past without a word.
            if arguments.has("node"), arguments.has("module") {
                throw AgentToolError("Give `node` (with its `document`), or `module`, not both.")
            }
            if arguments.has("module"), arguments.has("document") || arguments.has("name") {
                throw AgentToolError("A module opened by `module` has its name and its document already: "
                    + "give `module` alone.")
            }
            if let node = try arguments.optionalString("node") {
                let found = try await self.image(node: node, document: try arguments.optionalString("document"),
                                                 in: documents)
                let chosen = try arguments.optionalString("name") ?? found.name
                // Where the bytes came from, for the catalogue (§20.2): the
                // dump's SHA-256 and, the first time, its composition.
                let origin = await GhidraCatalogOrigin.origin(of: found.document, image: found.image)
                let answer = try await GhidraTools.answer {
                    let hello = try await backend.openImage(found.image, name: chosen,
                                                            document: found.document.label.isEmpty
                                                                ? found.document.id : found.document.label,
                                                            node: node, origin: origin)
                    if let origin { await GhidraCatalogOrigin.delivered(origin) }
                    return await GhidraTools.opened(hello, module: GhidraHost.moduleDigest(of: found.image),
                                                    backend: backend)
                }
                // The answer says which document it read and carries its disk
                // mark, as a query's does: an agent calls `documents` once and
                // works in `uefi_tree`, `read` and `ghidra_create` after, so
                // that is where it has to see the mark
                // (`Design/SERVER_HEADLESS_PLAN.md` decision 9).
                return ToolQueryTools.stamped(answer, with: found.document)
            }
            let module = try GhidraTools.module(arguments)
            return try await GhidraTools.answer {
                await GhidraTools.opened(try await backend.openModule(module), module: module, backend: backend)
            }
        }
    }

    /// The node's image bytes, a name for the module — the file it is in —
    /// and the document they were read from.
    @MainActor
    static func image(node text: String, document id: String?,
                      in documents: any AgentDocumentSet) async throws -> (image: Data, name: String,
                                                                          document: any AgentDocument) {
        let document = try documents.resolve(id)
        let found = try await UEFIAgentNodeData.bytes(document.readHost(), node: text, part: .body)
        guard let bytes = found.reader.bytes(found.range), bytes.count == found.range.count else {
            throw AgentToolError("The bytes of node \(text) could not be read.")
        }
        let image = Data(bytes)
        guard TEImageSignature.isImage(image) else {
            throw AgentToolError("Node \(text) is not a PE32 or TE image, nor an EC firmware image: `uefi_find` with "
                + "name \"PE32 image\" or \"TE image\" lists those.")
        }
        // An EC image is named by its version string: the node it sits in is
        // a region or padding, not a file.
        if let name = GhidraHost.ecModuleName(image) { return (image, name, document) }
        var above: [UEFINode] = []
        var path = found.node.id.path
        while path.count > 1 {
            path.removeLast()
            guard let node = found.tree.node(NodeID(path)) else { break }
            above.append(node)
        }
        return (image, moduleName(of: found.node, above: above, tree: found.tree), document)
    }

    /// The name a module gets: its FFS file's, read through every section the
    /// image sits in — a compressed one included, whose name is the kind of
    /// section and not the module's (FatPei came out as `LZMA-section`). The
    /// node's label when no file holds it. `above` is nearest first.
    @MainActor
    static func moduleName(of node: UEFINode, above: [UEFINode], tree: LazyUEFITree? = nil) -> String {
        let file = above.first { $0.kind == .file }
        let named = file.flatMap { file in
            UEFITreeDisplay.ownName(of: file) ?? (file.name.isEmpty ? nil : file.name)
        }
        let label = named ?? {
            let text = UEFIAgentQueries.label(of: node, in: tree)
            return text.components(separatedBy: " in ").last ?? text
        }()
        let name = String(label.unicodeScalars.map {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII || "._-".unicodeScalars.contains($0)
                ? Character($0) : "-"
        })
        return name.isEmpty ? "module" : name
    }
}

/// Whether bytes start as an image Ghidra can be given.
public enum TEImageSignature {
    /// A PE (MZ), a TE (VZ), or an EC firmware image of a family
    /// `GhidraHost` knows.
    public static func isImage(_ data: Data) -> Bool {
        GhidraHost.isModuleImage(data)
    }
}
