import Foundation

public struct SourceLocation: Hashable, Codable, Sendable {
    public let relativePath: String
    public let line: Int?
    public let column: Int?
    public let contentSHA256: String?

    public init?(
        relativePath: String,
        line: Int? = nil,
        column: Int? = nil,
        contentSHA256: String? = nil
    ) {
        guard Self.isSafeRelativePath(relativePath) else { return nil }
        if let line, !(1...1_000_000).contains(line) { return nil }
        if let column, !(1...100_000).contains(column) { return nil }
        if let contentSHA256, Data(base64Encoded: contentSHA256)?.count != 32 { return nil }
        self.relativePath = relativePath
        self.line = line
        self.column = column
        self.contentSHA256 = contentSHA256
    }

    public var displayText: String {
        switch (line, column) {
        case let (line?, column?): "\(relativePath):\(line):\(column)"
        case let (line?, nil): "\(relativePath):\(line)"
        default: relativePath
        }
    }

    public static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, path.count <= 256,
              !path.hasPrefix("/"), !path.hasPrefix("~"),
              !path.contains("\\"),
              path.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }) else {
            return false
        }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !segments.isEmpty else { return false }
        return segments.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }
}
