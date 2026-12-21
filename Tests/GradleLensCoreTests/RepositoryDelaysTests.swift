import Foundation
import Testing
@testable import GradleLensCore

@Suite("Repository delays")
struct RepositoryDelaysTests {
    private func fixtureData(_ name: String) throws -> Data {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
            .appendingPathComponent("\(name).json")
        return try Data(contentsOf: url)
    }

    @Test("Parses offline replay fixture and strips credentials, query strings, and private hosts")
    func parsesOfflineReplayFixtureAndRedactsSecrets() throws {
        let rawData = try fixtureData("repo-delays-offline")
        let report = try RepositoryDelayParser.parse(jsonData: rawData)

        #expect(report.schemaVersion == 1)
        #expect(report.coverage == .observed)
        #expect(report.totalRequests == 6)
        #expect(report.totalFailures == 2)
        #expect(abs(report.totalDuration - 7.50) < 0.0001)
        #expect(report.totalTransferBytes == 399_872)
        #expect(report.redactedPrivateAddressCount == 2)
        #expect(report.redactedCredentialCount == 2)
        #expect(report.redactedQueryCount == 2)

        #expect(report.summaries.count == 3)
        // Sorted by totalDuration descending: private repo (6.25s), Maven Central (0.76s), Google Maven (0.49s).
        #expect(report.summaries[0].repositoryLabel == RepositoryAddressSanitizer.privateLabel)
        #expect(report.summaries[0].isPrivateRepository)
        #expect(report.summaries[0].requestCount == 2)
        #expect(report.summaries[0].failureCount == 2)
        #expect(abs(report.summaries[0].totalDuration - 6.25) < 0.0001)
        #expect(report.summaries[0].p50Duration.map { abs($0 - 3.125) < 0.0001 } == true)
        #expect(report.summaries[0].totalTransferBytes == 512)
        #expect(report.summaries[0].failuresByOutcome == [.timeout: 1, .serverError: 1])

        #expect(report.summaries[1].repositoryLabel == "repo.maven.apache.org")
        #expect(!report.summaries[1].isPrivateRepository)
        #expect(report.summaries[1].requestCount == 2)
        #expect(report.summaries[1].failureCount == 0)
        #expect(abs(report.summaries[1].totalDuration - 0.76) < 0.0001)
        #expect(report.summaries[1].totalTransferBytes == 266_240)

        #expect(report.summaries[2].repositoryLabel == "dl.google.com")
        #expect(!report.summaries[2].isPrivateRepository)
        #expect(report.summaries[2].requestCount == 2)
        #expect(report.summaries[2].failureCount == 0)
        #expect(abs(report.summaries[2].totalDuration - 0.49) < 0.0001)
        #expect(report.summaries[2].totalTransferBytes == 133_120)

        let encoded = try JSONEncoder().encode(report)
        let encodedText = String(decoding: encoded, as: UTF8.self)
        let roundTripped = try JSONDecoder().decode(RepositoryDelayReport.self, from: encoded)
        #expect(roundTripped == report)

        let forbiddenTokens = [
            "buildbot",
            "TOP_SECRET_PASS",
            "artifactory.corp.internal",
            "QUERY_KEY_999",
            "?apiKey",
            "apiKey=",
        ]
        for token in forbiddenTokens {
            #expect(!encodedText.contains(token), Comment(rawValue: "Encoded report leaked '\(token)'"))
            for event in report.events {
                #expect(!event.repositoryLabel.contains(token))
            }
            for summary in report.summaries {
                #expect(!summary.repositoryLabel.contains(token))
            }
        }
    }

    @Test("Sanitizer handles public hosts, private hosts, IPs, localhost, credentials, queries, and fragments")
    func sanitizerCoversEdgeCases() {
        for host in RepositoryPrivacyPolicy.publicRepositoryHosts {
            let res = RepositoryAddressSanitizer.sanitize("https://\(host)/maven2/org/foo.jar")
            #expect(res.label == host)
            #expect(!res.isPrivate)
            #expect(!res.redactedCredentials)
            #expect(!res.redactedQuery)
        }

        let publicUpperDot = RepositoryAddressSanitizer.sanitize(
            "https://user:pass@REPO.MAVEN.APACHE.ORG.:443/maven2/a.pom?token=abc#frag"
        )
        #expect(publicUpperDot.label == "repo.maven.apache.org")
        #expect(!publicUpperDot.isPrivate)
        #expect(publicUpperDot.redactedCredentials)
        #expect(publicUpperDot.redactedQuery)

        let publicDisallowed = RepositoryAddressSanitizer.sanitize(
            "https://repo.maven.apache.org/maven2/a.pom",
            policy: RepositoryPrivacyPolicy(allowPublicRepositoryHosts: false, allowPrivateRepositoryHosts: false)
        )
        #expect(publicDisallowed.label == RepositoryAddressSanitizer.redactedPublicLabel)
        #expect(!publicDisallowed.isPrivate)

        let privateInputs = [
            "http://10.0.0.5:8081/repository/internal/",
            "http://[::1]:8080/repo",
            "fe80::1",
            "http://localhost:9000/maven",
            "https://nexus.internal/content/groups/public",
            "https://cache.local/maven",
            "https://artifacts.corp/maven",
            "https://repo.maven.apache.org.evil.internal/maven2",
            "file:///Users/developer/.m2/repository",
            "not a valid url :::",
            "",
        ]
        for input in privateInputs {
            let res = RepositoryAddressSanitizer.sanitize(input)
            #expect(res.label == RepositoryAddressSanitizer.privateLabel, Comment(rawValue: "Expected redaction for '\(input)'"))
            #expect(res.isPrivate)
        }

        let multiAt = RepositoryAddressSanitizer.sanitize("https://alice@corp:p@ss@artifactory.corp.internal/repo?k=1")
        #expect(multiAt.label == RepositoryAddressSanitizer.privateLabel)
        #expect(multiAt.isPrivate)
        #expect(multiAt.redactedCredentials)
        #expect(multiAt.redactedQuery)

        let privateAllowed = RepositoryAddressSanitizer.sanitize(
            "https://buildbot:SECRET@artifactory.corp.internal:8443/repo/a.jar?token=123",
            policy: RepositoryPrivacyPolicy(allowPublicRepositoryHosts: true, allowPrivateRepositoryHosts: true)
        )
        #expect(privateAllowed.label == "artifactory.corp.internal")
        #expect(privateAllowed.isPrivate)
        #expect(privateAllowed.redactedCredentials)
        #expect(privateAllowed.redactedQuery)
    }

    @Test("Rejects unsupported schema version, negative durations, negative bytes, and invalid HTTP status")
    func rejectsInvalidPayloadsWithoutLeakingSecrets() {
        let payloads: [(String, String)] = [
            (
                "unsupported schema",
                #"{"schemaVersion":2,"coverage":"Observed empty","events":[]}"#
            ),
            (
                "negative duration",
                #"{"schemaVersion":1,"coverage":"Observed","events":[{"id":"1","repositoryUrl":"https://repo.maven.apache.org/a","kind":"artifact","outcome":"succeeded","duration":-0.5}]}"#
            ),
            (
                "negative transferBytes",
                #"{"schemaVersion":1,"coverage":"Observed","events":[{"id":"1","repositoryUrl":"https://repo.maven.apache.org/a","kind":"artifact","outcome":"succeeded","duration":0.1,"transferBytes":-10}]}"#
            ),
            (
                "HTTP status too low",
                #"{"schemaVersion":1,"coverage":"Observed","events":[{"id":"1","repositoryUrl":"https://secret:PASS@corp.internal/a?k=9","kind":"artifact","outcome":"serverError","duration":0.1,"httpStatus":99}]}"#
            ),
            (
                "HTTP status too high",
                #"{"schemaVersion":1,"coverage":"Observed","events":[{"id":"1","repositoryUrl":"https://secret:PASS@corp.internal/a?k=9","kind":"artifact","outcome":"serverError","duration":0.1,"httpStatus":600}]}"#
            ),
            (
                "empty coverage with event",
                #"{"schemaVersion":1,"coverage":"Observed empty","events":[{"id":"1","repositoryLabel":"repo.maven.apache.org","kind":"metadata","outcome":"succeeded","duration":0.1}]}"#
            ),
            (
                "missing repo address",
                #"{"schemaVersion":1,"coverage":"Observed","events":[{"id":"1","kind":"metadata","outcome":"succeeded","duration":0.1}]}"#
            ),
            (
                "blank id",
                #"{"schemaVersion":1,"coverage":"Observed","events":[{"id":"  ","repositoryLabel":"repo.maven.apache.org","kind":"metadata","outcome":"succeeded","duration":0.1}]}"#
            ),
        ]

        for (label, json) in payloads {
            do {
                _ = try RepositoryDelayParser.parse(jsonData: Data(json.utf8))
                Issue.record("Expected error for \(label)")
            } catch let error as GradleLensError {
                let message = error.localizedDescription
                #expect(!message.contains("PASS"))
                #expect(!message.contains("corp.internal"))
            } catch {
                Issue.record("Unexpected error type for \(label): \(error)")
            }
        }
    }

    @Test("Keeps missing, disabled, and empty coverage distinct")
    func coverageStatesAreDistinct() throws {
        let missing = try RepositoryDelayParser.parse(
            jsonData: Data(#"{"schemaVersion":1,"coverage":"Missing","events":[]}"#.utf8)
        )
        let disabled = try RepositoryDelayParser.parse(
            jsonData: Data(#"{"schemaVersion":1,"coverage":"Disabled","events":[]}"#.utf8)
        )
        let empty = try RepositoryDelayParser.parse(
            jsonData: Data(#"{"schemaVersion":1,"coverage":"Observed empty","events":[]}"#.utf8)
        )

        #expect(missing.coverage == .missing)
        #expect(!missing.coverage.isObserved)
        #expect(disabled.coverage == .disabled)
        #expect(!disabled.coverage.isObserved)
        #expect(empty.coverage == .empty)
        #expect(empty.coverage.isObserved)
        #expect(missing.totalRequests == 0 && empty.totalRequests == 0)
        #expect(missing.coverage != empty.coverage)
    }

    @Test("Direct event construction and decoding always sanitize raw URLs")
    func directEventSanitizesRawURL() throws {
        let event = RepositoryRequestEvent(
            id: "direct-1",
            repositoryLabel: "https://bot:SECRET_XYZ@internal.corp/maven/a.jar?sig=NOPE",
            kind: .artifact,
            outcome: .unauthorized,
            duration: 0.25,
            httpStatus: 401
        )
        #expect(event.repositoryLabel == RepositoryAddressSanitizer.privateLabel)
        #expect(event.isPrivateRepository)

        let rawJSON = #"{"id":"dec-1","repositoryLabel":"https://bot:SECRET_XYZ@internal.corp/maven/a.jar?sig=NOPE","isPrivateRepository":false,"kind":"artifact","outcome":"unauthorized","duration":0.25,"httpStatus":401}"#
        let decoded = try JSONDecoder().decode(RepositoryRequestEvent.self, from: Data(rawJSON.utf8))
        #expect(decoded.repositoryLabel == RepositoryAddressSanitizer.privateLabel)
        #expect(decoded.isPrivateRepository)
    }
}

@Suite(
    "Gradle 9 repository delay probe",
    .enabled(if: ProcessInfo.processInfo.environment["GRADLELENS_REPO_DELAY_LAB"] != nil)
)
struct RepositoryDelayProbeTests {
    private struct ProbeSummary: Decodable {
        struct InternalType: Decodable {
            let name: String
            let exists: Bool
            let package: String
            let isInternal: Bool
        }
        struct RepoEntry: Decodable {
            let scope: String
            let name: String
            let scheme: String
            let hostLabel: String
            let isPrivate: Bool
            let redactedCredentials: Bool
            let redactedQuery: Bool
        }
        struct ResolutionEntry: Decodable {
            let configuration: String
            let components: Int
            let dependencies: Int
            let unresolved: Int
        }

        let gradleVersion: String
        let registryMethods: [String]
        let internalResourceOperationTypes: [InternalType]
        let repositories: [RepoEntry]
        let resolutions: [ResolutionEntry]
        let controlOutputMatches: Bool
    }

    @Test("Verifies real Gradle 9 probe output and zero secret leakage")
    func verifiesProbeSummary() throws {
        let labPath = try #require(ProcessInfo.processInfo.environment["GRADLELENS_REPO_DELAY_LAB"])
        let url = URL(fileURLWithPath: labPath).appendingPathComponent("probe-summary.json")
        let data = try Data(contentsOf: url)
        let rawText = String(decoding: data, as: UTF8.self)

        for secret in ["probeuser", "PROBE_SECRET_PASS", "artifactory.corp.internal", "PROBE_QUERY_999", "apiKey"] {
            #expect(!rawText.contains(secret), Comment(rawValue: "Probe summary leaked '\(secret)'"))
        }

        let summary = try JSONDecoder().decode(ProbeSummary.self, from: data)
        #expect(summary.gradleVersion.hasPrefix("9."))
        #expect(summary.registryMethods == ["onTaskCompletion(Provider)"])
        #expect(summary.controlOutputMatches)

        let byType = Dictionary(uniqueKeysWithValues: summary.internalResourceOperationTypes.map { ($0.name, $0) })
        let listener = try #require(byType["org.gradle.internal.operations.BuildOperationListener"])
        #expect(listener.exists && listener.isInternal)

        let readOp = try #require(byType["org.gradle.internal.resource.ExternalResourceReadBuildOperationType"])
        #expect(readOp.exists && readOp.isInternal)

        let readMetaOp = try #require(byType["org.gradle.internal.resource.ExternalResourceReadMetadataBuildOperationType"])
        #expect(readMetaOp.exists && readMetaOp.isInternal)

        let localRepo = try #require(summary.repositories.first { $0.name == "localLab" })
        #expect(localRepo.scheme == "file" && localRepo.isPrivate && localRepo.hostLabel == "local-file")

        let corpRepo = try #require(summary.repositories.first { $0.name == "corpMock" })
        #expect(corpRepo.scheme == "https")
        #expect(corpRepo.isPrivate)
        #expect(corpRepo.hostLabel == "private-repository")
        #expect(corpRepo.redactedCredentials)
        #expect(corpRepo.redactedQuery)

        let resolved = try #require(summary.resolutions.first { $0.configuration == ":sampleClasspath" })
        #expect(resolved.dependencies == 1)
        #expect(resolved.unresolved == 0)
    }
}
