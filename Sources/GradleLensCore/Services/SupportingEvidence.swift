import Foundation

public struct SupportingEvidence: Sendable {
    public let title: String
    public let lines: [String]
    public let configurationCache: ConfigurationCacheEvidence?
    public let tests: JUnitReport?
    public let dependencyFailure: DependencyFailure?
}

public struct DependencyFailure: Sendable {
    public let line: Int
    public let missingModuleLine: Int?

    static func find(in lines: [String]) -> Self? {
        var inFailure = false
        var resolutionLine: Int?
        for (index, line) in lines.enumerated() {
            if line == "* What went wrong:" { inFailure = true; continue }
            guard inFailure else { continue }
            if line.hasPrefix("* ") || line.hasPrefix("BUILD ") {
                if resolutionLine != nil { break }
                inFailure = false
                continue
            }
            let detail = line.trimmingCharacters(in: .whitespaces)
            if detail.hasPrefix("> Could not resolve all files for configuration '") ||
                detail.hasPrefix("> Could not resolve all dependencies for configuration '") {
                resolutionLine = index + 1
            } else if let resolutionLine, detail.hasPrefix("> Could not find "),
                      lines.indices.contains(index + 1),
                      lines[index + 1].trimmingCharacters(in: .whitespaces) == "Searched in the following locations:" {
                // Keep line numbers only. Coordinates and repository locations can be private.
                return Self(line: resolutionLine, missingModuleLine: index + 1)
            }
        }
        return resolutionLine.map { Self(line: $0, missingModuleLine: nil) }
    }
}

public struct ConfigurationCacheEvidence: Sendable {
    public enum Reason: String, Sendable {
        case noEntry = "No cached configuration was available for these tasks."
        case property = "A Gradle property changed."
        case file = "A file used during configuration changed."
        case initScript = "The set of initialization scripts changed."
        case other = "Gradle could not reuse the configuration. Check the original log for the reason."
    }

    public enum Outcome: String, Sendable {
        case stored = "Stored"
        case reused = "Reused"
    }

    private var recordedOutcome: Outcome?
    private var recordedReason: Reason?
    public private(set) var conflicting = false
    public var outcome: Outcome? { conflicting ? nil : recordedOutcome }
    public var reason: Reason? { conflicting ? nil : recordedReason }

    mutating func observe(_ line: String) -> String? {
        if let result = Self.outcome(line) {
            if recordedOutcome != nil || (result == .reused && recordedReason != nil) { conflicting = true }
            recordedOutcome = result
            return "Configuration cache \(result.rawValue.lowercased())"
        }
        guard let cause = Self.reason(line) else { return nil }
        if recordedReason != nil || recordedOutcome != nil { conflicting = true }
        recordedReason = cause
        return cause.rawValue
    }

    private static func outcome(_ line: String) -> Outcome? {
        switch line {
        case "Configuration cache entry reused.": .reused
        case "Configuration cache entry stored.": .stored
        default: nil
        }
    }

    private static func reason(_ line: String) -> Reason? {
        if line.hasPrefix("Calculating task graph as no cached configuration is available for tasks: ") {
            return .noEntry
        }
        let prefix = "Calculating task graph as configuration cache cannot be reused because "
        guard line.hasPrefix(prefix) else { return nil }
        // The rest of the line can contain paths, property names or other private inputs.
        let detail = line.dropFirst(prefix.count)
        if detail.hasSuffix("' has changed.") {
            if detail.hasPrefix("Gradle property '") { return .property }
            if detail.hasPrefix("file '") { return .file }
        }
        if detail.hasPrefix("init script '"),
           detail.hasSuffix("' has been added.") || detail.hasSuffix("' has been removed.") { return .initScript }
        return .other
    }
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
        let lines = plain.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines)
        let endings = lines.filter { $0.hasPrefix("BUILD FAILED") || $0.hasPrefix("BUILD SUCCESSFUL") }
        guard endings.count == 1 else {
            throw GradleLensError.io("Choose a single run with one Gradle completion line. This file has \(endings.count).")
        }
        var evidence: [String] = []
        var cache = ConfigurationCacheEvidence()
        let dependency = endings[0].hasPrefix("BUILD FAILED") ? DependencyFailure.find(in: lines) : nil
        for (index, line) in lines.enumerated() {
            let value: String
            if line.hasPrefix("BUILD FAILED") { value = "Build failed" }
            else if line.hasPrefix("BUILD SUCCESSFUL") { value = "Build succeeded" }
            else if line.hasPrefix("> Task "), line.hasSuffix(" FAILED") {
                value = String(line.dropFirst(7).prefix(180))
            } else if index + 1 == dependency?.line { value = "Dependency resolution failed" }
            else if index + 1 == dependency?.missingModuleLine { value = "Requested module not found" }
            else if let message = cache.observe(line) { value = message }
            else if line.hasPrefix("A problem occurred evaluating") { value = "Project evaluation failed" }
            else if line == "Selection failed" { value = "Task selection failed" }
            else if line == "* What went wrong:" { value = "Gradle error details begin here" }
            else { continue }
            evidence.append("Line \(index + 1) · \(value)")
        }
        return SupportingEvidence(title: "Gradle console", lines: Array(evidence.suffix(80)), configurationCache: cache,
                                  tests: nil, dependencyFailure: dependency)
    }

    static func junit(_ text: String) throws -> SupportingEvidence {
        guard !text.localizedCaseInsensitiveContains("<!DOCTYPE"), !text.localizedCaseInsensitiveContains("<!ENTITY") else {
            throw GradleLensError.io("XML document type and entity declarations are unsupported.")
        }
        let parser = XMLParser(data: Data(text.utf8))
        let reader = TestCases()
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), reader.sawSuite else { throw GradleLensError.io("Expected a JUnit test suite.") }
        let report = JUnitReport(entries: reader.entries)
        let failures = report.entries.lazy.filter { $0.outcome == .failed }.prefix(80).map(\.qualifiedName)
        return SupportingEvidence(title: "JUnit test results", lines: Array(failures), configurationCache: nil,
                                  tests: report, dependencyFailure: nil)
    }
}

private final class TestCases: NSObject, XMLParserDelegate {
    private struct Pending {
        let name: String
        let suite: String?
        let duration: TimeInterval?
        var failed = false
        var skipped = false
        var recovered = 0
        var failedRetries = 0
    }

    private(set) var sawSuite = false
    private(set) var entries: [JUnitReport.Entry] = []
    private var suites: [String?] = []
    private var path: [String] = []
    private var current: Pending?

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        let parent = path.last
        path.append(name)
        if parent == nil && name != "testsuite" && name != "testsuites" {
            parser.abortParsing()
        } else if name == "testsuite" {
            guard parent == nil || parent == "testsuites" || parent == "testsuite" else {
                parser.abortParsing()
                return
            }
            sawSuite = true
            suites.append(attributes["name"].map { String($0.prefix(180)) })
        } else if name == "testcase" {
            guard parent == "testsuite", current == nil else {
                parser.abortParsing()
                return
            }
            let seconds = attributes["time"].flatMap(Double.init)
            let suite = attributes["classname"].map { String($0.prefix(180)) } ?? suites.last ?? nil
            current = Pending(name: String((attributes["name"] ?? "Unnamed test").prefix(180)),
                              suite: suite, duration: seconds.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil })
        } else if parent == "testcase" {
            switch name {
            case "error", "failure": current?.failed = true
            case "skipped": current?.skipped = true
            case "flakyFailure", "flakyError": current?.recovered += 1
            case "rerunFailure", "rerunError": current?.failedRetries += 1
            default: break
            }
        }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        path.removeLast()
        if name == "testsuite" { suites.removeLast() }
        guard name == "testcase", let test = current else { return }
        let outcome: JUnitReport.Entry.Outcome
        if test.failed || test.failedRetries > 0 { outcome = .failed }
        else if test.skipped { outcome = .skipped }
        else if test.recovered > 0 { outcome = .recovered }
        else { outcome = .passed }
        // Only explicit rerun elements establish retries. Duplicate test names can be independent cases.
        entries.append(.init(id: entries.count, name: test.name, suite: test.suite, duration: test.duration,
                             outcome: outcome, retries: test.failedRetries + test.recovered))
        current = nil
    }
}
