import Foundation

/// Collects the bytes a socket delivers and hands back whole lines.
public struct LineBuffer: Equatable, Sendable {
    public let limit: Int
    private var bytes: [UInt8] = []

    public init(limit: Int = Wire.maxLineBytes) {
        self.limit = limit
    }

    /// The complete lines `chunk` finished, or nil when a line grew past the
    /// limit: the connection is then to be closed, not read further.
    public mutating func append(_ chunk: some Sequence<UInt8>) -> [String]? {
        bytes.append(contentsOf: chunk)
        var lines: [String] = []
        var start = bytes.startIndex
        while let newline = bytes[start...].firstIndex(of: UInt8(ascii: "\n")) {
            if newline > start {
                lines.append(String(bytes: bytes[start..<newline], encoding: .utf8) ?? "")
            }
            start = newline + 1
        }
        bytes.removeSubrange(..<start)
        return bytes.count > limit ? nil : lines
    }

    public var pendingBytes: Int { bytes.count }
}
