import AppKit
import ImageIO
import SwiftUI

enum BarIconMode: String, Codable, Equatable {
    case silhouette
    case defaultIcon
    case fixed
}

enum IconLibrary {
    struct Item {
        let symbol: String
        let title: String
    }

    static let items: [Item] = [
        Item(symbol: "globe", title: "地球"),
        Item(symbol: "house", title: "主页"),
        Item(symbol: "star", title: "星标"),
        Item(symbol: "bookmark", title: "书签"),
        Item(symbol: "heart", title: "喜欢"),
        Item(symbol: "bolt", title: "灵感"),
        Item(symbol: "flame", title: "热门"),
        Item(symbol: "leaf", title: "生活"),
        Item(symbol: "folder", title: "文件夹"),
        Item(symbol: "briefcase", title: "工作"),
        Item(symbol: "book", title: "阅读"),
        Item(symbol: "graduationcap", title: "学习"),
        Item(symbol: "terminal", title: "终端"),
        Item(symbol: "chevron.left.forwardslash.chevron.right", title: "代码"),
        Item(symbol: "envelope", title: "邮件"),
        Item(symbol: "calendar", title: "日历"),
        Item(symbol: "clock", title: "时间"),
        Item(symbol: "bell", title: "提醒"),
        Item(symbol: "lightbulb", title: "想法"),
        Item(symbol: "cart", title: "购物"),
        Item(symbol: "music.note", title: "音乐"),
        Item(symbol: "camera", title: "相机"),
        Item(symbol: "gamecontroller", title: "游戏"),
        Item(symbol: "airplane", title: "出行"),
        Item(symbol: "wrench.and.screwdriver", title: "工具"),
        Item(symbol: "chart.bar", title: "数据"),
        Item(symbol: "person", title: "个人"),
        Item(symbol: "bubble.left", title: "对话"),
        Item(symbol: "checkmark.circle", title: "任务"),
        Item(symbol: "paperplane", title: "发送"),
        Item(symbol: "safari", title: "浏览"),
        Item(symbol: "magnifyingglass", title: "搜索"),
        Item(symbol: "sparkles", title: "智能"),
        Item(symbol: "link", title: "链接"),
        Item(symbol: "doc.text", title: "文档"),
        Item(symbol: "list.bullet.rectangle", title: "清单"),
        Item(symbol: "newspaper", title: "资讯"),
        Item(symbol: "pencil", title: "笔记"),
        Item(symbol: "cloud", title: "云端"),
        Item(symbol: "server.rack", title: "服务器"),
        Item(symbol: "lock", title: "私密"),
        Item(symbol: "gearshape", title: "设置"),
        Item(symbol: "person.2", title: "团队"),
        Item(symbol: "map", title: "地图"),
        Item(symbol: "headphones", title: "音频"),
        Item(symbol: "film", title: "影视"),
        Item(symbol: "paintpalette", title: "设计"),
        Item(symbol: "shippingbox", title: "项目")
    ]

    static func title(for symbol: String?) -> String? {
        guard let symbol else { return nil }
        return items.first { $0.symbol == symbol }?.title
    }
}

@MainActor
enum BarIconRenderer {
    private static var cachedDefault: NSImage?

    static func symbolImage(_ name: String, pointSize: CGFloat = 15) -> NSImage? {
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil),
              let image = symbol.withSymbolConfiguration(.init(pointSize: pointSize, weight: .semibold)) else { return nil }
        image.isTemplate = true
        return image
    }

    static func defaultImage() -> NSImage {
        if let cachedDefault { return cachedDefault }
        var result: NSImage?
        if let url = Bundle.main.url(forResource: "noto-bird", withExtension: "png"),
           let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
               kCGImageSourceCreateThumbnailFromImageAlways: true,
               kCGImageSourceThumbnailMaxPixelSize: 72,
               kCGImageSourceCreateThumbnailWithTransform: true
           ] as CFDictionary) {
            let image = NSImage(cgImage: thumbnail, size: NSSize(width: 18, height: 18))
            image.isTemplate = true
            result = image
        }
        if result == nil { result = symbolImage("globe") }
        let image = result ?? NSImage(size: NSSize(width: 18, height: 18))
        cachedDefault = image
        return image
    }

    static func image(for tab: Tab?, mode: BarIconMode, symbol: String?, defaults: UserDefaults) -> NSImage {
        switch mode {
        case .silhouette:
            return tab.map { SiteSilhouette.image(for: $0, defaults: defaults) } ?? SiteSilhouette.fallbackImage()
        case .defaultIcon:
            return defaultImage()
        case .fixed:
            return symbol.flatMap { symbolImage($0) } ?? defaultImage()
        }
    }
}

@MainActor
final class IconLibraryPicker: NSObject, NSWindowDelegate {
    private static var current: IconLibraryPicker?
    private let panel = NSPanel(contentRect: .zero,
                                styleMask: [.titled, .closable],
                                backing: .buffered, defer: false)
    private let onPick: (String) -> Void

    private init(currentSymbol: String?, onPick: @escaping (String) -> Void) {
        self.onPick = onPick
        super.init()
        panel.title = "菜单栏图标库"
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.delegate = self
        let host = NSHostingController(rootView: IconLibraryView(current: currentSymbol) { [weak self] symbol in
            self?.pick(symbol)
        })
        panel.contentViewController = host
        panel.setContentSize(host.view.fittingSize)
    }

    static func present(currentSymbol: String?, onPick: @escaping (String) -> Void) {
        current?.close()
        let picker = IconLibraryPicker(currentSymbol: currentSymbol, onPick: onPick)
        current = picker
        NSApp.activate(ignoringOtherApps: true)
        picker.panel.center()
        picker.panel.makeKeyAndOrderFront(nil)
    }

    private func pick(_ symbol: String) {
        let callback = onPick
        panel.close()
        callback(symbol)
    }

    private func close() {
        panel.close()
    }

    func windowWillClose(_ notification: Notification) {
        if Self.current === self { Self.current = nil }
    }
}

private struct IconLibraryView: View {
    let current: String?
    let onPick: (String) -> Void

    var body: some View {
        Grid(horizontalSpacing: 4, verticalSpacing: 4) {
            ForEach(Array(stride(from: 0, to: IconLibrary.items.count, by: 8)), id: \.self) { start in
                GridRow {
                    ForEach(IconLibrary.items.dropFirst(start).prefix(8), id: \.symbol) { item in
                        Button { onPick(item.symbol) } label: {
                            Image(systemName: item.symbol)
                                .font(.system(size: 17, weight: .regular))
                                .frame(width: 34, height: 34)
                                .foregroundStyle(current == item.symbol ? Color.accentColor : Color.primary)
                                .background(current == item.symbol ? Color.accentColor.opacity(0.16) : Color.clear)
                                .clipShape(RoundedRectangle(cornerRadius: 7))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(item.title)
                        .accessibilityLabel(item.title)
                        .accessibilityAddTraits(current == item.symbol ? .isSelected : [])
                    }
                }
            }
        }
        .padding(12)
        .fixedSize()
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
