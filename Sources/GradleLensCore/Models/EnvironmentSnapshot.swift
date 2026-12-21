import Foundation

public struct EnvironmentSnapshot: Hashable, Codable, Sendable {
    public static let allowedOSNames: Set<String> = ["macOS", "Linux", "Windows"]
    public static let allowedArchitectures: Set<String> = ["aarch64", "arm64", "x86_64"]
    public static let maxHeapLimitBytes: Int64 = 1_099_511_627_776 // 1 TiB
    public static let maxWorkersLimit = 999_999
    public static let maxDaemonAgeSeconds: TimeInterval = 3_153_600_000 // 100 years

    public var osName: String?
    public var osVersion: String?
    public var architecture: String?
    public var gradleVersion: String?
    public var jdkVersion: String?
    public var maxHeapBytes: Int64?
    public var initialHeapBytes: Int64?
    public var maxWorkers: Int?
    public var parallel: Bool?
    public var buildCacheEnabled: Bool?
    public var configurationCacheEnabled: Bool?
    public var daemonReused: Bool?
    public var daemonAgeSeconds: TimeInterval?

    public init(
        osName: String? = nil,
        osVersion: String? = nil,
        architecture: String? = nil,
        gradleVersion: String? = nil,
        jdkVersion: String? = nil,
        maxHeapBytes: Int64? = nil,
        initialHeapBytes: Int64? = nil,
        maxWorkers: Int? = nil,
        parallel: Bool? = nil,
        buildCacheEnabled: Bool? = nil,
        configurationCacheEnabled: Bool? = nil,
        daemonReused: Bool? = nil,
        daemonAgeSeconds: TimeInterval? = nil
    ) {
        self.osName = Self.sanitizeOSName(osName)
        self.osVersion = Self.sanitizeVersionToken(osVersion, allowJDKMetadata: false)
        self.architecture = Self.sanitizeArchitecture(architecture)
        self.gradleVersion = Self.sanitizeVersionToken(gradleVersion, allowJDKMetadata: false)
        self.jdkVersion = Self.sanitizeVersionToken(jdkVersion, allowJDKMetadata: true)
        self.maxHeapBytes = Self.sanitizeHeapBytes(maxHeapBytes)
        self.initialHeapBytes = Self.sanitizeHeapBytes(initialHeapBytes)
        self.maxWorkers = Self.sanitizeWorkers(maxWorkers)
        self.parallel = parallel
        self.buildCacheEnabled = buildCacheEnabled
        self.configurationCacheEnabled = configurationCacheEnabled
        self.daemonReused = daemonReused
        self.daemonAgeSeconds = Self.sanitizeDaemonAge(daemonAgeSeconds)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            osName: try container.decodeIfPresent(String.self, forKey: .osName),
            osVersion: try container.decodeIfPresent(String.self, forKey: .osVersion),
            architecture: try container.decodeIfPresent(String.self, forKey: .architecture),
            gradleVersion: try container.decodeIfPresent(String.self, forKey: .gradleVersion),
            jdkVersion: try container.decodeIfPresent(String.self, forKey: .jdkVersion),
            maxHeapBytes: try container.decodeIfPresent(Int64.self, forKey: .maxHeapBytes),
            initialHeapBytes: try container.decodeIfPresent(Int64.self, forKey: .initialHeapBytes),
            maxWorkers: try container.decodeIfPresent(Int.self, forKey: .maxWorkers),
            parallel: try container.decodeIfPresent(Bool.self, forKey: .parallel),
            buildCacheEnabled: try container.decodeIfPresent(Bool.self, forKey: .buildCacheEnabled),
            configurationCacheEnabled: try container.decodeIfPresent(Bool.self, forKey: .configurationCacheEnabled),
            daemonReused: try container.decodeIfPresent(Bool.self, forKey: .daemonReused),
            daemonAgeSeconds: try container.decodeIfPresent(TimeInterval.self, forKey: .daemonAgeSeconds)
        )
    }

    public func validated() -> EnvironmentSnapshot {
        EnvironmentSnapshot(
            osName: osName,
            osVersion: osVersion,
            architecture: architecture,
            gradleVersion: gradleVersion,
            jdkVersion: jdkVersion,
            maxHeapBytes: maxHeapBytes,
            initialHeapBytes: initialHeapBytes,
            maxWorkers: maxWorkers,
            parallel: parallel,
            buildCacheEnabled: buildCacheEnabled,
            configurationCacheEnabled: configurationCacheEnabled,
            daemonReused: daemonReused,
            daemonAgeSeconds: daemonAgeSeconds
        )
    }

    public static func from(record: BuildRecord) -> EnvironmentSnapshot {
        let flags = Set(record.context.flags)
        return EnvironmentSnapshot(
            gradleVersion: record.gradleVersion,
            jdkVersion: record.context.jdk,
            maxWorkers: record.context.workers,
            parallel: flagState(enabled: "parallel", disabled: "no parallel", in: flags),
            buildCacheEnabled: flagState(enabled: "build cache", disabled: "no build cache", in: flags),
            configurationCacheEnabled: flagState(enabled: "configuration cache", disabled: "no configuration cache", in: flags)
        )
    }

    /// Extracts only numeric `-Xms` and `-Xmx` sizes; all other JVM arguments are discarded.
    public static func parseAllowlistedJVMHeap(arguments: [String]) -> (initialBytes: Int64?, maxBytes: Int64?) {
        var initialBytes: Int64?
        var maxBytes: Int64?
        for argument in arguments {
            if argument.hasPrefix("-Xms") {
                if let parsed = parseByteSize(String(argument.dropFirst(4))) {
                    initialBytes = parsed
                }
            } else if argument.hasPrefix("-Xmx") {
                if let parsed = parseByteSize(String(argument.dropFirst(4))) {
                    maxBytes = parsed
                }
            }
        }
        return (initialBytes, maxBytes)
    }

    private static func flagState(enabled: String, disabled: String, in flags: Set<String>) -> Bool? {
        let hasEnabled = flags.contains(enabled)
        let hasDisabled = flags.contains(disabled)
        if hasEnabled == hasDisabled {
            return nil
        }
        return hasEnabled
    }

    private static func parseByteSize(_ raw: String) -> Int64? {
        guard !raw.isEmpty, raw.count <= 20 else { return nil }
        let bytes = raw.utf8
        guard let last = bytes.last else { return nil }

        let multiplier: Int64
        let digits: Substring
        switch last {
        case UInt8(ascii: "k"), UInt8(ascii: "K"):
            multiplier = 1024
            digits = raw.dropLast()
        case UInt8(ascii: "m"), UInt8(ascii: "M"):
            multiplier = 1024 * 1024
            digits = raw.dropLast()
        case UInt8(ascii: "g"), UInt8(ascii: "G"):
            multiplier = 1024 * 1024 * 1024
            digits = raw.dropLast()
        default:
            multiplier = 1
            digits = raw[...]
        }

        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Int64(digits), value > 0 else {
            return nil
        }
        let (product, overflow) = value.multipliedReportingOverflow(by: multiplier)
        guard !overflow else { return nil }
        return sanitizeHeapBytes(product)
    }

    private static func sanitizeOSName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 32 else { return nil }
        switch trimmed.lowercased() {
        case "macos", "mac os x", "darwin":
            return "macOS"
        case "linux":
            return "Linux"
        case "windows":
            return "Windows"
        default:
            return nil
        }
    }

    private static func sanitizeArchitecture(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allowedArchitectures.contains(trimmed) ? trimmed : nil
    }

    private static func sanitizeVersionToken(_ raw: String?, allowJDKMetadata: Bool) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 32 else { return nil }
        let pattern = allowJDKMetadata
            ? #"^[0-9]+(?:\.[0-9]+){0,3}(?:[_+-][A-Za-z0-9._-]{1,16})?$"#
            : #"^[0-9]+(?:\.[0-9]+){0,3}(?:-[A-Za-z0-9._-]{1,16})?$"#
        return trimmed.range(of: pattern, options: .regularExpression) != nil ? trimmed : nil
    }

    private static func sanitizeHeapBytes(_ raw: Int64?) -> Int64? {
        guard let raw, raw > 0, raw <= maxHeapLimitBytes else { return nil }
        return raw
    }

    private static func sanitizeWorkers(_ raw: Int?) -> Int? {
        guard let raw, raw > 0, raw <= maxWorkersLimit else { return nil }
        return raw
    }

    private static func sanitizeDaemonAge(_ raw: TimeInterval?) -> TimeInterval? {
        guard let raw, raw.isFinite, raw >= 0, raw <= maxDaemonAgeSeconds else { return nil }
        return raw
    }
}
