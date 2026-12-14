/// A file the user picked, already read.
public struct ToolFile: Equatable, Sendable {
    /// The file's name, without its path — what a tool-module shows and what it
    /// can build a suggested name from.
    public var name: String
    public var bytes: [UInt8]

    public init(name: String, bytes: [UInt8]) {
        self.name = name
        self.bytes = bytes
    }
}
