import AppKit
import WebKit

// Only bundled documents receive a bridge; arbitrary websites never own these actions.
enum InternalPage {
    static func matches(_ url: URL?, host: String) -> Bool {
        guard let url else { return false }
        return url.scheme?.lowercased() == "perch" && url.host?.lowercased() == host &&
            ["", "/"].contains(url.path) && url.query == nil && url.fragment == nil &&
            url.user == nil && url.password == nil && url.port == nil
    }
    private final class Handler: NSObject, WKScriptMessageHandler {
        weak var target: WKScriptMessageHandler?
        init(_ target: WKScriptMessageHandler) { self.target = target }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            target?.userContentController(userContentController, didReceive: message)
        }
    }
    // Bundled assets are immutable; decompress once instead of doing work for each new WebView.
    private static let assets: [String: String] = {
        guard let root = Bundle.main.resourceURL?.appendingPathComponent("internal"),
              let urls = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [:] }
        var contents: [String: String] = [:]
        for url in urls where url.pathExtension == "lzma" {
            guard let packed = NSData(contentsOf: url), let data = try? packed.decompressed(using: .lzma),
                  let text = String(data: data as Data, encoding: .utf8) else { continue }
            contents[url.deletingPathExtension().lastPathComponent] = text
        }
        return contents
    }()
    static var buttonStyle: String { assets["buttons.css"] ?? "" }
    private static var navigationIcons: String { assets["navigation-icons.json"] ?? "{}" }
    private static let navigationImages: [String: NSImage] = {
        guard let paths = try? JSONDecoder().decode([String: String].self, from: Data(navigationIcons.utf8)) else { return [:] }
        return paths.compactMapValues { path in
            let svg = """
                <svg xmlns="http://www.w3.org/2000/svg" width="20" height="20" viewBox="0 0 20 20">
                <path d="\(path)" fill="none" stroke="black" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"/>
                </svg>
                """
            let image = NSImage(data: Data(svg.utf8))
            image?.isTemplate = true
            return image
        }
    }()
    static func navigationImage(_ name: String) -> NSImage? { navigationImages[name] }
    private static var agentIconStyle: String { assets["agent-icons.css"] ?? "" }
    static func agentImage(_ brand: String, monochrome: Bool) -> NSImage? {
        guard let images = agentImages[brand] else { return nil }
        return monochrome ? images.mark : images.icon
    }
    private static let agentImages: [String: (icon: NSImage, mark: NSImage)] = {
        let prefix = ".perch-agent-icon[data-brand="
        let marker = "data:image/svg+xml,"
        var images: [String: (icon: NSImage, mark: NSImage)] = [:]
        for line in agentIconStyle.split(separator: "\n") where line.hasPrefix(prefix) {
            guard let end = line.firstIndex(of: "]"),
                  let encoded = line.range(of: marker),
                  let svg = line[encoded.upperBound...].prefix(while: { $0 != "\"" }).removingPercentEncoding,
                  let image = NSImage(data: Data(svg.utf8)) else { continue }
            let brand = String(line.dropFirst(prefix.count).prefix(upTo: end))
            var mark = image.copy() as! NSImage
            if brand == ACPDiscovery.Preset.traex.rawValue, let tile = svg.range(of: "<rect[^>]+/>", options: .regularExpression) {
                // Tint the robot silhouette without turning its opaque white tile into a square.
                mark = NSImage(data: Data(svg.replacingCharacters(in: tile, with: "").utf8)) ?? mark
            }
            mark.isTemplate = true
            images[brand] = (image, mark)
        }
        return images
    }()
    static func document(_ name: String, style: String = "") -> Data {
        let html = assets["\(name).html"] ?? ""
        guard !html.isEmpty else { return Data("<p>页面组件缺失，请重新安装 Perch。</p>".utf8) }
        let agentIcons = name == "chat" || name == "settings" ? agentIconStyle : ""
        return Data(html.replacingOccurrences(of: "/* internal.css */", with: (assets["internal.css"] ?? "") + buttonStyle + agentIcons + style).utf8)
    }
    static func install(_ name: String, handler: WKScriptMessageHandler, in configuration: WKWebViewConfiguration,
                        bridge: String = "perchInternal") {
        configuration.userContentController.add(Handler(handler), contentWorld: .defaultClient, name: bridge)
        if name == "chat" || name == "settings" || name == "home" {
            configuration.userContentController.addUserScript(WKUserScript(source: assets["popup.js"] ?? "",
                injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        }
        if name == "chat" || name == "settings" {
            for script in ["select.js", "model-icons.js"] {
                configuration.userContentController.addUserScript(WKUserScript(source: assets[script] ?? "",
                    injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
            }
        }
        if name == "chat" {
            configuration.userContentController.addUserScript(WKUserScript(source: assets["agent-picker.js"] ?? "",
                injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        }
        let prefix = name == "settings" ? "const perchNavigationIcons = \(navigationIcons);\n" : ""
        configuration.userContentController.addUserScript(WKUserScript(source: prefix + (assets["\(name).js"] ?? ""),
            injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
    }
    static func accepts(_ message: WKScriptMessage, web: WKWebView?, matches: (URL?) -> Bool) -> Bool {
        guard let web, message.webView === web, message.frameInfo.isMainFrame,
              matches(message.frameInfo.request.url), matches(web.url) else { return false }
        return true
    }
    static func update(_ state: [String: Any], web: WKWebView) {
        web.callAsyncJavaScript("window.perchUpdate?.(state)", arguments: ["state": state],
                                in: nil, in: .defaultClient, completionHandler: nil)
    }
    static func nativeRect(_ client: CGRect, web: WKWebView) -> CGRect {
        let scaled = client.applying(CGAffineTransform(scaleX: web.pageZoom, y: web.pageZoom))
        return CGRect(x: scaled.minX, y: web.isFlipped ? scaled.minY : web.bounds.height - scaled.maxY,
                      width: scaled.width, height: scaled.height)
    }
    static func icon(_ image: NSImage) -> String {
        guard let data = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: data),
              let png = bitmap.representation(using: .png, properties: [:]) else { return "" }
        return "data:image/png;base64," + png.base64EncodedString()
    }
}

enum ChatPage {
    static let url = URL(string: "perch://chat")!
    static func matches(_ url: URL?) -> Bool { InternalPage.matches(url, host: "chat") }
}

final class InternalPageSchemeHandler: NSObject, WKURLSchemeHandler {
    weak var settingsPage: SettingsPageBridge?

    init(settingsPage: SettingsPageBridge) { self.settingsPage = settingsPage }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let name: String
        if DownloadsPage.matches(task.request.url) { name = "downloads" }
        else if HistoryPage.matches(task.request.url) { name = "history" }
        else if SettingsRoute(task.request.url) != nil { name = "settings" }
        else if ChatPage.matches(task.request.url) { name = "chat" }
        else if HomeHistoryPage.matches(task.request.url) { name = "home" }
        else { task.didFailWithError(URLError(.unsupportedURL)); return }
        // Chat's shared renderer lives above this navigation document.
        // The outgoing Appearance page may still be previewing a different theme.
        let theme = name == "settings" ? (settingsPage?.store?.settings.theme ?? PerchTheme.shared.selection).webColors : [:]
        let style = theme.isEmpty ? "" : "\n:root{\(theme.map { "--perch-\($0.key):\($0.value)" }.joined(separator: ";"))}\n"
        let title = name == "chat" ? "AI 聊天" : name == "home" ? HomeHistoryPage.title : nil
        let data = title.map { Data("<!doctype html><title>\($0)</title>".utf8) } ?? InternalPage.document(name, style: style)
        task.didReceive(URLResponse(url: task.request.url!, mimeType: "text/html",
                                   expectedContentLength: data.count, textEncodingName: "utf-8"))
        task.didReceive(data); task.didFinish()
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}
