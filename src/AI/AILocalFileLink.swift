import Foundation

enum AILocalFileLink {
    static func resolve(_ raw: String, directory: String?, locations: [AIAgentFileLocation] = []) throws -> URL {
        guard !raw.isEmpty, raw.utf8.count <= 4096,
              raw.rangeOfCharacter(from: .controlCharacters) == nil,
              !raw.hasPrefix("//"), !raw.hasPrefix("#"),
              let encoded = raw.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed.union(CharacterSet(charactersIn: "%#"))),
              let parts = URLComponents(string: encoded), parts.query == nil,
              let decoded = parts.percentEncodedPath.removingPercentEncoding else {
            throw PerchError("文件链接无效。")
        }
        let path: String
        if let scheme = parts.scheme {
            guard scheme.lowercased() == "file", parts.user == nil, parts.password == nil,
                  parts.port == nil, parts.host == nil || parts.host == "" || parts.host?.lowercased() == "localhost",
                  decoded.hasPrefix("/") else {
                throw PerchError("仅支持本机文件链接，无法打开远程文件或其他协议。")
            }
            path = decoded
        } else {
            guard parts.host == nil else { throw PerchError("仅支持本机文件链接。") }
            path = decoded
        }
        guard !path.isEmpty, !path.hasPrefix("//"), !path.contains("\\"),
              path.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw PerchError("文件路径无效。")
        }
        let url: URL
        if path.hasPrefix("/") {
            url = URL(fileURLWithPath: path)
        } else if path.hasPrefix("~/") {
            url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(String(path.dropFirst(2)))
        } else {
            // ACP locations disambiguate a bare filename without searching the user's disk.
            let matches = Set(locations.filter {
                $0.path.hasPrefix("/") && !$0.path.hasPrefix("//") &&
                    URL(fileURLWithPath: $0.path).lastPathComponent == path
            }.map(\.path))
            guard matches.count <= 1 else { throw PerchError("存在多个同名文件，请使用完整路径。") }
            if let match = matches.first {
                url = URL(fileURLWithPath: match)
            } else {
                guard let directory, directory.hasPrefix("/") else {
                    throw PerchError("此会话没有本机工作目录，请使用文件的绝对路径。")
                }
                url = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent(path)
            }
        }
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: resolved.path) else {
            throw PerchError("文件不存在或已被移动：\(url.lastPathComponent)")
        }
        guard FileManager.default.isReadableFile(atPath: resolved.path) else {
            throw PerchError("没有权限读取文件：\(url.lastPathComponent)")
        }
        return resolved
    }
}
