import Foundation

enum LaunchArguments {
    static func openFolders(from arguments: [String] = CommandLine.arguments) -> [URL] {
        let folders = arguments.indices.compactMap { index -> URL? in
            guard arguments[index] == "--open", arguments.indices.contains(index + 1) else { return nil }
            let raw = arguments[index + 1]
            guard !raw.isEmpty && !raw.hasPrefix("--") else { return nil }
            return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath, isDirectory: true)
        }
        return arguments.contains("--review") ? folders : Array(folders.prefix(1))
    }
}
