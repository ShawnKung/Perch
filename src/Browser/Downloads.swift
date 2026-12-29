import AppKit
import SwiftUI
import WebKit
import Combine

enum DownloadsPage {
    static let url = URL(string: "perch://downloads")!
    static func matches(_ url: URL?) -> Bool {
        InternalPage.matches(url, host: "downloads")
    }
}

@MainActor
final class DownloadsPageBridge: NSObject, WKScriptMessageHandler {
    weak var web: WKWebView?
    weak var downloads: DownloadController?
    private var changes: AnyCancellable?
    private var theme: AnyCancellable?
    private var timer: Timer?
    private var icons: [String: String] = [:]

    func stop() {
        changes = nil; theme = nil; timer?.invalidate(); timer = nil; icons = [:]
    }
    deinit { timer?.invalidate() }
    func start() {
        guard changes == nil, let downloads else { update(); return }
        changes = downloads.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.update() }
        }
        theme = PerchTheme.shared.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.update() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        update()
    }
    func update() {
        guard let web, DownloadsPage.matches(web.url), let downloads else { return }
        PerchTheme.shared.update(web)
        let records = downloads.records.map { record -> [String: Any] in
            var icon = ""
            if record.available, let url = record.destination {
                if icons[url.path] == nil { icons[url.path] = InternalPage.icon(NSWorkspace.shared.icon(forFile: url.path)) }
                icon = icons[url.path] ?? ""
            }
            return ["id": record.id.uuidString, "name": record.filename, "detail": record.detail,
                    "available": record.available, "icon": icon, "completed": record.state == .completed,
                    "downloading": record.state == .downloading,
                    "paused": record.state == .paused, "busy": downloads.transitioning.contains(record.id),
                    "fraction": record.fraction.map { $0 as Any } ?? NSNull()]
        }
        InternalPage.update(["records": records, "error": downloads.storageError ?? ""], web: web)
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard InternalPage.accepts(message, web: web, matches: DownloadsPage.matches),
              let body = message.body as? [String: Any], let action = body["action"] as? String,
              let downloads else { return }
        if action == "ready" {
            start()
        } else if action == "clear" { downloads.clearFinished() }
        else if let raw = body["id"] as? String, let id = UUID(uuidString: raw),
                let record = downloads.records.first(where: { $0.id == id }) {
            switch action {
            case "open": downloads.open(record)
            case "reveal": downloads.reveal(record)
            case "copy": downloads.copyLink(record)
            case "remove": downloads.remove(id)
            case "pause": downloads.pause(id)
            case "resume": downloads.resume(id)
            case "cancel": downloads.cancel(id)
            default: break
            }
        }
    }
}

struct DownloadRecord: Identifiable, Codable {
    enum State: String, Codable { case downloading, paused, completed, failed, cancelled }
    var id = UUID()
    var source: URL
    var filename: String
    var date = Date()
    var destination: URL?
    var received: Int64 = 0
    var total: Int64 = -1
    var state: State = .downloading
    var failure: String?

    var fraction: Double? {
        total > 0 ? min(1, max(0, Double(received) / Double(total))) : nil
    }
    var available: Bool {
        guard state == .completed, let destination, destination.isFileURL else { return false }
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: destination.path, isDirectory: &directory) && !directory.boolValue
    }
    var detail: String {
        switch state {
        case .downloading:
            let size = Self.wholeSize(received)
            return total > 0 ? "\(size) / \(Self.wholeSize(total))" : "\(size) · 下载中"
        case .failed: return failure ?? "下载失败"
        case .paused: return "已暂停 · \(Self.wholeSize(received))"
        case .cancelled: return "已取消下载"
        case .completed:
            return available ? "\(Self.wholeSize(received)) · \(date.formatted(date: .abbreviated, time: .shortened))" : "找不到文件"
        }
    }

    private static func wholeSize(_ bytes: Int64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB", "PB", "EB"]
        var size = Double(max(0, bytes))
        var unit = 0
        while size.rounded() >= 1_000, unit < units.count - 1 {
            size /= 1_000
            unit += 1
        }
        return "\(Int64(size.rounded()).formatted()) \(units[unit])"
    }
}

@MainActor
final class DownloadController: NSObject, ObservableObject, WKDownloadDelegate {
    @Published private(set) var records: [DownloadRecord] = []
    @Published private(set) var storageError: String?
    @Published private(set) var transitioning: Set<UUID> = []
    private let defaults: UserDefaults
    private let directory: URL
    private var protectedStorage = false
    private struct Task {
        var download: WKDownload
        let id: UUID
        let dataStore: WKWebsiteDataStore
        var destination: URL?
        var temporary: URL?
    }
    private var active: [ObjectIdentifier: Task] = [:]
    private struct PausedTransfer {
        let dataStore: WKWebsiteDataStore
        let destination: URL
        let temporary: URL
        let data: Data
    }
    private var paused: [UUID: PausedTransfer] = [:]
    private var progressTimer: Timer?
    let started = PassthroughSubject<Date, Never>()
    var isDownloading: Bool { !active.isEmpty }
    var progressRecord: DownloadRecord? {
        records.first(where: { $0.state == .downloading })
    }

    init(defaults: UserDefaults, directory: URL? = nil) {
        self.defaults = defaults
        self.directory = directory ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        super.init()
        if let data = defaults.data(forKey: "downloads") {
            do {
                records = try JSONDecoder().decode([DownloadRecord].self, from: data)
                guard Set(records.map(\.id)).count == records.count,
                      records.allSatisfy({ $0.destination == nil || $0.destination?.isFileURL == true }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                for index in records.indices where [.downloading, .paused].contains(records[index].state) {
                    try? FileManager.default.removeItem(at: temporaryFile(for: records[index].id))
                    records[index].state = .failed
                    records[index].failure = "下载已中断"
                }
            } catch {
                records = []; protectedStorage = true
                storageError = "下载记录无法读取，已保留原数据。"
            }
        } else if defaults.object(forKey: "downloads") != nil {
            protectedStorage = true; storageError = "下载记录无法读取，已保留原数据。"
        }
    }

    deinit { progressTimer?.invalidate() }

    func receive(_ download: WKDownload, in webView: WKWebView) {
        let record = DownloadRecord(source: download.originalRequest?.url ?? URL(string: "about:blank")!,
                                    filename: download.originalRequest?.url?.lastPathComponent ?? "下载文件")
        records.insert(record, at: 0)
        activate(Task(download: download, id: record.id, dataStore: webView.configuration.websiteDataStore))
        started.send(Date())
        save()
    }

    private func activate(_ task: Task) {
        active[ObjectIdentifier(task.download)] = task
        task.download.delegate = self
        if progressTimer == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.publishProgress() }
            }
            RunLoop.main.add(timer, forMode: .common)
            progressTimer = timer
        }
    }

    private func deactivate(_ key: ObjectIdentifier) {
        active[key] = nil
        if active.isEmpty { progressTimer?.invalidate(); progressTimer = nil }
    }

    func pause(_ id: UUID) { stop(id, forPause: true) }
    func cancel(_ id: UUID) {
        guard !transitioning.contains(id) else { return }
        if let transfer = paused.removeValue(forKey: id) {
            try? FileManager.default.removeItem(at: transfer.temporary)
            setStopped(id, state: .cancelled)
        } else {
            stop(id, forPause: false)
        }
    }

    private func stop(_ id: UUID, forPause: Bool) {
        guard !transitioning.contains(id), let (key, task) = active.first(where: { $0.value.id == id }) else { return }
        transitioning.insert(id)
        task.download.cancel { [weak self] data in
            guard let self, let task = self.active[key] else { return }
            self.deactivate(key)
            self.transitioning.remove(id)
            if forPause, self.records.contains(where: { $0.id == id }),
               let data, let temporary = task.temporary, let destination = task.destination {
                self.paused[id] = PausedTransfer(dataStore: task.dataStore, destination: destination,
                                                 temporary: temporary, data: data)
                self.setStopped(id, state: .paused, received: task.download.progress.completedUnitCount)
            } else {
                if let temporary = task.temporary { try? FileManager.default.removeItem(at: temporary) }
                self.setStopped(id, state: forPause ? .failed : .cancelled,
                                failure: forPause ? "此下载无法断点续传" : nil)
            }
        }
    }

    func resume(_ id: UUID) {
        guard !transitioning.contains(id), let transfer = paused.removeValue(forKey: id) else { return }
        transitioning.insert(id)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = transfer.dataStore
        let web = WKWebView(frame: .zero, configuration: configuration)
        // WebKit resumes to the original partial path. A separate view keeps the original session
        // without requiring the tab or preview that started the download to remain open.
        web.resumeDownload(fromResumeData: transfer.data) { [weak self, web] download in
            withExtendedLifetime(web) {
                guard let self else { return }
                self.activate(Task(download: download, id: id, dataStore: transfer.dataStore,
                                   destination: transfer.destination, temporary: transfer.temporary))
                self.transitioning.remove(id)
                self.setStopped(id, state: .downloading)
            }
        }
    }

    private func setStopped(_ id: UUID, state: DownloadRecord.State, failure: String? = nil, received: Int64? = nil) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        if let received { records[index].received = max(records[index].received, received) }
        records[index].state = state
        records[index].failure = failure
        save()
    }

    private func temporaryFile(for id: UUID) -> URL {
        directory.appendingPathComponent(".perch-download-\(id.uuidString)")
    }

    private func publishProgress() {
        let progress = Dictionary(uniqueKeysWithValues: active.values.map { ($0.id, $0.download.progress) })
        var snapshot = records
        var changed = false
        for index in snapshot.indices {
            guard let progress = progress[snapshot[index].id] else { continue }
            let received = progress.completedUnitCount
            let total = progress.totalUnitCount > 0 ? progress.totalUnitCount : snapshot[index].total
            guard received != snapshot[index].received || total != snapshot[index].total else { continue }
            snapshot[index].received = received
            snapshot[index].total = total
            changed = true
        }
        if changed { records = snapshot }
    }

    static func destination(filename: String, directory: URL, reserved: Set<URL>) -> URL {
        let name = (filename as NSString).lastPathComponent
        let safeName = name.isEmpty || name == "." || name == ".." ? "下载文件" : name
        let base = directory.appendingPathComponent(safeName)
        var result = base
        var number = 1
        while reserved.contains(result) || FileManager.default.fileExists(atPath: result.path) {
            let ext = base.pathExtension
            let stem = ext.isEmpty ? safeName : base.deletingPathExtension().lastPathComponent
            result = directory.appendingPathComponent("\(stem) (\(number))" + (ext.isEmpty ? "" : ".\(ext)"))
            number += 1
        }
        return result
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let key = ObjectIdentifier(download)
        guard let id = active[key]?.id else { completionHandler(nil); return }
        if let temporary = active[key]?.temporary { completionHandler(temporary); return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let reserved = Set(active.values.compactMap(\.destination) + paused.values.map(\.destination))
            let url = Self.destination(filename: suggestedFilename, directory: directory, reserved: reserved)
            let temporary = temporaryFile(for: id)
            active[key]?.destination = url
            active[key]?.temporary = temporary
            if let index = records.firstIndex(where: { $0.id == id }) {
                records[index].destination = url
                records[index].filename = url.lastPathComponent
                records[index].total = response.expectedContentLength
                save()
            }
            completionHandler(temporary)
        } catch {
            finish(download, error: error)
            completionHandler(nil)
        }
    }

    func downloadDidFinish(_ download: WKDownload) { finish(download, error: nil) }
    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        finish(download, error: error)
    }
    private func finish(_ download: WKDownload, error: Error?) {
        let key = ObjectIdentifier(download)
        guard let task = active[key] else { return }
        var failure = error
        if error == nil, let temporary = task.temporary, let destination = task.destination {
            do {
                // A file created outside Perch during the transfer must never be overwritten.
                let url = Self.destination(filename: destination.lastPathComponent, directory: directory,
                                           reserved: Set(active.values.filter { $0.id != task.id }.compactMap(\.destination)
                                               + paused.values.map(\.destination)))
                try (temporary as NSURL).setResourceValue([
                    "LSQuarantineType": "LSQuarantineTypeWebDownload",
                    "LSQuarantineAgentName": "Perch",
                    "LSQuarantineDataURL": task.download.originalRequest?.url ?? URL(string: "about:blank")!
                ], forKey: .quarantinePropertiesKey)
                try FileManager.default.moveItem(at: temporary, to: url)
                if let index = records.firstIndex(where: { $0.id == task.id }) {
                    records[index].destination = url
                    records[index].filename = url.lastPathComponent
                }
            } catch { failure = error }
        }
        if let index = records.firstIndex(where: { $0.id == task.id }) {
            records[index].received = download.progress.completedUnitCount
            records[index].state = failure == nil ? .completed : .failed
            records[index].failure = failure?.localizedDescription
            if failure == nil, let url = records[index].destination {
                if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    records[index].received = Int64(size)
                }
            }
        }
        if let temporary = task.temporary { try? FileManager.default.removeItem(at: temporary) }
        deactivate(key)
        transitioning.remove(task.id)
        save()
    }

    func remove(_ id: UUID) {
        if let transfer = paused.removeValue(forKey: id) { try? FileManager.default.removeItem(at: transfer.temporary) }
        records.removeAll { $0.id == id }; save()
    }
    func clear() {
        for transfer in paused.values { try? FileManager.default.removeItem(at: transfer.temporary) }
        paused.removeAll()
        records.removeAll(); save()
    }
    func clearFinished() {
        records.removeAll { $0.state != .downloading && $0.state != .paused }
        save()
    }
    private func save() {
        guard !protectedStorage else { return }
        do { defaults.set(try JSONEncoder().encode(records), forKey: "downloads") }
        catch { storageError = "下载记录保存失败：\(error.localizedDescription)" }
    }
    func refreshFiles() { objectWillChange.send() }
    func open(_ record: DownloadRecord) {
        guard record.available, let url = record.destination else { refreshFiles(); return }
        NSWorkspace.shared.open(url)
    }
    func reveal(_ record: DownloadRecord) {
        guard record.available, let url = record.destination else { refreshFiles(); return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    func copyLink(_ record: DownloadRecord) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(record.source.absoluteString, forType: .string)
    }
}

struct DownloadToolbarButton: View {
    @ObservedObject var downloads: DownloadController
    let openAll: () -> Void
    @State private var pulse: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let pulseDuration = 0.45
    private static let pulseCount = 2
    var body: some View {
        Group {
        if !downloads.records.isEmpty {
            PerchPopupButton(circularFeedback: true, trigger: {
                ZStack {
                    if let record = downloads.progressRecord {
                        Image(systemName: "arrow.down").font(.system(size: 10, weight: .semibold))
                        DownloadRing(fraction: record.fraction)
                    } else {
                        ToolbarIcon(kind: .download)
                    }
                }.frame(width: 28, height: 28).contentShape(Rectangle())
                    .overlay {
                        if let pulse {
                            TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                                let cycles = max(0, context.date.timeIntervalSince(pulse) / Self.pulseDuration)
                                let time = cycles < Double(Self.pulseCount) ? cycles - cycles.rounded(.down) : 1
                                Circle().strokeBorder(Style.accent, lineWidth: 1.5)
                                    .frame(width: 23, height: 23)
                                    .scaleEffect(reduceMotion ? 1 : 1 + 0.22 * time)
                                    .opacity(0.7 * (1 - time) * (1 - time))
                            }.allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
            }) { dismiss in
                DownloadsList(downloads: downloads, recent: true) {
                    dismiss(); openAll()
                }.frame(width: 390).frame(idealHeight: 350, maxHeight: 490)
            }.accessibilityLabel("近期下载任务")
                .toolbarHint("下载")
                .foregroundStyle(Style.muted).arrowCursor()
                .accessibilityValue(downloads.progressRecord?.fraction.map { "\(Int($0 * 100))%" } ??
                    (downloads.progressRecord == nil ? "下载已完成" : "下载中"))
        }
        }
        .onReceive(downloads.started) { pulse = $0 }
        .task(id: pulse) {
            guard pulse != nil else { return }
            do { try await Task.sleep(for: .seconds(Self.pulseDuration * Double(Self.pulseCount))) }
            catch { return }
            pulse = nil
        }
    }
}

struct DownloadRing: View {
    let fraction: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ZStack {
            Circle().stroke(Style.line, lineWidth: 2)
            if let fraction {
                Circle().trim(from: 0, to: fraction).stroke(Style.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: fraction)
            } else {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
                    Circle().trim(from: 0, to: 0.25).stroke(Style.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(reduceMotion ? -90 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360))
                }
            }
        }.frame(width: 20, height: 20).accessibilityHidden(true)
    }
}

struct DownloadsList: View {
    @ObservedObject var downloads: DownloadController
    var recent = false
    var openAll: (() -> Void)?
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(recent ? "近期下载任务" : "下载记录").font(.system(size: recent ? 15 : 22, weight: .semibold))
                Spacer()
                Button("全部清空") { downloads.clear() }.buttonStyle(.plain)
                    .foregroundStyle(Style.muted).disabled(downloads.records.isEmpty)
                    .help("仅清空记录，保留文件和正在进行的下载")
            }.padding(recent ? 16 : 24)
            if let error = downloads.storageError { Text(error).font(.caption).foregroundStyle(Style.muted).padding(8) }
            ScrollView {
                LazyVStack(spacing: recent ? 2 : 8) {
                    if downloads.records.isEmpty {
                        Text("暂无下载记录").foregroundStyle(Style.muted).frame(maxWidth: .infinity).padding(40)
                    }
                    ForEach(recent ? Array(downloads.records.prefix(8)) : downloads.records) { record in
                        DownloadRow(downloads: downloads, record: record)
                    }
                }.padding(.horizontal, recent ? 8 : 24).padding(.bottom, 12)
            }
            if recent, let openAll {
                Divider()
                Button(action: openAll) {
                    HStack {
                        Text("完整的下载记录")
                        Spacer()
                        Image(systemName: "arrow.up.right")
                    }.padding(16).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("完整的下载记录")
            }
        }
        .background(Style.paper)
        .onAppear { downloads.refreshFiles() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in downloads.refreshFiles() }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in downloads.refreshFiles() }
    }
}

struct DownloadRow: View {
    @ObservedObject var downloads: DownloadController
    let record: DownloadRecord
    @State private var hovered = false
    @FocusState private var focusedAction: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var canStop: Bool { record.state == .downloading || record.state == .paused }
    private var unavailable: Bool { !canStop && !record.available }
    private var secondaryInk: Color { unavailable ? Color(.sRGB, white: 109.0 / 255.0) : Style.muted }
    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                if record.state == .downloading {
                    fileLabel.accessibilityElement(children: .combine).foregroundStyle(Style.ink)
                } else {
                    Button { downloads.open(record) } label: { fileLabel }
                        .buttonStyle(.plain).disabled(!record.available).accessibilityLabel(record.filename)
                        .foregroundStyle(record.available ? Style.ink : secondaryInk)
                }
                HStack(spacing: 2) {
                    action("link", label: "复制下载链接") { downloads.copyLink(record) }
                    if canStop {
                        let paused = record.state == .paused
                        let busy = downloads.transitioning.contains(record.id)
                        action(paused ? "play" : "pause", label: paused ? "继续下载" : "暂停下载", disabled: busy) {
                            if paused { downloads.resume(record.id) } else { downloads.pause(record.id) }
                        }
                        action("xmark.circle", label: "取消下载", disabled: busy) { downloads.cancel(record.id) }
                    } else {
                        action("folder", label: "在文件夹中显示", disabled: !record.available) { downloads.reveal(record) }
                        action("xmark", label: "删除下载记录") { downloads.remove(record.id) }
                    }
                }.opacity(hovered || focusedAction != nil ? 1 : 0).allowsHitTesting(hovered || focusedAction != nil)
            }
            DownloadBar(fraction: record.fraction, state: record.state)
        }
        .padding(10).background(hovered ? Style.line.opacity(0.45) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .background(NativeHoverRegion(changed: { value in
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { hovered = value }
            if value { downloads.refreshFiles() }
        }))
        .accessibilityAction(named: "复制下载链接") { downloads.copyLink(record) }
        .accessibilityAction(named: "在文件夹中显示") { downloads.reveal(record) }
        .accessibilityAction(named: "删除下载记录") { downloads.remove(record.id) }
    }
    private var fileLabel: some View {
        HStack(spacing: 12) {
            Group {
                if let url = record.destination, record.available {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().scaledToFit()
                } else { Image(systemName: "doc").foregroundStyle(secondaryInk) }
            }.frame(width: 28, height: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(record.filename).font(.system(size: 13, weight: unavailable ? .regular : .medium)).lineLimit(1)
                Text(record.detail).font(.system(size: 11)).foregroundStyle(secondaryInk).lineLimit(1)
            }
            Spacer(minLength: 0)
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
    private func action(_ symbol: String, label: String, disabled: Bool = false, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: symbol).font(.system(size: 12)).frame(width: 24, height: 28).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(disabled).help(label).accessibilityLabel(label)
            .focused($focusedAction, equals: symbol)
    }
}

private struct DownloadBar: View {
    let fraction: Double?
    let state: DownloadRecord.State
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = 0.0
    @State private var visible = false
    @State private var mounted = false
    @State private var ending = false
    @State private var generation = 0

    private var active: Bool { state == .downloading || state == .paused }
    private var paused: Bool { state == .paused }

    var body: some View {
        Group {
            if mounted {
                GeometryReader { geometry in
                    let width = geometry.size.width
                    Capsule().fill(Style.line)
                        .overlay(alignment: .leading) {
                            if fraction != nil {
                                Capsule().fill(paused ? Style.muted : Style.accent).frame(width: width * shown)
                            } else if paused {
                                Capsule().fill(Style.muted).frame(width: width / 3).offset(x: width / 3)
                            } else {
                                TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
                                    let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
                                    Capsule().fill(Style.accent).frame(width: width / 3)
                                        .offset(x: reduceMotion ? width / 3 : width * (phase * 4 / 3 - 1 / 3))
                                }
                            }
                        }
                        .clipShape(Capsule())
                }
                .frame(height: 2)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: shown)
                .opacity(visible ? 1 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: visible)
                .accessibilityLabel("下载进度")
                .accessibilityValue(fraction.map { "\(Int($0 * 100))%" } ?? (paused ? "已暂停" : "下载中"))
            }
        }
        .onAppear { sync() }
        .onChange(of: fraction) { _ in sync() }
        .onChange(of: state) { _ in sync() }
        .onDisappear { generation += 1 }
    }

    private func sync() {
        if active {
            generation += 1
            ending = false
            if !mounted {
                mounted = true
                visible = true
                shown = fraction ?? 0
            } else {
                visible = true
                if let fraction { shown = fraction }
            }
            return
        }
        guard mounted, !ending else { return }
        ending = true
        generation += 1
        let token = generation
        guard !reduceMotion else {
            visible = false
            mounted = false
            shown = 0
            return
        }
        let needsWidth = state == .completed && fraction != nil && shown < 0.999
        if needsWidth { shown = 1 }
        Task { @MainActor in
            if needsWidth {
                try? await Task.sleep(for: .milliseconds(320))
                guard token == generation else { return }
            }
            visible = false
            try? await Task.sleep(for: .milliseconds(180))
            guard token == generation else { return }
            mounted = false
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { shown = 0 }
        }
    }
}
