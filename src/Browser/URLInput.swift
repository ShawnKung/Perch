import Foundation

enum URLInput {
    static func parseNavigation(_ raw: String, search: Bool = true,
                                searchTemplate: String = "https://www.google.com/search?q={query}") -> URL? {
        if HomeHistoryPage.matches(URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))) {
            return HomeHistoryPage.homeURL
        }
        if let route = SettingsRoute(URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))) { return route.url }
        if ChatPage.matches(URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))) {
            return ChatPage.url
        }
        if DownloadsPage.matches(URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))) {
            return DownloadsPage.url
        }
        if HistoryPage.matches(URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))) {
            return HistoryPage.url
        }
        return parse(raw, search: search, searchTemplate: searchTemplate)
    }

    static func parse(_ raw: String, search: Bool = true,
                      searchTemplate: String = "https://www.google.com/search?q={query}") -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.contains("://") {
            guard let url = URL(string: text),
                  ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                  let host = url.host, !host.isEmpty,
                  url.user == nil, url.password == nil else { return nil }
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.scheme = url.scheme?.lowercased()
            components?.host = host.lowercased()
            if components?.path.isEmpty == true { components?.path = "/" }
            return components?.url
        }
        if !text.contains(where: \.isWhitespace),
           text.contains(".") || text == "localhost" || text.hasPrefix("localhost:") {
            let host = URLComponents(string: "https://" + text)?.host ?? ""
            return parse((isLocalHost(host) ? "http://" : "https://") + text, search: false)
        }
        guard search, !text.contains(":") else { return nil }
        guard validSearchTemplate(searchTemplate),
              let query = text.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))) else { return nil }
        return parse(searchTemplate.replacingOccurrences(of: "{query}", with: query), search: false)
    }

    private static let localHTMLExtensions: Set<String> = ["html", "htm", "xhtml"]

    /// Parses a local HTML address without requiring the file to be present.
    static func localHTMLAddress(_ raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let url: URL
        if text.lowercased().hasPrefix("file://") {
            guard let parsed = URL(string: text), parsed.isFileURL,
                  (parsed.host == nil || parsed.host?.isEmpty == true || parsed.host?.lowercased() == "localhost"),
                  parsed.user == nil, parsed.password == nil, parsed.port == nil, parsed.query == nil,
                  parsed.path.hasPrefix("/") else { return nil }
            url = URL(fileURLWithPath: parsed.path)
        } else if text.hasPrefix("/") || text.hasPrefix("~/") {
            url = URL(fileURLWithPath: (text as NSString).expandingTildeInPath)
        } else { return nil }
        let file = url.standardizedFileURL
        return localHTMLExtensions.contains(file.pathExtension.lowercased()) ? file : nil
    }

    /// Resolves an explicit local HTML path or file URL. Remote pages never use this parser.
    static func localHTMLFile(_ raw: String) -> URL? {
        guard let file = localHTMLAddress(raw) else { return nil }
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: file.path, isDirectory: &directory), !directory.boolValue else { return nil }
        return file
    }

    static func localHTMLTitle(_ raw: String) -> String? {
        localHTMLAddress(raw)?.deletingPathExtension().lastPathComponent
    }

    static func validSearchTemplate(_ template: String) -> Bool {
        guard template.components(separatedBy: "{query}").count == 2,
              let url = parse(template.replacingOccurrences(of: "{query}", with: "perch"), search: false),
              let before = template.components(separatedBy: "{query}").first,
              before.contains(url.host ?? "\0") else { return false }
        // The placeholder may change the path/query, never the host or scheme.
        return parse(template.replacingOccurrences(of: "{query}", with: "other"), search: false)?.host == url.host
    }

    static func isLocalHost(_ host: String) -> Bool {
        if host.lowercased() == "localhost" { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) && Int($0).map { (0...255).contains($0) } == true }) else {
            return false
        }
        let a = Int(parts[0])!, b = Int(parts[1])!
        return a == 10 || a == 127 || (a == 172 && (16...31).contains(b)) ||
            (a == 192 && b == 168) || (a == 169 && b == 254)
    }

    static func httpAlternative(for address: String, error: NSError) -> URL? {
        guard error.domain == NSURLErrorDomain,
              [NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate,
               NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
               NSURLErrorServerCertificateNotYetValid].contains(error.code),
              var components = URLComponents(string: address), components.scheme == "https",
              isLocalHost(components.host ?? "") else { return nil }
        components.scheme = "http"
        return components.url
    }

    static func selfTest() {
        precondition(parse(" example.com ")?.absoluteString == "https://example.com/")
        precondition(parse("https://EXAMPLE.com") == parse("https://example.com/"))
        precondition(parse("http://localhost:8080/a")?.host == "localhost")
        precondition(parse("localhost:10000")?.absoluteString == "http://localhost:10000/")
        precondition(parse("localhost:8080/a")?.scheme == "http")
        // Generate private-range fixtures without embedding a deployment address.
        for (octets, local) in [([10, 42, 17, 9], true), ([192, 168, 42, 9], true),
                                ([172, 16, 42, 9], true), ([172, 31, 42, 9], true),
                                ([172, 32, 42, 9], false)] {
            let host = octets.map(String.init).joined(separator: ".")
            precondition(isLocalHost(host) == local)
            precondition(parse(host)?.scheme == (local ? "http" : "https"))
        }
        precondition(parse("203.0.113.1")?.scheme == "https")
        precondition(parse("https://localhost:10000")?.scheme == "https")
        let tls = NSError(domain: NSURLErrorDomain, code: NSURLErrorSecureConnectionFailed)
        precondition(httpAlternative(for: "https://localhost:10000/a?q=b", error: tls)?.absoluteString ==
                     "http://localhost:10000/a?q=b")
        precondition(httpAlternative(for: "https://example.com", error: tls) == nil)
        precondition(httpAlternative(for: "https://localhost", error: NSError(domain: NSURLErrorDomain,
                                                                          code: NSURLErrorTimedOut)) == nil)
        precondition(parse("https://example.com/a?q=你好") != nil)
        precondition(parse("a & b")?.query?.contains("q=") == true)
        for value in ["", "file:///etc/passwd", "javascript:alert(1)", "https://", "https://user:pass@example.com"] {
            precondition(parse(value) == nil, "Unexpected accepted input: \(value)")
        }
        precondition(parse("some words", search: false) == nil)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("perch-local-input-\(UUID().uuidString).html")
        defer { try? FileManager.default.removeItem(at: temp) }
        try? Data("<title>Local fixture</title>".utf8).write(to: temp)
        precondition(localHTMLFile(temp.path)?.standardizedFileURL == temp.standardizedFileURL)
        precondition(localHTMLFile(temp.absoluteString)?.standardizedFileURL == temp.standardizedFileURL)
        precondition(localHTMLTitle(temp.path) == temp.deletingPathExtension().lastPathComponent)
        precondition(localHTMLFile("/tmp/missing.html") == nil)
        precondition(localHTMLFile("https://example.com/a.html") == nil)
        precondition(localHTMLFile("file:///etc/passwd") == nil)
        print("PASS: URL normalization, search encoding, local HTML paths, scheme and credentials validation")
    }
}
