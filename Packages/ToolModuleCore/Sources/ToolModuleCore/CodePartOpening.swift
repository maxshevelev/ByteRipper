import CodeAnalysis
import PartCodec

/// Opening a module's bytes together with a stored code analysis
/// (`Design/CODE_PANEL_PLAN.md`). A separate protocol, like `UEFIPartOpening`:
/// a host that can only open a plain part is still a host, and the tool-module
/// that needs the code pane says so rather than making every test double
/// implement it.
///
/// The codec is the read-only part: the panel shows the module's bytes and
/// refuses to put edits back. The manifest names the analysis and its recipe;
/// where the panel goes is the app's business.
@MainActor public protocol CodePartOpening: AnyObject {
    /// Opens the panel at `location` — a function, an instruction — or, when
    /// a Code panel of the same module is already open over the same dump,
    /// raises that one and goes there. `dependencies` is the module's
    /// dependency expression, read from its firmware file with the GUIDs
    /// named: "" when the file has none, nil when no file holds the module.
    func openCode(named name: String, linkedTo source: Range<UInt64>,
                  manifest: AnalysisManifest, artifact: CodeArtifact,
                  codec: any PartCodec,
                  dependencies: DependencyOutline?, at location: CodeLocation?)
}
