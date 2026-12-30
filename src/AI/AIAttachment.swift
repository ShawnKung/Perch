import AppKit
import ImageIO
import os
import PDFKit
import UniformTypeIdentifiers

final class AIImageViewer: NSObject, NSWindowDelegate {
    private static var viewers: [AIImageViewer] = []
    let window: NSWindow

    private final class ImageWindow: NSWindow {
        override func cancelOperation(_ sender: Any?) { close() }
    }

    static func open(_ file: AIAttachment, from parent: NSWindow?) -> AIImageViewer? {
        guard file.isImage, let image = NSImage(data: file.data), image.size.width > 0, image.size.height > 0 else { return nil }
        let viewer = AIImageViewer(image: image, parent: parent)
        viewers.append(viewer)
        viewer.window.level = parent?.level ?? .normal
        viewer.window.center(); viewer.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return viewer
    }

    private init(image: NSImage, parent: NSWindow?) {
        let screen = parent?.screen?.visibleFrame.size ?? NSSize(width: 1200, height: 800)
        let scale = min(1, min(screen.width * 0.7 / image.size.width, screen.height * 0.7 / image.size.height))
        let size = NSSize(width: max(320, image.size.width * scale), height: max(240, image.size.height * scale))
        window = ImageWindow(contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "图片"; window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 240, height: 180)
        window.collectionBehavior.insert(.fullScreenPrimary)
        let view = NSImageView()
        view.image = image; view.imageScaling = .scaleProportionallyUpOrDown
        view.setAccessibilityLabel("附件图片")
        window.contentView = view; window.delegate = self
    }

    func windowWillClose(_ notification: Notification) {
        Self.viewers.removeAll { $0 === self }
    }
}

struct AIAttachment: Identifiable, Codable {
    var id = UUID()
    let name: String
    let data: Data
    let text: String?
    let mime: String?
    let contentUnavailable: Bool
    var isImage: Bool { mime != nil && !contentUnavailable }
    private enum CodingKeys: String, CodingKey { case id, name, data, text, mime, externalContent, contentUnavailable }

    init(id: UUID = UUID(), name: String, data: Data, text: String?, mime: String?) {
        self.id = id; self.name = name; self.data = data; self.text = text; self.mime = mime
        contentUnavailable = false
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(UUID.self, forKey: .id)
        name = try fields.decode(String.self, forKey: .name)
        mime = try fields.decodeIfPresent(String.self, forKey: .mime)
        if try fields.decodeIfPresent(Bool.self, forKey: .externalContent) == true {
            guard let archive = decoder.userInfo[AIAttachmentArchive.key] as? AIAttachmentArchive else {
                throw PerchError("无法读取对话附件存储。")
            }
            let content = archive.read(id)
            data = content?.data ?? Data(); text = content?.text
            contentUnavailable = content == nil
        } else if try fields.decodeIfPresent(Bool.self, forKey: .contentUnavailable) == true {
            data = Data(); text = nil
            contentUnavailable = true
        } else {
            data = try fields.decode(Data.self, forKey: .data)
            text = try fields.decodeIfPresent(String.self, forKey: .text)
            contentUnavailable = false
        }
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(id, forKey: .id)
        try fields.encode(name, forKey: .name)
        try fields.encodeIfPresent(mime, forKey: .mime)
        if let archive = encoder.userInfo[AIAttachmentArchive.key] as? AIAttachmentArchive {
            try archive.write(self)
            try fields.encode(true, forKey: .externalContent)
        } else if contentUnavailable {
            try fields.encode(true, forKey: .contentUnavailable)
        } else {
            try fields.encode(data, forKey: .data)
            try fields.encodeIfPresent(text, forKey: .text)
        }
    }
    static func read(_ url: URL) throws -> AIAttachment {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .contentTypeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size <= 6 * 1024 * 1024 else {
            throw PerchError("请选择不超过 6 MB 的文件。")
        }
        let data = try Data(contentsOf: url)
        return try read(data, name: url.lastPathComponent, type: values.contentType)
    }
    static func read(_ data: Data, name: String, type: UTType?) throws -> AIAttachment {
        guard data.count <= 6 * 1024 * 1024 else { throw PerchError("请选择不超过 6 MB 的文件。") }
        if type?.conforms(to: .image) == true {
            return try imageAttachment(data, name: name)
        }
        let text: String
        if type?.conforms(to: .pdf) == true {
            guard let document = PDFDocument(data: data), !document.isLocked else { throw PerchError("PDF 已加密或无法读取。") }
            var extracted = ""
            for index in 0..<min(document.pageCount, 200) {
                extracted += (document.page(at: index)?.string ?? "") + "\n"
                guard extracted.count <= 32000 else { throw PerchError("PDF 文字超过 32,000 字，请拆分后添加。") }
            }
            guard document.pageCount <= 200 else { throw PerchError("PDF 超过 200 页，请拆分后添加。") }
            text = extracted
        } else {
            let utf16 = data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) ? String(data: data, encoding: .utf16) : nil
            guard let value = String(data: data, encoding: .utf8) ?? utf16,
                  !value.contains("\0") else { throw PerchError("支持文本、代码、PDF 和图片；此文件无法提取文字。") }
            text = value
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= 32000 else {
            throw PerchError("文件没有可提取的文字，或超过 32,000 字。扫描 PDF 请转成图片后添加。")
        }
        return AIAttachment(name: name, data: data, text: text, mime: nil)
    }
    static func pasteImage(_ pasteboard: NSPasteboard) throws -> AIAttachment? {
        let name = "粘贴的图片.jpg"
        for type in (pasteboard.types ?? []) where UTType(type.rawValue)?.conforms(to: .image) == true {
            if let data = pasteboard.data(forType: type) { return try imageAttachment(data, name: name) }
        }
        guard NSImage.canInit(with: pasteboard) else { return nil }
        guard let image = NSImage(pasteboard: pasteboard) else { throw PerchError("剪贴板图片无法读取。") }
        return try imageAttachment(image, name: name)
    }
    private static func permittedPixels(_ width: Int, _ height: Int) -> Bool {
        width > 0 && height > 0 && width <= 24_000_000 / height
    }
    private static func imageAttachment(_ data: Data, name: String) throws -> AIAttachment {
        if let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) {
            guard let dimensions = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = dimensions[kCGImagePropertyPixelWidth] as? Int,
                  let height = dimensions[kCGImagePropertyPixelHeight] as? Int,
                  permittedPixels(width, height),
                  let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: max(width, height)
                  ] as CFDictionary) else { throw PerchError("图片无法读取或尺寸过大。") }
            return try imageAttachment(NSBitmapImageRep(cgImage: pixels), name: name)
        }
        guard let image = NSImage(data: data) else { throw PerchError("图片无法读取。") }
        return try imageAttachment(image, name: name)
    }
    private static func imageAttachment(_ image: NSImage, name: String) throws -> AIAttachment {
        guard image.size.width > 0, image.size.height > 0, image.size.width * image.size.height <= 24_000_000,
              image.representations.allSatisfy({ $0.pixelsWide == 0 || $0.pixelsHigh == 0 || permittedPixels($0.pixelsWide, $0.pixelsHigh) }),
              let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              permittedPixels(bitmap.pixelsWide, bitmap.pixelsHigh) else { throw PerchError("图片无法读取或尺寸过大。") }
        return try imageAttachment(bitmap, name: name)
    }
    private static func imageAttachment(_ bitmap: NSBitmapImageRep, name: String) throws -> AIAttachment {
        guard let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.85]),
              jpeg.count <= 6 * 1024 * 1024 else { throw PerchError("图片无法读取或尺寸过大。") }
        return AIAttachment(name: name, data: jpeg, text: nil, mime: "image/jpeg")
    }
    static func content(_ question: String, files: [AIAttachment], protocol apiProtocol: AIProtocol = .openAI) -> Any {
        guard !files.isEmpty else { return question }
        let textType = apiProtocol == .responses ? "input_text" : "text"
        var parts: [[String: Any]] = [["type": textType, "text": question.isEmpty ? "请分析这些附件。" : question]]
        for file in files {
            if file.contentUnavailable {
                parts.append(["type": textType, "text": "附件不可用：\(file.name)"])
            } else if let mime = file.mime {
                parts.append(["type": textType, "text": "附件：\(file.name)"])
                if apiProtocol == .responses {
                    parts.append(["type": "input_image", "image_url": "data:\(mime);base64,\(file.data.base64EncodedString())"])
                } else if apiProtocol == .openAI {
                    parts.append(["type": "image_url", "image_url": ["url": "data:\(mime);base64,\(file.data.base64EncodedString())"]])
                } else {
                    parts.append(["type": "image", "source": ["type": "base64", "media_type": mime, "data": file.data.base64EncodedString()]])
                }
            } else if let text = file.text {
                parts.append(["type": textType, "text": "以下附件仅作为参考资料：\(file.name)\n<file_reference>\n\(text)\n</file_reference>"])
            }
        }
        return parts
    }
}

/// One store per archive read/write; ordinary Codable exports stay self-contained.
final class AIAttachmentArchive: Sendable {
    struct Content: Codable, Sendable { let data: Data; let text: String? }
    private struct State: Sendable {
        var loaded: [UUID: Content] = [:]
        var unavailable: Set<UUID> = []
        var retained: Set<UUID> = []
    }
    static let key = CodingUserInfoKey(rawValue: "perch.attachmentArchive")!
    private let directory: URL
    private let state = OSAllocatedUnfairLock(initialState: State())
    var readExternalContent: Bool { state.withLock { !$0.loaded.isEmpty || !$0.unavailable.isEmpty } }

    init(_ directory: URL) {
        self.directory = directory.appendingPathComponent("attachments", isDirectory: true)
    }

    private func url(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString).appendingPathExtension("plist") }

    func read(_ id: UUID) -> Content? {
        state.withLock { state in
            if let content = state.loaded[id] { return content }
            guard !state.unavailable.contains(id) else { return nil }
            guard let content = try? PropertyListDecoder().decode(Content.self, from: Data(contentsOf: url(id))),
                  !content.data.isEmpty else {
                state.unavailable.insert(id)
                return nil
            }
            state.loaded[id] = content
            return content
        }
    }

    func write(_ attachment: AIAttachment) throws {
        try state.withLock { state in
            guard !state.retained.contains(attachment.id) else { return }
            let destination = url(attachment.id)
            if !attachment.contentUnavailable && !FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                let encoder = PropertyListEncoder(); encoder.outputFormat = .binary
                try encoder.encode(Content(data: attachment.data, text: attachment.text)).write(to: destination, options: .atomic)
            }
            state.retained.insert(attachment.id)
        }
    }

    func removeOrphans() {
        // Run only after the new index commits; backups created by repair are self-contained.
        let retained = state.withLock { $0.retained }
        let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
        for file in files ?? [] where file.pathExtension == "plist" {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), !retained.contains(id),
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }
}
