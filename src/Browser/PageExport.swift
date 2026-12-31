import AppKit
import Darwin
import WebKit
import UniformTypeIdentifiers

@MainActor
enum PageMarkdown {
    private static let scripts: String? = {
        var scripts = ""
        for name in ["turndown.js", "turndown-plugin-gfm.js"] {
            guard let url = Bundle.main.resourceURL?.appendingPathComponent("markdown/" + name + ".lzma"),
                  let packed = NSData(contentsOf: url), let data = try? packed.decompressed(using: .lzma),
                  let source = String(data: data as Data, encoding: .utf8) else { return nil }
            scripts += source + "\n"
        }
        return scripts
    }()

    private static let documentScript = """
        const root = document.createElement('template');
        root.innerHTML = html;
        function expand(container, depth = 0) {
          if (depth > 16) throw new Error('网页框架层级过深。');
          container.querySelectorAll('head,style,script,link,meta,base,title').forEach(node => node.remove());
          // GFM requires a first row; empty layout tables have no Markdown content.
          container.querySelectorAll('table').forEach(node => { if (!node.rows.length) node.remove(); });
          for (const frame of container.querySelectorAll('iframe,frame')) {
            const child = document.createElement('template');
            child.innerHTML = frame.getAttribute('srcdoc') || '';
            expand(child.content, depth + 1);
            frame.replaceWith(child.content);
          }
        }
        expand(root.content);
        """

    static func convert(_ html: String, in web: WKWebView, images: [String: String] = [:]) async throws -> String {
        guard let scripts else { throw PerchError("Markdown 转换组件不可用。") }
        let result = try await web.callAsyncJavaScript(scripts + documentScript + """
        for (const node of root.content.querySelectorAll('img[src]')) {
          const local = images[node.getAttribute('src')];
          if (local) node.setAttribute('src', local);
        }
        const service = new TurndownService({headingStyle:'atx', codeBlockStyle:'fenced', bulletListMarker:'-'});
        service.use(turndownPluginGfm.gfm);
        return service.turndown(root.content).trim() + '\\n';
        """, arguments: ["html": html, "images": images], in: nil, contentWorld: .defaultClient)
        guard let markdown = result as? String else { throw PerchError("无法转换页面为 Markdown。") }
        return markdown
    }

    static func save(_ html: String, to destination: URL, in web: WKWebView, pageURL: URL?) async throws {
        let sources = try await web.callAsyncJavaScript(documentScript + """
        return Array.from(new Set(Array.from(root.content.querySelectorAll('img[src]'),
          node => node.getAttribute('src')).filter(Boolean)));
        """, arguments: ["html": html], in: nil, contentWorld: .defaultClient) as? [String] ?? []
        let manager = FileManager.default
        let parent = destination.deletingLastPathComponent()
        let folder = destination.deletingPathExtension()
        guard folder != parent, !["", ".", ".."].contains(folder.lastPathComponent) else {
            throw PerchError("请使用有效的 Markdown 文件名。")
        }
        let stage = parent.appendingPathComponent(".perch-export-\(UUID())", isDirectory: true)
        try manager.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: stage) }
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            web.configuration.websiteDataStore.httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        let configuration = URLSessionConfiguration.ephemeral
        cookies.forEach { configuration.httpCookieStorage?.setCookie($0) }
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var origin = pageURL.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        origin?.user = nil; origin?.password = nil; origin?.query = nil; origin?.fragment = nil; origin?.path = "/"
        let pathCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let relativeFolder = folder.lastPathComponent.addingPercentEncoding(withAllowedCharacters: pathCharacters)!
        var replacements: [String: String] = [:], staged: [(URL, URL)] = []
        let batch = UUID().uuidString.lowercased()
        for (index, source) in sources.enumerated() {
            try Task.checkCancellation()
            guard let url = URL(string: source) else { throw PerchError("图片网址无效，未保存 Markdown。") }
            let dataFile: URL, mime: String
            if url.scheme == "data", let comma = source.firstIndex(of: ",") {
                let header = String(source[..<comma]), payload = String(source[source.index(after: comma)...])
                mime = String(header.dropFirst(5).split(separator: ";").first ?? "")
                guard mime.hasPrefix("image/"), let data = header.hasSuffix(";base64")
                    ? Data(base64Encoded: payload) : payload.removingPercentEncoding?.data(using: .utf8) else {
                    throw PerchError("内嵌图片无法读取，未保存 Markdown。")
                }
                dataFile = stage.appendingPathComponent("data-\(index)")
                try data.write(to: dataFile)
            } else if url.isFileURL, let pageURL, pageURL.isFileURL {
                let root = pageURL.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.pathComponents
                let image = url.resolvingSymlinksInPath().standardizedFileURL
                guard (url.host ?? "").isEmpty, image.pathComponents.starts(with: root),
                      try image.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
                      let type = UTType(filenameExtension: image.pathExtension), type.conforms(to: .image),
                      let imageMIME = type.preferredMIMEType else {
                    throw PerchError("无法读取本地网页目录中的图片，未保存 Markdown。")
                }
                mime = imageMIME
                dataFile = stage.appendingPathComponent("local-\(index)")
                try manager.copyItem(at: image, to: dataFile)
            } else if ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                var request = URLRequest(url: url)
                request.setValue(web.customUserAgent, forHTTPHeaderField: "User-Agent")
                if ["http", "https"].contains(origin?.scheme ?? "") {
                    request.setValue(origin?.string, forHTTPHeaderField: "Referer")
                }
                let (temporary, response) = try await session.download(for: request)
                defer { try? manager.removeItem(at: temporary) }
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                      let type = http.mimeType?.lowercased(), type.hasPrefix("image/") else {
                    throw PerchError("图片下载失败，未保存 Markdown。")
                }
                mime = type
                dataFile = stage.appendingPathComponent("download-\(index)")
                try manager.moveItem(at: temporary, to: dataFile)
            } else { throw PerchError("此页面包含无法保存的图片，未保存 Markdown。") }
            let suffix = UTType(mimeType: mime)?.preferredFilenameExtension ?? (mime == "image/svg+xml" ? "svg" : "img")
            let filename = "image-\(index + 1)-\(batch).\(suffix)"
            let stagedFile = stage.appendingPathComponent(filename)
            try manager.moveItem(at: dataFile, to: stagedFile)
            staged.append((stagedFile, folder.appendingPathComponent(filename)))
            replacements[source] = relativeFolder + "/" + filename
        }
        let markdown = try await convert(html, in: web, images: replacements)
        try Task.checkCancellation()
        try await publishImages(staged, in: folder) {
            try await Task.detached(priority: .userInitiated) {
                try markdown.write(to: destination, atomically: true, encoding: .utf8)
            }.value
        }
    }

    static func publishImages(_ staged: [(URL, URL)], in folder: URL, writeMarkdown: () async throws -> Void) async throws {
        let manager = FileManager.default
        // Publish images before the atomic Markdown write; roll back only files created by this export.
        var createdFolder = false, installed: [URL] = []
        do {
            if !staged.isEmpty {
                if manager.fileExists(atPath: folder.path) {
                    let attributes = try manager.attributesOfItem(atPath: folder.path)
                    guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                        throw PerchError("同名图片路径不是文件夹，请换一个文件名。")
                    }
                } else {
                    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
                    createdFolder = true
                }
                for (source, target) in staged {
                    try manager.moveItem(at: source, to: target); installed.append(target)
                }
            }
            try await writeMarkdown()
        } catch {
            installed.forEach { url in url.withUnsafeFileSystemRepresentation { if let path = $0 { _ = unlink(path) } } }
            if createdFolder {
                folder.withUnsafeFileSystemRepresentation { if let path = $0 { _ = rmdir(path) } }
            }
            throw error
        }
    }
}

extension Browser {
    func htmlSnapshot() async throws -> (title: String, html: String) {
        guard let url = webView.url else { throw PerchError("网页尚未就绪，请重试。") }
        let snapshot = try await PageSnapshot.capture(self, expectedURL: url, exporting: true)
        guard let html = snapshot["html"] as? String, let title = snapshot["title"] as? String else {
            throw PerchError("无法读取网页，请重试。")
        }
        return (title, html)
    }

    func savePage(markdown: Bool) {
        let window = webView.window
        Task { @MainActor in
            do {
                let pageURL = webView.url
                let snapshot = try await htmlSnapshot()
                let panel = NSSavePanel()
                let suffix = markdown ? "md" : "html"
                panel.allowedContentTypes = [markdown ? (UTType(filenameExtension: "md") ?? .plainText) : .html]
                let name = snapshot.title.components(separatedBy: CharacterSet(charactersIn: "/:\n\r")).joined(separator: "-")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                panel.nameFieldStringValue = "\(name.isEmpty ? "网页" : String(name.prefix(120))).\(suffix)"
                let response: NSApplication.ModalResponse = await withCheckedContinuation { continuation in
                    if let window { panel.beginSheetModal(for: window) { continuation.resume(returning: $0) } }
                    else { panel.begin { continuation.resume(returning: $0) } }
                }
                panel.orderOut(nil)
                guard response == .OK, let url = panel.url else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if markdown {
                    try await PageMarkdown.save(snapshot.html, to: url, in: webView, pageURL: pageURL)
                } else {
                    try await Task.detached(priority: .userInitiated) {
                        try snapshot.html.write(to: url, atomically: true, encoding: .utf8)
                    }.value
                }
            } catch {
                let alert = NSAlert()
                alert.messageText = "存储网页失败"
                alert.informativeText = error.localizedDescription
                if let window { alert.beginSheetModal(for: window, completionHandler: nil) }
                else { alert.runModal() }
            }
        }
    }
}
