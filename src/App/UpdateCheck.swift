import AppKit
import SwiftUI

final class UpdateIndicatorButton: NSButton {
    var compact = false { didSet { if oldValue != compact { needsDisplay = true } } }
    var symbolName = "arrow.up.circle" { didSet { if oldValue != symbolName { needsDisplay = true } } }
    var versionText = "" { didSet { if oldValue != versionText { needsDisplay = true } } }
    var percentText = "" { didSet { if oldValue != percentText { needsDisplay = true } } }
    var progress: Double? {
        didSet {
            if oldValue != progress { needsDisplay = true }
        }
    }
    var accentColor = NSColor.systemBlue { didSet { needsDisplay = true } }
    var mutedColor = NSColor.secondaryLabelColor { didSet { needsDisplay = true } }
    var hoverBackground = NSColor.clear { didSet { syncHover(animated: false) } }
    private var hovered = false
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        focusRingType = .none
        setButtonType(.momentaryPushIn)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { nil }

    override var isEnabled: Bool {
        didSet {
            syncHover(animated: false)
            needsDisplay = true
        }
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, alphaValue > 0 else { return nil }
        let local = superview.map { convert(point, from: $0) } ?? point
        return bounds.contains(local) ? self : nil
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }
    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }
    private func setHovered(_ value: Bool) {
        guard hovered != value else { return }
        hovered = value
        syncHover(animated: true)
    }
    private func syncHover(animated: Bool) {
        guard let layer else { return }
        let color = (hovered && isEnabled ? hoverBackground : NSColor.clear).cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(!animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            CATransaction.setAnimationDuration(0.12)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        }
        layer.cornerRadius = Style.chromeRadius
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
        layer.backgroundColor = color
        CATransaction.commit()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { hovered = false }
        syncHover(animated: false)
    }

    override func draw(_ dirtyRect: NSRect) {
        let isProgress = progress != nil
        let alpha: CGFloat = isEnabled || isProgress ? 1 : 0.62
        let color = accentColor.withAlphaComponent(alpha)
        let iconSize = NSSize(width: 16, height: 16)
        let iconRect = compact
            ? NSRect(x: (bounds.width - iconSize.width) / 2,
                     y: (bounds.height - iconSize.height) / 2,
                     width: iconSize.width, height: iconSize.height)
            : NSRect(x: 8, y: (bounds.height - iconSize.height) / 2,
                     width: iconSize.width, height: iconSize.height)
        if let progress {
            drawProgressIcon(in: iconRect, progress: progress, color: color)
        } else {
            let symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
                .applying(.init(paletteColors: [color]))
            guard let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(symbolConfiguration) else { return }
            image.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        if compact { return }
        let percentColor = (accentColor.blended(withFraction: 0.12, of: .white) ?? accentColor)
            .withAlphaComponent(alpha)
        let percent: NSAttributedString? = percentText.isEmpty ? nil : NSAttributedString(
            string: percentText,
            attributes: [.font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold),
                         .foregroundColor: percentColor])
        let percentSize = percent?.size() ?? .zero
        if let percent {
            let percentRect = NSRect(x: bounds.width - 8 - percentSize.width,
                                     y: (bounds.height - percentSize.height) / 2,
                                     width: percentSize.width, height: percentSize.height)
            percent.draw(in: percentRect)
        }
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: color
        ]
        let attributedTitle = NSAttributedString(string: title, attributes: titleAttributes)
        let titleSize = attributedTitle.size()
        let version: NSAttributedString? = versionText.isEmpty ? nil : NSAttributedString(
            string: versionText,
            attributes: [.font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular),
                         .foregroundColor: mutedColor.withAlphaComponent(alpha)])
        let versionSize = version?.size() ?? .zero
        if let version {
            let versionRect = NSRect(x: bounds.width - 8 - versionSize.width,
                                     y: (bounds.height - versionSize.height) / 2,
                                     width: versionSize.width, height: versionSize.height)
            version.draw(in: versionRect)
        }
        let titleX: CGFloat = 8 + iconSize.width + 6
        let trailingWidth = max(percentSize.width, versionSize.width)
        let trailingInset = trailingWidth > 0 ? trailingWidth + 6 : 0
        let availableTitleWidth = max(0, bounds.width - titleX - 8 - trailingInset)
        let titleRect = NSRect(x: titleX,
                               y: (bounds.height - titleSize.height) / 2 - 0.5,
                               width: min(titleSize.width, availableTitleWidth),
                               height: titleSize.height)
        attributedTitle.draw(with: titleRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
    }

    private func drawProgressIcon(in rect: NSRect, progress: Double, color: NSColor) {
        let center = NSPoint(x: rect.midX, y: rect.midY)
        let radius: CGFloat = 6
        let lineWidth: CGFloat = 1.2
        let fraction = CGFloat(min(1, max(0, progress)))
        let track = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius,
                                                width: radius * 2, height: radius * 2))
        track.lineWidth = lineWidth
        color.withAlphaComponent(0.16).setStroke()
        track.stroke()
        if fraction > 0 {
            let arc = NSBezierPath()
            if fraction >= 1 {
                arc.appendOval(in: NSRect(x: center.x - radius, y: center.y - radius,
                                          width: radius * 2, height: radius * 2))
            } else {
                arc.appendArc(withCenter: center, radius: radius,
                              startAngle: isFlipped ? -90 : 90,
                              endAngle: isFlipped ? -90 + 360 * fraction : 90 - 360 * fraction,
                              clockwise: !isFlipped)
            }
            arc.lineWidth = lineWidth
            arc.lineCapStyle = .round
            color.setStroke()
            arc.stroke()
        }
        let scale = rect.width / 24
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(x: center.x + (x - 12) * scale,
                    y: center.y + (isFlipped ? y - 12 : 12 - y) * scale)
        }
        let arrow = NSBezierPath()
        arrow.move(to: point(12, 8))
        arrow.line(to: point(12, 16))
        arrow.move(to: point(8.6, 12.6))
        arrow.line(to: point(12, 16))
        arrow.line(to: point(15.4, 12.6))
        arrow.lineWidth = lineWidth
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        color.setStroke()
        arrow.stroke()
    }
}

extension UpdatePhase {
    var allowsUpdateAction: Bool {
        switch self {
        case .downloading, .staging, .installing: false
        case .idle, .ready, .failed: true
        }
    }
}

struct UpdateIndicator: NSViewRepresentable {
    let release: UpdateCheck.Release
    var phase: UpdatePhase = .idle
    var progress: Double?
    let compact: Bool
    var alignment: NSTextAlignment = .left
    var perform: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> UpdateIndicatorButton {
        let button = UpdateIndicatorButton()
        button.target = context.coordinator
        button.action = #selector(Coordinator.clicked(_:))
        return button
    }
    func updateNSView(_ button: UpdateIndicatorButton, context: Context) {
        context.coordinator.indicator = self
        let title: String
        let symbol: String
        let tip: String
        let enabled = phase.allowsUpdateAction
        let downloadProgress = min(1, max(0, progress ?? 0))
        let percent = Int((downloadProgress * 100).rounded())
        switch phase {
        case .idle:
            title = "发现新版本"; symbol = "arrow.up.circle"
            tip = "检测到新 \(release.version) 版，点击更新"
        case .downloading:
            title = "正在下载"; symbol = "arrow.down.circle"
            tip = "正在下载 \(release.version)… \(percent)%"
        case .staging:
            title = "正在校验"; symbol = "arrow.down.circle"
            tip = "正在校验 \(release.version)…"
        case .ready:
            title = "立即更新"; symbol = "arrow.up.circle"
            tip = "已下载 \(release.version)，点击替换并重启"
        case .installing:
            title = "正在更新"; symbol = "arrow.triangle.2.circlepath"
            tip = "正在更新到 \(release.version)…"
        case .failed(let message):
            title = "重试更新"; symbol = "arrow.clockwise.circle"
            tip = "更新失败：\(message)，点击重试"
        }
        button.title = compact ? "" : title
        button.compact = compact
        button.symbolName = symbol
        button.progress = phase == .downloading ? downloadProgress : nil
        button.percentText = !compact && phase == .downloading ? "\(percent)%" : ""
        button.versionText = !compact && phase == .ready ? release.version : ""
        let selection = PerchTheme.shared.selection
        button.accentColor = selection.accent
        button.mutedColor = selection.muted.withAlphaComponent(0.84)
        button.hoverBackground = selection.hover
        button.toolTip = tip
        button.setAccessibilityLabel("更新 Perch")
        button.setAccessibilityHelp(tip)
        button.isEnabled = enabled
        button.needsDisplay = true
    }

    final class Coordinator: NSObject {
        var indicator: UpdateIndicator
        init(_ indicator: UpdateIndicator) { self.indicator = indicator }
        @MainActor @objc func clicked(_ sender: NSButton) {
            indicator.perform()
        }
    }
}

enum UpdateSchedule {
    static let interval: TimeInterval = 3 * 60 * 60
    static let timerTolerance: TimeInterval = 5 * 60
    static let lastCheckKey = "updateLastCheckAt"

    static func lastCheck(in defaults: UserDefaults) -> Date? {
        let stamp = defaults.double(forKey: lastCheckKey)
        return stamp > 0 ? Date(timeIntervalSince1970: stamp) : nil
    }
    static func recordCheck(at date: Date = Date(), in defaults: UserDefaults) {
        defaults.set(date.timeIntervalSince1970, forKey: lastCheckKey)
    }
    static func isDue(lastCheck: Date?, now: Date = Date()) -> Bool {
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= interval
    }
    static func nextCheckDate(lastCheck: Date?, now: Date = Date()) -> Date {
        guard let lastCheck else { return now }
        let deadline = lastCheck.addingTimeInterval(interval)
        return deadline > now ? deadline : now
    }
}

private enum UpdateDialogArt {
    static let bird: NSImage? = {
        if let url = Bundle.main.url(forResource: "noto-bird", withExtension: "png"),
           let image = NSImage(contentsOf: url) { return image }
        return NSApplication.shared.applicationIconImage
    }()
}

struct UpdateConfirmationDialog: View {
    @ObservedObject private var theme = PerchTheme.shared
    let release: UpdateCheck.Release
    let interruptsAI: Bool
    let interruptsDownloads: Bool
    let cancel: () -> Void
    let confirm: () -> Void

    private var interruptionTitle: String {
        if interruptsAI && interruptsDownloads { return "有 AI 对话和下载尚未完成" }
        if interruptsAI { return "有 AI 对话正在执行" }
        if interruptsDownloads { return "有下载尚未完成" }
        return "更新并重启"
    }

    private var interruptionMessage: String {
        var message = "现在将更新到 \(release.version) 并重启。"
        if interruptsAI { message += "正在运行的对话和工具调用会中断，已生成的内容会保留。" }
        if interruptsDownloads { message += "正在进行或暂停的下载会中断。" }
        return message
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color(red: 28 / 255, green: 39 / 255, blue: 60 / 255).opacity(0.16)
                    .contentShape(Rectangle())
                    .onTapGesture {}
                    .accessibilityHidden(true)
                card
                    .frame(width: min(440, max(0, geometry.size.width - 44)))
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .ignoresSafeArea()
        .background(UpdateConfirmationKeyMonitor(cancel: cancel))
        .onExitCommand(perform: cancel)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                iconTile
                VStack(alignment: .leading, spacing: 0) {
                    Text(interruptionTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Style.ink)
                        .padding(.bottom, 5)
                    Text(interruptionMessage)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Style.ink.opacity(0.84))
                        .lineSpacing(5)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("更新包已下载并校验完成，选择「稍后更新」不会丢失本次下载。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Style.muted.opacity(0.82))
                        .padding(.top, 7)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                UpdateDialogButton(title: "仍然重启更新", kind: .destructive, action: confirm)
                UpdateDialogButton(title: "稍后更新", kind: .primary, isDefault: true, action: cancel)
            }
            .padding(.top, 17)
        }
        .padding(EdgeInsets(top: 20, leading: 20, bottom: 16, trailing: 20))
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(nsColor: theme.selection.paper))
                .shadow(color: Color(red: 28 / 255, green: 42 / 255, blue: 68 / 255).opacity(0.18),
                        radius: 28, x: 0, y: 10)
                .shadow(color: Color(red: 28 / 255, green: 42 / 255, blue: 68 / 255).opacity(0.08),
                        radius: 7, x: 0, y: 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color(nsColor: theme.selection.muted).opacity(0.24), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
    }

    private var iconTile: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10).fill(Style.hover)
            if let bird = UpdateDialogArt.bird {
                Image(nsImage: bird)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 31, height: 31)
            }
        }
        .frame(width: 38, height: 38)
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Style.line, lineWidth: 1))
        .accessibilityHidden(true)
    }
}

private struct UpdateDialogButton: View {
    enum Kind { case destructive, primary }
    @ObservedObject private var theme = PerchTheme.shared
    let title: String
    let kind: Kind
    var isDefault = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Group {
            if isDefault {
                button.keyboardShortcut(.defaultAction)
            } else {
                button
            }
        }
        .onHover { hovered = $0 }
        .accessibilityLabel(title)
    }

    private var button: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(foreground)
                .padding(.horizontal, 13)
                .frame(height: 29)
                .background(RoundedRectangle(cornerRadius: 7).fill(background))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(border, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .animation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeOut(duration: 0.12),
                   value: hovered)
    }

    private var foreground: Color {
        switch kind {
        case .primary: return .white
        case .destructive: return Style.danger
        }
    }
    private var background: Color {
        switch kind {
        case .primary:
            let accent = theme.selection.accent
            return Color(nsColor: hovered ? accent.blended(withFraction: 0.14, of: .black) ?? accent : accent)
        case .destructive:
            return hovered ? Style.dangerHover : Style.dangerSurface
        }
    }
    private var border: Color {
        switch kind {
        case .primary: return .clear
        case .destructive:
            return hovered ? Style.danger : Style.dangerBorder
        }
    }
}

private struct UpdateConfirmationKeyMonitor: NSViewRepresentable {
    let cancel: () -> Void

    final class Coordinator {
        var cancel: () -> Void
        private var monitor: Any?
        init(cancel: @escaping () -> Void) { self.cancel = cancel }
        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                if event.keyCode == 53 || event.keyCode == 36 || event.keyCode == 76 {
                    self.cancel()
                    return nil
                }
                return event
            }
        }
        func remove() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
        deinit { remove() }
    }
    func makeCoordinator() -> Coordinator { Coordinator(cancel: cancel) }
    func makeNSView(context: Context) -> NSView {
        context.coordinator.install()
        return NSView(frame: .zero)
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.cancel = cancel
    }
    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.remove()
    }
}

enum UpdateCheck {
    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知"
    }
    static let repositoryURL = URL(string: "https://github.com/ShawnKung/Perch")!
    static let apiBaseURL = URL(string: "https://api.github.com/repos/ShawnKung/Perch/releases")!
    static let releaseURL = URL(string: "https://github.com/ShawnKung/Perch/releases/latest")!
    static let feedURL = URL(string: "https://github.com/ShawnKung/Perch/releases.atom")!
    static let assetName = "Perch-macOS-arm64.zip"
    static let pageSize = 10
    static let historyCacheKey = "updateReleaseHistoryCache"

    static func releasesURL(page: Int) -> URL {
        var components = URLComponents(url: apiBaseURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "per_page", value: "\(pageSize)"),
            URLQueryItem(name: "page", value: "\(page)")
        ]
        return components.url!
    }

    static func releasesPageURL(page: Int) -> URL {
        var components = URLComponents(url: repositoryURL.appendingPathComponent("releases"),
                                       resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "page", value: "\(page)")]
        return components.url!
    }

    struct Release: Sendable, Equatable, Codable {
        let tag: String
        let version: String
        var notesHTML: String? = nil
        var publishedAt: Date? = nil
        var url: URL { UpdateCheck.repositoryURL.appendingPathComponent("releases/tag").appendingPathComponent(tag) }
        var downloadURL: URL {
            UpdateCheck.repositoryURL
                .appendingPathComponent("releases/download")
                .appendingPathComponent(tag)
                .appendingPathComponent(UpdateCheck.assetName)
        }
    }

    struct ReleasePage: Sendable, Equatable {
        var releases: [Release]
        var hasMore: Bool
    }

    struct CheckResult: Sendable, Equatable {
        var page: ReleasePage
        var latest: Release?
    }

    struct ReleaseHistory: Sendable, Equatable, Codable {
        var releases: [Release]
        var hasMore: Bool
        var pages: Int
        var fetchedAt: Date
    }

    private struct APIRelease: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let body_html: String?
        let published_at: String?
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static func parseDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        return isoFormatter.date(from: value)
    }

    private static func version(_ text: String) -> [Int]? {
        let parts = (text.hasPrefix("v") ? String(text.dropFirst()) : text)
            .split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let numbers = parts.compactMap { part -> Int? in
            guard !part.isEmpty, part.allSatisfy({ $0 >= "0" && $0 <= "9" }),
                  let number = Int(part), String(number) == part else { return nil }
            return number
        }
        return numbers.count == 3 ? numbers : nil
    }

    private static func newerVersion(_ tag: String, than current: String) throws -> String? {
        guard let available = version(tag), let installed = version(current) else {
            throw PerchError("更新页面未返回有效版本")
        }
        guard installed.lexicographicallyPrecedes(available) else { return nil }
        return String(tag.drop(while: { $0 == "v" }))
    }

    private static func version(_ left: [Int], isNewerThan right: [Int]) -> Bool {
        for index in 0..<3 {
            if left[index] != right[index] { return left[index] > right[index] }
        }
        return false
    }

    private static func normalized(_ releases: [Release]) -> [Release] {
        var seen = Set<String>()
        let unique = releases.filter { seen.insert($0.tag).inserted }
        return unique.sorted { left, right in
            guard let lhs = version(left.tag), let rhs = version(right.tag) else { return left.tag > right.tag }
            return version(lhs, isNewerThan: rhs)
        }
    }

    private static func makeRelease(from api: APIRelease) -> Release? {
        guard !api.draft, !api.prerelease, version(api.tag_name) != nil else { return nil }
        return Release(tag: api.tag_name,
                       version: String(api.tag_name.drop(while: { $0 == "v" })),
                       notesHTML: api.body_html,
                       publishedAt: parseDate(api.published_at))
    }

    static func newerRelease(in data: Data, than current: String) throws -> Release? {
        let release = try JSONDecoder().decode(APIRelease.self, from: data)
        guard let release = makeRelease(from: release) else { return nil }
        guard try newerVersion(release.tag, than: current) != nil else { return nil }
        return release
    }

    static func newerRelease(at url: URL, than current: String) throws -> Release? {
        guard url.scheme == "https", url.host == repositoryURL.host,
              url.pathComponents.dropLast().elementsEqual(repositoryURL.appendingPathComponent("releases/tag").pathComponents),
              let tag = url.pathComponents.last else {
            throw PerchError("更新页面未返回有效版本")
        }
        guard repositoryURL.appendingPathComponent("releases/tag").appendingPathComponent(tag) == url else {
            throw PerchError("更新页面未返回有效版本")
        }
        guard let version = try newerVersion(tag, than: current) else { return nil }
        return Release(tag: tag, version: version)
    }

    private static func hasNextPage(_ link: String?) -> Bool {
        guard let link else { return false }
        return link.contains("rel=\"next\"")
    }

    static func releases(page: Int = 1, current: String = UpdateCheck.currentVersion,
                         session: URLSession = .shared) async throws -> ReleasePage {
        guard page >= 1 else { throw PerchError("更新页面未返回有效版本") }
        var request = URLRequest(url: releasesURL(page: page), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github.html+json", forHTTPHeaderField: "Accept")
        request.setValue("Perch/\(current)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        // Exhausted unauthenticated quota: the public Atom feed carries both version links and notes in one request.
        if response.statusCode == 403, response.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0" {
            if page == 1 {
                return try await rateLimitedPage(current: current, session: session)
            }
            if let page = try? await webReleasesPage(page: page, current: current, session: session) {
                return page
            }
            throw PerchError("GitHub 暂时限制了更新记录请求，请稍后重试")
        }
        guard response.statusCode == 200 else { throw PerchError("检查更新失败（HTTP \(response.statusCode)）") }
        let items = try JSONDecoder().decode([APIRelease].self, from: data)
        return ReleasePage(releases: normalized(items.compactMap(makeRelease(from:))),
                           hasMore: hasNextPage(response.value(forHTTPHeaderField: "Link")))
    }

    static func checkForUpdate(current: String, session: URLSession = .shared) async throws -> CheckResult {
        guard version(current) != nil else { throw PerchError("更新页面未返回有效版本") }
        let page = try await releases(page: 1, current: current, session: session)
        let latest: Release?
        if let newest = page.releases.first, try newerVersion(newest.tag, than: current) != nil {
            latest = newest
        } else { latest = nil }
        return CheckResult(page: page, latest: latest)
    }

    static func latestRelease(current: String, session: URLSession = .shared) async throws -> Release? {
        try await checkForUpdate(current: current, session: session).latest
    }

    private static func latestReleaseRedirect(current: String, session: URLSession) async throws -> Release? {
        var request = URLRequest(url: releaseURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "HEAD"
        request.setValue("Perch/\(current)", forHTTPHeaderField: "User-Agent")
        let (_, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, let url = response.url else {
            throw URLError(.badServerResponse)
        }
        guard response.statusCode == 200 else { throw PerchError("检查更新失败（HTTP \(response.statusCode)）") }
        return try newerRelease(at: url, than: current)
    }

    private static func rateLimitedPage(current: String, session: URLSession) async throws -> ReleasePage {
        if let page = try? await atomReleases(current: current, session: session) { return page }
        if let release = try await latestReleaseRedirect(current: current, session: session) {
            return ReleasePage(releases: [release], hasMore: false)
        }
        return ReleasePage(releases: [], hasMore: false)
    }

    private static func atomReleases(current: String, session: URLSession) async throws -> ReleasePage {
        var request = URLRequest(url: feedURL, timeoutInterval: 5)
        request.setValue("Perch/\(current)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200, response.url == feedURL else {
            throw URLError(.badServerResponse)
        }
        let feed = ReleaseFeed()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = feed
        guard parser.parse() else { throw PerchError("更新页面未返回有效版本") }
        let releases: [Release] = feed.entries.compactMap { entry in
            guard let url = entry.url, url.scheme == "https", url.host == repositoryURL.host,
                  url.pathComponents.dropLast().elementsEqual(repositoryURL.appendingPathComponent("releases/tag").pathComponents),
                  let tag = url.pathComponents.last, version(tag) != nil,
                  repositoryURL.appendingPathComponent("releases/tag").appendingPathComponent(tag) == url else { return nil }
            return Release(tag: tag,
                           version: String(tag.drop(while: { $0 == "v" })),
                           notesHTML: entry.content,
                           publishedAt: parseDate(entry.updated))
        }
        guard !releases.isEmpty else { throw PerchError("更新页面未返回有效版本") }
        // The public Atom feed is capped at one page; a full page means older releases are not shown yet.
        return ReleasePage(releases: normalized(releases), hasMore: feed.entries.count >= pageSize)
    }

    private static func webReleasesPage(page: Int, current: String,
                                        session: URLSession) async throws -> ReleasePage {
        var request = URLRequest(url: releasesPageURL(page: page), cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 15)
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        request.setValue("Perch/\(current)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
              let html = String(data: data, encoding: .utf8) else {
            throw PerchError("GitHub 暂时限制了更新记录请求，请稍后重试")
        }
        return parseWebReleases(html, page: page)
    }

    private static func parseWebReleases(_ html: String, page: Int) -> ReleasePage {
        let ns = html as NSString
        let range = NSRange(html.startIndex..., in: html)
        let sectionPattern = "<section[^>]*\\bid=\"release-[^\"]*\"[^>]*>([\\s\\S]*?)</section>"
        let matches = (try? NSRegularExpression(pattern: sectionPattern))?
            .matches(in: html, range: range) ?? []
        let releases = matches.compactMap { match in
            parseWebRelease(ns.substring(with: match.range(at: 1)))
        }
        let nextPattern = "href=\"" + NSRegularExpression.escapedPattern(for: repositoryURL.path)
            + "/releases\\?page=\(page + 1)(?:&(?:amp;)?[^\"]*)?\""
        let hasMore = (try? NSRegularExpression(pattern: nextPattern))
            .map { $0.firstMatch(in: html, range: range) != nil } ?? false
        return ReleasePage(releases: normalized(releases), hasMore: hasMore)
    }

    private static func parseWebRelease(_ html: String) -> Release? {
        let ns = html as NSString
        let range = NSRange(html.startIndex..., in: html)
        let tagPattern = "href=\"" + NSRegularExpression.escapedPattern(for: repositoryURL.path)
            + "/releases/tag/([^\"]+)\""
        guard let tagMatch = (try? NSRegularExpression(pattern: tagPattern))?.firstMatch(in: html, range: range) else {
            return nil
        }
        let tag = ns.substring(with: tagMatch.range(at: 1))
        guard version(tag) != nil else { return nil }
        var publishedAt: Date?
        if let dateMatch = (try? NSRegularExpression(pattern: "datetime=\"([^\"]+)\""))?.firstMatch(in: html, range: range) {
            publishedAt = parseDate(ns.substring(with: dateMatch.range(at: 1)))
        }
        return Release(tag: tag,
                       version: String(tag.drop(while: { $0 == "v" })),
                       notesHTML: bodyContent(in: html),
                       publishedAt: publishedAt)
    }

    private static func bodyContent(in html: String) -> String? {
        guard let marker = html.range(of: "data-test-selector=\"body-content\""),
              let open = html[..<marker.lowerBound].range(of: "<div", options: .backwards),
              let openEnd = html[open.lowerBound...].range(of: ">") else { return nil }
        var depth = 1
        var index = openEnd.upperBound
        while index < html.endIndex, let next = html[index...].range(of: "<") {
            guard let close = html[next.lowerBound...].range(of: ">") else { return nil }
            let tag = html[next.lowerBound...close.upperBound].lowercased()
            let name = tag.dropFirst().prefix(while: { $0.isLetter || $0 == "/" })
            if name == "div" {
                if !tag.hasSuffix("/>") { depth += 1 }
            } else if name == "/div" {
                depth -= 1
                if depth == 0 { return String(html[openEnd.upperBound..<next.lowerBound]) }
            }
            index = close.upperBound
        }
        return nil
    }

    private struct AtomEntry {
        var url: URL?
        var content: String?
        var updated: String?
    }

    private final class ReleaseFeed: NSObject, XMLParserDelegate {
        var entries: [AtomEntry] = []
        private var current: AtomEntry?
        private var path: [String] = []
        private var buffer: String?

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            path.append(element)
            switch path {
            case ["feed", "entry"]:
                current = AtomEntry()
                buffer = nil
            case ["feed", "entry", "link"]:
                if attributes["rel"] == "alternate", let href = attributes["href"], let url = URL(string: href) {
                    current?.url = url
                }
            case ["feed", "entry", "content"] where attributes["type"] == "html":
                buffer = ""
            case ["feed", "entry", "updated"], ["feed", "entry", "published"]:
                if current?.updated == nil { buffer = "" }
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if buffer != nil { buffer?.append(string) }
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            if path == ["feed", "entry", "content"] {
                current?.content = buffer
                buffer = nil
            } else if path == ["feed", "entry", "updated"] || path == ["feed", "entry", "published"] {
                if let value = buffer, !value.isEmpty, current?.updated == nil { current?.updated = value }
                buffer = nil
            } else if path == ["feed", "entry"] {
                if let current { entries.append(current) }
                current = nil
                buffer = nil
            }
            if !path.isEmpty { path.removeLast() }
        }
    }
}
