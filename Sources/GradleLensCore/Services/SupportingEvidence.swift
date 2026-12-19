import Foundation

public struct SupportingEvidence: Sendable {
    public let title: String
    public let lines: [String]
}

public actor SupportingEvidenceReader {
    public init() {}

    public func read(_ url: URL) throws -> SupportingEvidence {
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, size <= 4 * 1024 * 1024 else {
            throw GradleLensError.io("Select one UTF-8 log or JUnit XML file under 4 MB.")
        }
        let text = try String(contentsOf: url, encoding: .utf8)
        if url.pathExtension.lowercased() == "xml" { return try Self.junit(text) }
        return try Self.log(text)
    }

    static func log(_ text: String) throws -> SupportingEvidence {
        let plain = text.replacingOccurrences(of: #"\x1B\[[0-9;?]*[ -/]*[@-~]"#, with: "", options: .regularExpression)
        let lines = plain.components(separatedBy: .newlines)
        let endings = lines.filter { $0.hasPrefix("BUILD FAILED") || $0.hasPrefix("BUILD SUCCESSFUL") }
        guard endings.count == 1 else {
            throw GradleLensError.io("Choose a single run with one Gradle completion line. This file has \(endings.count).")
        }
        var evidence: [String] = []
        for (index, line) in lines.enumerated() {
            let value: String
            if line.hasPrefix("BUILD FAILED") { value = "Build failed" }
            else if line.hasPrefix("BUILD SUCCESSFUL") { value = "Build succeeded" }
            else if line.hasPrefix("> Task "), line.hasSuffix(" FAILED") {
                value = String(line.dropFirst(7).prefix(180))
            } else if line == "Configuration cache entry reused." { value = "Configuration cache reused" }
            else if line == "Configuration cache entry stored." { value = "Configuration cache stored" }
            else if line.hasPrefix("A problem occurred evaluating") { value = "Project evaluation failed" }
            else if line == "Selection failed" { value = "Task selection failed" }
            else if line == "* What went wrong:" { value = "Gradle error details begin here" }
            else { continue }
            evidence.append("Line \(index + 1) · \(value)")
        }
        return SupportingEvidence(title: "Gradle console", lines: Array(evidence.suffix(80)))
    }

    static func junit(_ text: String) throws -> SupportingEvidence {
        guard !text.localizedCaseInsensitiveContains("<!DOCTYPE"), !text.localizedCaseInsensitiveContains("<!ENTITY") else {
            throw GradleLensError.io("XML document type and entity declarations are unsupported.")
        }
        let parser = XMLParser(data: Data(text.utf8))
        let reader = TestCases()
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), reader.suite else { throw GradleLensError.io("Expected a JUnit test suite.") }
        return SupportingEvidence(title: "\(reader.count) test cases · \(reader.failed) with failures or errors",
                                  lines: reader.lines)
    }
}

private final class TestCases: NSObject, XMLParserDelegate {
    var suite = false
    var count = 0
    var failed = 0
    var lines: [String] = []
    private var current: String?

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        if name == "testsuite" { suite = true }
        if name == "testcase" {
            count += 1
            current = String([attributes["classname"], attributes["name"]].compactMap { $0 }.joined(separator: ".").prefix(180))
        }
        if (name == "error" || name == "failure"), let current {
            failed += 1
            if lines.count < 80 { lines.append(current) }
            self.current = nil
        }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if name == "testcase" { current = nil }
    }
}
