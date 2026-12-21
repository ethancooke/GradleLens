import Foundation
import Testing
@testable import GradleLensCore

@Suite("Private diagnostics")
struct PrivateDiagnosticsTests {
    @Test("Default policy is off and each kind opts in independently")
    func defaultPolicyOffAndIndependentOptIn() async throws {
        let defaults = PrivateDiagnosticsPolicy.defaultOff
        #expect(defaults.captureConsoleOutput == false)
        #expect(defaults.captureAssertions == false)
        #expect(defaults.captureStackTraces == false)
        #expect(defaults.searchableLineLinksEnabled == false)
        #expect(defaults.anyEnabled == false)
        #expect(defaults.effectiveSearchableLineLinksEnabled == false)

        let store = try PrivateDiagnosticsStore.inMemory()
        let runID = UUID()
        let projectID = "/Users/dev/sample"

        for kind in DiagnosticKind.allCases {
            let entry = try await store.ingest(
                rawText: "sample line",
                kind: kind,
                runID: runID,
                projectID: projectID,
                policy: defaults
            )
            #expect(entry == nil)
        }
        #expect(try await store.totalBytes() == 0)
        #expect(try await store.entries(forRunID: runID).isEmpty)

        let assertionOnly = PrivateDiagnosticsPolicy(captureAssertions: true)
        let consoleResult = try await store.ingest(
            rawText: "console output",
            kind: .consoleOutput,
            runID: runID,
            projectID: projectID,
            policy: assertionOnly
        )
        let stackResult = try await store.ingest(
            rawText: "stack frame",
            kind: .stackTrace,
            runID: runID,
            projectID: projectID,
            policy: assertionOnly
        )
        let assertionResult = try await store.ingest(
            rawText: "expected 1 but got 2",
            kind: .assertion,
            runID: runID,
            projectID: projectID,
            policy: assertionOnly
        )

        #expect(consoleResult == nil)
        #expect(stackResult == nil)
        #expect(assertionResult != nil)
        #expect(try await store.entries(forRunID: runID).count == 1)
    }

    @Test("Seeded secrets stay out of entries, SQLite bytes, search, and exports")
    func seededSecretsNeverPersistOrExport() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gradlelens-private-diag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("private_diagnostics.sqlite")
        let store = try PrivateDiagnosticsStore(databaseURL: dbURL)
        let runID = UUID()
        let projectID = "/Users/ethancooke/private-workspace/my-service"

        let policy = PrivateDiagnosticsPolicy(
            captureConsoleOutput: true,
            captureAssertions: true,
            captureStackTraces: true,
            retentionDays: 7,
            searchableLineLinksEnabled: true
        )

        let rawDiagnostic = """
            Build failed while connecting to internal registry
            password=SUPER_SECRET_PASS_99
            ./gradlew assemble -PapiToken=TOK_ABC_777
            Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjMifQ.SIG_SECRET_XYZ
            Fetching https://alice:hunter2@private.corp.example/maven?token=QUERY_SECRET
            token=ghp_1234567890abcdef1234567890abcdef1234
            aws=AKIAIOSFODNN7EXAMPLE
            -----BEGIN RSA PRIVATE KEY-----
            MIIE_SECRET_KEY_BODY
            -----END RSA PRIVATE KEY-----
            Failed compiling /Users/ethancooke/secret-repo/file.kt
            """

        let forbiddenSubstrings = [
            "SUPER_SECRET_PASS_99",
            "TOK_ABC_777",
            "eyJhbGciOiJIUzI1NiJ9",
            "SIG_SECRET_XYZ",
            "hunter2",
            "alice:hunter2",
            "QUERY_SECRET",
            "ghp_1234567890abcdef1234567890abcdef1234",
            "AKIAIOSFODNN7EXAMPLE",
            "MIIE_SECRET_KEY_BODY",
            "/Users/ethancooke",
        ]

        let preview = DiagnosticRedactor.preview(rawDiagnostic, maxBytes: policy.maxBytesPerEntry)
        #expect(preview.categoriesRedacted.contains(.credentials))
        #expect(preview.categoriesRedacted.contains(.bearerToken))
        #expect(preview.categoriesRedacted.contains(.urlCredentials))
        #expect(preview.categoriesRedacted.contains(.cloudOrApiToken))
        #expect(preview.categoriesRedacted.contains(.privateKey))
        #expect(preview.categoriesRedacted.contains(.homePath))

        let inserted = try await store.ingest(
            rawText: rawDiagnostic,
            kind: .consoleOutput,
            runID: runID,
            projectID: projectID,
            policy: policy
        )
        let entry = try #require(inserted)

        let fetched = try await store.entries(forRunID: runID)
        #expect(fetched.count == 1)

        let searchMatches = try await store.search(query: "REDACTED", projectID: projectID, policy: policy)
        #expect(!searchMatches.isEmpty)
        let buildMatches = try await store.search(query: "Build failed", projectID: projectID, policy: policy)
        #expect(buildMatches.count == 1)

        let exportedData = try await store.exportJSON(forRunID: runID)
        let exportedString = String(decoding: exportedData, as: UTF8.self)
        #expect(!exportedString.contains("/Users/ethancooke"))
        #expect(exportedString.contains("\"projectID\" : \"my-service\""))

        var rawDatabaseBytes = Data()
        for suffix in ["", "-wal", "-shm"] {
            let candidate = URL(fileURLWithPath: dbURL.path + suffix)
            if let data = try? Data(contentsOf: candidate) {
                rawDatabaseBytes.append(data)
            }
        }
        #expect(!rawDatabaseBytes.isEmpty)

        let entryLinesText = entry.searchableLines.map(\.lineText).joined(separator: "\n")
        let fetchedText = fetched.map(\.redactedText).joined(separator: "\n")
        let searchText = (searchMatches + buildMatches).map(\.lineText).joined(separator: "\n")

        for secret in forbiddenSubstrings {
            let secretData = Data(secret.utf8)
            #expect(!preview.redactedText.contains(secret), "Preview leaked secret")
            #expect(!entry.redactedText.contains(secret), "Inserted entry leaked secret")
            #expect(!entryLinesText.contains(secret), "Entry line links leaked secret")
            #expect(!fetchedText.contains(secret), "Fetched entry leaked secret")
            #expect(!searchText.contains(secret), "Search results leaked secret")
            #expect(!exportedString.contains(secret), "Exported JSON leaked secret")
            #expect(rawDatabaseBytes.range(of: secretData) == nil, "Raw SQLite file leaked secret")
        }

        let unsafeEntry = RedactedDiagnosticEntry(
            id: UUID(),
            runID: runID,
            projectID: "/Users/ethancooke/another-repo",
            kind: .assertion,
            capturedAt: .now,
            expiresAt: nil,
            redactedText: "password=SUPER_SECRET_PASS_99 at /Users/ethancooke/file.kt",
            redactionCount: 0,
            wasTruncated: false,
            byteCount: 55,
            searchableLines: [
                RedactedLineLink(
                    entryID: UUID(),
                    runID: runID,
                    kind: .assertion,
                    lineNumber: 1,
                    lineText: "token=ghp_1234567890abcdef1234567890abcdef1234"
                )
            ]
        )
        let sanitized = unsafeEntry.sanitizedForExport()
        #expect(sanitized.projectID == "another-repo")
        #expect(!sanitized.redactedText.contains("SUPER_SECRET_PASS_99"))
        #expect(!sanitized.redactedText.contains("/Users/ethancooke"))
        #expect(!sanitized.searchableLines[0].lineText.contains("ghp_"))
    }

    @Test("Redacts additional credential, query string, and API token shapes")
    func additionalRedactionPatterns() {
        let input = """
            passwd: my_passwd_value
            credential=cred_value_1
            signingKey=sign_value_1
            privateKey=priv_value_1
            api_key=key_value_1
            client_secret=client_value_1
            auth=raw_auth_1
            cookie=sessionid=xyz
            https://api.example.com/v1/items?token=tok1&key=k2
            https://docs.example.com/guide?page=2
            author=Jane
            openai=sk-abcdefghijklmnopqrstuvwx
            google=AIzaSyDaGmWKa4JsXZ-HjGw7ISLn_3namBGewQe
            pat=github_pat_11AAAAAA0123456789abcdef_XYZ
            """

        let preview = DiagnosticRedactor.preview(input, maxBytes: 4096)
        for secret in [
            "my_passwd_value",
            "cred_value_1",
            "sign_value_1",
            "priv_value_1",
            "key_value_1",
            "client_value_1",
            "raw_auth_1",
            "sessionid=xyz",
            "tok1",
            "k2",
            "sk-abcdefghijklmnopqrstuvwx",
            "AIzaSyDaGmWKa4JsXZ-HjGw7ISLn_3namBGewQe",
            "github_pat_11AAAAAA0123456789abcdef_XYZ",
        ] {
            #expect(!preview.redactedText.contains(secret))
        }
        #expect(preview.redactedText.contains("https://docs.example.com/guide?page=2"))
        #expect(preview.redactedText.contains("author=Jane"))
        #expect(preview.redactedText.contains("[REDACTED_QUERY]"))
    }

    @Test("Size bounds truncate entries and evict oldest rows")
    func sizeBoundsAndEviction() async throws {
        let store = try PrivateDiagnosticsStore.inMemory()
        let runID = UUID()
        let policy = PrivateDiagnosticsPolicy(
            captureConsoleOutput: true,
            maxBytesPerEntry: 1_024,
            maxTotalBytes: 65_536
        )

        let oversized = String(repeating: "a", count: 1_500) + " password=TAIL_SECRET_VALUE"
        let truncated = try #require(
            try await store.ingest(
                rawText: oversized,
                kind: .consoleOutput,
                runID: runID,
                projectID: "proj",
                policy: policy,
                now: Date(timeIntervalSince1970: 1_000)
            )
        )
        #expect(truncated.wasTruncated == true)
        #expect(truncated.byteCount <= policy.maxBytesPerEntry)
        #expect(!truncated.redactedText.contains("TAIL_SECRET_VALUE"))

        try await store.purgeAll()

        let base = Date(timeIntervalSince1970: 10_000)
        for index in 0..<80 {
            let line = "entry-\(index) " + String(repeating: "x", count: 1_000)
            _ = try await store.ingest(
                rawText: line,
                kind: .consoleOutput,
                runID: runID,
                projectID: "proj",
                policy: policy,
                now: base.addingTimeInterval(TimeInterval(index))
            )
        }

        let storedBytes = try await store.totalBytes()
        #expect(storedBytes <= policy.maxTotalBytes)

        let remaining = try await store.entries(forRunID: runID)
        #expect(!remaining.isEmpty)
        #expect(remaining.last?.redactedText.hasPrefix("entry-79") == true)
        #expect(remaining.first?.redactedText.hasPrefix("entry-0") == false)

        let utf8Boundary = DiagnosticRedactor.preview(
            String(repeating: "e\u{0301}", count: 700),
            maxBytes: 1_024
        )
        #expect(utf8Boundary.wasTruncated == true)
        #expect(utf8Boundary.storedBytes <= 1_024)
    }

    @Test("Retention expiry and explicit removal operations work")
    func retentionAndRemoval() async throws {
        let store = try PrivateDiagnosticsStore.inMemory()
        let runA = UUID()
        let runB = UUID()
        let t0 = Date(timeIntervalSince1970: 100_000)

        let oneDay = PrivateDiagnosticsPolicy(captureConsoleOutput: true, retentionDays: 1)
        let sessionOnly = PrivateDiagnosticsPolicy(captureConsoleOutput: true, retentionDays: 0)

        let expiredEntry = try #require(
            try await store.ingest(
                rawText: "old line",
                kind: .consoleOutput,
                runID: runA,
                projectID: "project-a",
                policy: oneDay,
                now: t0
            )
        )
        let freshEntry = try #require(
            try await store.ingest(
                rawText: "fresh line",
                kind: .consoleOutput,
                runID: runA,
                projectID: "project-a",
                policy: oneDay,
                now: t0.addingTimeInterval(86_400)
            )
        )
        let sessionEntry = try #require(
            try await store.ingest(
                rawText: "session line",
                kind: .consoleOutput,
                runID: runB,
                projectID: "project-b",
                policy: sessionOnly,
                now: t0
            )
        )
        #expect(sessionEntry.expiresAt == nil)

        let purged = try await store.purgeExpired(now: t0.addingTimeInterval(86_401))
        #expect(purged == 1)
        let runAAfterPurge = try await store.entries(forRunID: runA)
        #expect(runAAfterPurge.map(\.id) == [freshEntry.id])
        #expect(!runAAfterPurge.contains(where: { $0.id == expiredEntry.id }))

        try await store.remove(id: freshEntry.id)
        #expect(try await store.entries(forRunID: runA).isEmpty)

        _ = try await store.ingest(
            rawText: "project b extra",
            kind: .consoleOutput,
            runID: runB,
            projectID: "project-b",
            policy: oneDay,
            now: t0.addingTimeInterval(90_000)
        )
        try await store.removeAll(forRunID: runB)
        #expect(try await store.entries(forRunID: runB).isEmpty)

        _ = try await store.ingest(
            rawText: "project c",
            kind: .consoleOutput,
            runID: runA,
            projectID: "project-c",
            policy: oneDay,
            now: t0.addingTimeInterval(90_000)
        )
        try await store.removeAll(forProjectID: "project-c")
        #expect(try await store.totalBytes() == 0)

        _ = try await store.ingest(
            rawText: "to purge all",
            kind: .consoleOutput,
            runID: runA,
            projectID: "project-d",
            policy: oneDay,
            now: t0.addingTimeInterval(90_000)
        )
        try await store.purgeAll()
        #expect(try await store.totalBytes() == 0)
    }

    @Test("Searchable line links require opt-in and return redacted line numbers")
    func searchableLineLinksGate() async throws {
        let store = try PrivateDiagnosticsStore.inMemory()
        let runID = UUID()
        let projectID = "proj-search"

        let text = """
            line one harmless
            line two password=SECRET_ON_LINE_TWO
            line three target failure here
            """

        let linksOff = PrivateDiagnosticsPolicy(
            captureConsoleOutput: true,
            searchableLineLinksEnabled: false
        )
        let entryWithoutLinks = try #require(
            try await store.ingest(
                rawText: text,
                kind: .consoleOutput,
                runID: runID,
                projectID: projectID,
                policy: linksOff
            )
        )
        #expect(entryWithoutLinks.searchableLines.isEmpty)
        #expect(try await store.search(query: "target", projectID: projectID, policy: linksOff).isEmpty)

        let linksOnWithoutCategories = PrivateDiagnosticsPolicy(
            captureConsoleOutput: false,
            captureAssertions: false,
            captureStackTraces: false,
            searchableLineLinksEnabled: true
        )
        #expect(linksOnWithoutCategories.effectiveSearchableLineLinksEnabled == false)
        #expect(
            try await store.search(
                query: "target",
                projectID: projectID,
                policy: linksOnWithoutCategories
            ).isEmpty
        )

        let linksOn = PrivateDiagnosticsPolicy(
            captureConsoleOutput: true,
            searchableLineLinksEnabled: true
        )
        // Entry ingested while searchable line links were off stays unindexed.
        #expect(try await store.search(query: "target", projectID: projectID, policy: linksOn).isEmpty)

        let entryWithLinks = try #require(
            try await store.ingest(
                rawText: text,
                kind: .consoleOutput,
                runID: runID,
                projectID: projectID,
                policy: linksOn
            )
        )
        #expect(entryWithLinks.searchableLines.count == 3)

        let targetHits = try await store.search(query: "target failure", projectID: projectID, policy: linksOn)
        #expect(targetHits.count == 1)
        #expect(targetHits[0].lineNumber == 3)

        let redactedHits = try await store.search(query: "REDACTED", projectID: projectID, policy: linksOn)
        #expect(redactedHits.count == 1)
        #expect(redactedHits[0].lineNumber == 2)
        #expect(!redactedHits[0].lineText.contains("SECRET_ON_LINE_TWO"))
    }
}
