import Foundation

@main
struct DebugMdfind {
    static func main() {
        let extensions = ["md", "markdown", "mdown", "mkd", "mkdn", "mdwn", "mdtxt", "mdtext", "mmd", "txt", "text"]
        let query = extensions
            .map { "kMDItemFSName == '*.\($0)'c" }
            .joined(separator: " || ")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        process.arguments = [query]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        try? process.run()
        process.waitUntilExit()

        let data = output.fileHandleForReading.readDataToEndOfFile()
        let paths = String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .map(String.init)
        print("RAW=\(paths.count)")

        let filtered = paths.compactMap { path -> (DocItem, Date)? in
            guard
                !path.contains("/Library/"),
                !path.contains("/Applications/"),
                !path.contains("/System/"),
                !path.contains("/usr/"),
                !path.contains("/private/")
            else { return nil }
            let url = URL(fileURLWithPath: path)
            guard !url.pathExtension.isEmpty else { return nil }
            let modificationDate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            return (DocItem.file(url: url, lastUsed: modificationDate), modificationDate)
        }
        .sorted { $0.1 > $1.1 }
        .prefix(16)
        .map { $0.0 }
        print("FILTERED=\(filtered.count)")
        for file in filtered { print(file.name, file.url.path) }
    }
}
