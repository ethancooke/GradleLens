import Foundation

public struct CommandResult: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }

    public var succeeded: Bool { exitCode == 0 }
}

public protocol CommandRunning: Sendable {
    func run(
        executable: String,
        arguments: [String],
        currentDirectory: URL?,
        environment: [String: String]
    ) async throws -> CommandResult
}

public struct SystemCommandRunner: CommandRunning {
    public init() {}

    public func run(
        executable: String,
        arguments: [String],
        currentDirectory: URL?,
        environment: [String: String]
    ) async throws -> CommandResult {
        try await Task.detached(priority: .userInitiated) {
            try await Self.execute(
                executable: executable,
                arguments: arguments,
                currentDirectory: currentDirectory,
                environment: environment
            )
        }.value
    }

    private static func execute(
        executable: String,
        arguments: [String],
        currentDirectory: URL?,
        environment: [String: String]
    ) async throws -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectory
        if !environment.isEmpty {
            var env = ProcessInfo.processInfo.environment
            for (key, value) in environment {
                env[key] = value
            }
            process.environment = env
        }

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice

        try process.run()
        let output = Task.detached { try Self.drain(stdout.fileHandleForReading) }
        let errors = Task.detached { try Self.drain(stderr.fileHandleForReading) }
        let timeout = Task.detached {
            try await Task.sleep(for: .seconds(8))
            if process.isRunning { process.terminate() }
        }
        defer { timeout.cancel() }
        process.waitUntilExit()
        let outData = try await output.value
        let errData = try await errors.value
        return CommandResult(
            exitCode: process.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self)
        )
    }

    private static func drain(_ file: FileHandle) throws -> Data {
        let limit = 4 * 1024 * 1024
        var data = Data()
        while let chunk = try file.read(upToCount: 64 * 1024), !chunk.isEmpty {
            if data.count <= limit { data.append(chunk) }
        }
        guard data.count <= limit else { throw GradleLensError.io("Git output exceeded 4 MB.") }
        return data
    }
}
