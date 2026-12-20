import CryptoKit
import Foundation

public struct BuildTrace: Hashable, Codable, Sendable {
    public struct Marker: Hashable, Codable, Sendable {
        public let kind: String
        public let name: String
        public let line: Int
        var isRule: Bool { ["mustRunAfter", "shouldRunAfter", "dependsOn", "finalizedBy"].contains(kind) }
    }

    public struct Script: Hashable, Codable, Sendable {
        public let file: String
        public let sha256: String
        public let markers: [Marker]

        var valid: Bool {
            guard file.range(of: #"^(?:[A-Za-z0-9_-]{1,80}/){0,8}(?:build|settings)\.gradle(?:\.kts)?\z"#, options: .regularExpression) != nil,
                  Data(base64Encoded: sha256)?.count == 32, markers.count <= 128 else { return false }
            return markers.allSatisfy { marker in
                guard (1...262145).contains(marker.line) else { return false }
                if marker.isRule {
                    return marker.name.range(of: #"^:?[A-Za-z0-9_:-]{1,120}\z"#, options: .regularExpression) != nil
                }
                return ["gradleProperty", "hasProperty", "findProperty", "property"].contains(marker.kind)
                    && BuildTrace.safeName(marker.name)
            }
        }

        public func verifiedLines(project: String, around line: Int) throws -> [String] {
            guard valid, (1...262145).contains(line) else { throw GradleLensError.io("Invalid script location.") }
            let root = URL(filePath: project, directoryHint: .isDirectory).resolvingSymlinksInPath()
            let url = root.appendingPathComponent(file)
            guard url.resolvingSymlinksInPath().path == url.path,
                  try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw GradleLensError.io("The original script is unavailable or linked.")
            }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: 262145) ?? Data()
            guard data.count <= 262144, Data(SHA256.hash(data: data)).base64EncodedString() == sha256 else {
                throw GradleLensError.io("This script has changed since capture. The current lines may no longer match this run.")
            }
            let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
            guard line <= lines.count else { throw GradleLensError.io("The recorded line is unavailable.") }
            return (max(1, line - 3)...min(lines.count, line + 9)).map { number in
                "\(number == line ? "›" : " ") \(number)   \(lines[number - 1].prefix(500))"
            }
        }
    }

    public let properties: [String]
    public let scripts: [Script]

    static func safeName(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z_][A-Za-z0-9_.-]{0,79}\z"#, options: .regularExpression) != nil
            && name.range(of: "password|passwd|credential|token|secret|signing|private|key|authorization|auth|cookie|bearer",
                          options: [.caseInsensitive, .regularExpression]) == nil
    }

    init?(properties: [String]?, scripts: [Script]?) {
        guard let properties, properties.count <= 128, properties.allSatisfy(Self.safeName),
              let scripts, scripts.count <= 66, scripts.allSatisfy(\.valid),
              Set(scripts.map(\.file)).count == scripts.count else { return nil }
        self.properties = properties
        self.scripts = scripts
    }
}

public struct TraceFinding: Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case supplied, omitted, input, script, addedRule, removedRule }
    public let kind: Kind
    public let name: String
    public let explanation: String
    public var script: BuildTrace.Script?
    public var line: Int?
    public var tasks: [String] = []
    public internal(set) var frequency: String?

    public static func compare(_ baseline: BuildDetail?, _ current: BuildDetail) -> [Self] {
        let trace = current.report?.trace
        let old = baseline?.record.projectID == current.record.projectID ? baseline?.report?.trace : nil
        var findings: [Self] = []
        func location(_ key: String, in snapshot: BuildTrace?) -> (BuildTrace.Script?, Int?) {
            for script in snapshot?.scripts ?? [] {
                if let marker = script.markers.first(where: { !$0.isRule && $0.name == key }) {
                    return (script, marker.line)
                }
            }
            return (nil, nil)
        }
        if let old, let trace {
            let previous = Set(old.properties)
            let present = Set(trace.properties)
            for name in present.symmetricDifference(previous).sorted() {
                let added = present.contains(name)
                let (script, line) = location(name, in: added ? trace : old)
                var text = added ? "New on the command line" : "No longer on the command line"
                if let script, let line {
                    let reads = script.markers.filter { !$0.isRule && $0.name == name }.map { String($0.line) }
                    let label = reads.count == 1 ? "line" : "lines"
                    text += " · \(script.file) \(label) \(reads.joined(separator: ", "))"
                    if let rule = script.markers.first(where: { $0.isRule && (line...line + 2).contains($0.line) }) {
                        text += " · Nearby \(rule.kind)(\(rule.name)) at line \(rule.line)"
                    }
                }
                findings.append(Self(kind: added ? .supplied : .omitted, name: "-P" + name, explanation: text,
                                     script: script, line: line))
            }
            for file in trace.scripts {
                guard let before = old.scripts.first(where: { $0.file == file.file }), before.sha256 != file.sha256 else { continue }
                let start = findings.count
                // Moving an identical call to another line is not a rule change.
                if before.markers.count < 128 && file.markers.count < 128 {
                    for (source, other, added) in [(file, before, true), (before, file, false)] {
                        var pool = other.markers.filter(\.isRule)
                        for marker in source.markers where marker.isRule {
                            if let index = pool.firstIndex(where: { $0.name == marker.name && $0.kind == marker.kind }) {
                                pool.remove(at: index)
                                continue
                            }
                            findings.append(Self(kind: added ? .addedRule : .removedRule,
                                name: "\(added ? "Added" : "Removed") \(marker.kind)(\(marker.name))",
                                explanation: "Text match in \(source.file) at line \(marker.line)",
                                script: source, line: marker.line))
                        }
                    }
                }
                if findings.count == start {
                    findings.append(Self(kind: .script, name: file.file, explanation: "File contents changed. No specific rule change identified."))
                }
            }
        }
        var inputs: [String: Set<String>] = [:]
        for task in current.report?.tasks ?? [] {
            for name in task.changedInputs ?? [] { inputs[name, default: []].insert(task.path) }
        }
        for name in inputs.keys.sorted() {
            let paths = inputs[name, default: []].sorted()
            let (script, line) = location(name, in: trace)
            var text = paths.prefix(3).joined(separator: ", ")
            if paths.count > 3 { text += " and \(paths.count - 3) more" }
            if let script, let line { text += " · Same name at \(script.file) line \(line)" }
            findings.append(Self(kind: .input, name: "Gradle reported a change to input “\(name)”",
                                 explanation: text, script: script, line: line, tasks: paths))
        }
        return findings
    }
}
