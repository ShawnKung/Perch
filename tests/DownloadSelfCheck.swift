import AppKit
import SwiftUI
import WebKit

@MainActor
enum DownloadSelfCheck {
    static func data() throws {
        let suite = "dev.perch.downloads.data.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("fixture.txt")
        try Data("fixture".utf8).write(to: file)
        var record = DownloadRecord(source: URL(string: "https://fixture.invalid/file")!, filename: "fixture.txt")
        record.destination = file; record.state = .completed; record.received = 7; record.total = 7
        precondition(record.available && record.fraction == 1)
        precondition(DownloadController.destination(filename: "../../fixture.txt", directory: directory, reserved: []) ==
                     directory.appendingPathComponent("fixture (1).txt"))
        precondition(DownloadController.destination(filename: "fixture.txt", directory: directory,
                                                    reserved: [directory.appendingPathComponent("fixture (1).txt")]) ==
                     directory.appendingPathComponent("fixture (2).txt"))
        defaults.set(try JSONEncoder().encode([record]), forKey: "downloads")
        let downloads = DownloadController(defaults: defaults, directory: directory)
        precondition(downloads.records.count == 1 && downloads.records[0].available)
        try FileManager.default.removeItem(at: file)
        precondition(!downloads.records[0].available)
        downloads.clearFinished()
        precondition(DownloadController(defaults: defaults).records.isEmpty)
        record.state = .downloading
        defaults.set(try JSONEncoder().encode([record]), forKey: "downloads")
        precondition(DownloadController(defaults: defaults).records[0].state == .failed)
        let malformed = Data("invalid fixture".utf8)
        defaults.set(malformed, forKey: "downloads")
        let corrupt = DownloadController(defaults: defaults)
        corrupt.clearFinished()
        precondition(corrupt.storageError != nil && defaults.data(forKey: "downloads") == malformed)
        precondition(DownloadsPage.matches(URL(string: "perch://downloads/")))
        for raw in ["perch://downloads.evil", "perch://downloads/path", "perch://downloads?x=1",
                    "perch://user@downloads", "https://downloads"] {
            precondition(!DownloadsPage.matches(URL(string: raw)))
        }
        precondition(URLInput.parse("perch://downloads", search: false) == nil,
                     "Internal navigation must not widen bookmark or external URL validation")
        precondition(URLInput.parseNavigation(" PERCH://downloads/ ", search: false) == DownloadsPage.url)
        var group = TabGroup(name: "Downloads")
        var tab = Tab(title: "下载记录", address: DownloadsPage.url.absoluteString)
        tab.groupID = group.id; group.hiddenTabs = [tab]
        try TabGroup.validateStoredTabs([group])
        defaults.set(try JSONEncoder().encode([group]), forKey: "tabGroups")
        let store = Store(defaults: defaults, downloadDirectory: directory)
        store.openTabGroup(group.id)
        precondition(store.tabs.count == 1 && DownloadsPage.matches(URL(string: store.tabs[0].address)))
        precondition(store.browser?.downloads === store.downloads)
        print("PASS: download persistence, missing files, safe duplicate filenames, interruption, corrupt-data preservation and internal URL boundaries")
    }

    static func run(baseURL: String) async throws {
        setbuf(stdout, nil)
        guard URL(string: baseURL)?.host == "127.0.0.1" else { throw PerchError("Download fixture must use loopback") }
        let suite = "dev.perch.downloads.web.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let downloads = DownloadController(defaults: defaults, directory: directory)
        var browser: Browser? = Browser(url: URL(string: baseURL + "/page")!, dataStore: .nonPersistent(),
                                        previewDefaults: defaults, downloads: downloads)
        func wait(_ condition: () -> Bool) async throws { try await AISelfCheck.wait(timeout: 15, condition) }
        try await wait { browser?.webView.title == "Downloads fixture" && browser?.loading == false }
        let view = browser!.webView
        let bridgeVisible = try await view.evaluateJavaScript("!!window.webkit?.messageHandlers?.perchInternal") as? Bool
        guard bridgeVisible == false else { throw PerchError("Website can access the internal-page bridge") }
        _ = try await view.evaluateJavaScript("document.getElementById('slow').click(); true")
        try await wait { downloads.progressRecord?.received ?? 0 > 0 }
        let slow = downloads.progressRecord!.id
        guard downloads.progressRecord?.fraction != nil else { throw PerchError("Known size has no progress: \(downloads.records.map(\.detail))") }
        let firstSample = downloads.progressRecord!.received
        let sampledAt = ProcessInfo.processInfo.systemUptime
        try await wait { downloads.progressRecord?.received ?? 0 > firstSample }
        guard ProcessInfo.processInfo.systemUptime - sampledAt >= 0.8 else {
            throw PerchError("Download bytes were published more than once in the sampling interval")
        }
        print("PASS: known download publishes determinate byte progress at one-second intervals")
        _ = try await view.evaluateJavaScript("document.getElementById('fast').click(); true")
        try await wait { downloads.records.count == 2 && downloads.records[0].state == .completed }
        guard downloads.progressRecord?.id == slow else {
            throw PerchError("Newest completed download did not yield to older task: \(downloads.records.map(\.detail))")
        }
        let fast = downloads.records[0]
        let fastData = try Data(contentsOf: fast.destination!)
        guard fast.available && fastData == Data("fast fixture".utf8) else { throw PerchError("Fast file content differs") }
        guard ["/redirect", "/fast"].contains(fast.source.path) else {
            throw PerchError("Download link does not identify the requested file: \(fast.source)")
        }
        print("PASS: newest completed download yields to older active task; authenticated redirect source=\(fast.source.path)")
        _ = try await view.evaluateJavaScript("document.getElementById('unknown').click(); true")
        try await wait { downloads.records.count == 3 && downloads.records[0].received > 0 }
        guard downloads.progressRecord?.fraction == nil else { throw PerchError("Unknown size became determinate: \(downloads.records.map(\.total))") }
        try await wait { downloads.records.allSatisfy { $0.state == .completed } }
        guard Set(downloads.records.compactMap(\.destination)).count == 3 && downloads.progressRecord == nil else {
            throw PerchError("Completed downloads did not settle with unique files")
        }
        print("PASS: unknown progress and duplicate filename downloads complete")
        _ = try await view.evaluateJavaScript("""
            const a=document.createElement('a'); a.href=URL.createObjectURL(new Blob(['blob fixture']));
            a.download='blob.txt'; a.click(); true
            """)
        try await wait { downloads.records.count == 4 && downloads.records[0].state == .completed }
        let blobData = try Data(contentsOf: downloads.records[0].destination!)
        guard blobData == Data("blob fixture".utf8) else { throw PerchError("Blob file content differs") }
        var closingBrowser: Browser? = Browser(url: URL(string: baseURL + "/page")!, dataStore: .nonPersistent(),
                                              previewDefaults: defaults, downloads: downloads)
        try await wait { closingBrowser?.webView.title == "Downloads fixture" && closingBrowser?.loading == false }
        _ = try await closingBrowser!.webView.evaluateJavaScript("document.getElementById('slow').click(); true")
        try await wait { downloads.progressRecord?.received ?? 0 > 0 }
        let activeID = downloads.progressRecord!.id
        downloads.clearFinished()
        precondition(downloads.records.map(\.id) == [activeID])
        closingBrowser = nil
        guard browser?.error == nil else { throw PerchError("Download left navigation error: \(browser!.error!)") }
        browser = nil
        try await wait { !downloads.isDownloading }
        let completedFiles = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        guard downloads.records.count == 1, downloads.records[0].id == activeID, downloads.records[0].available,
              completedFiles.filter({ $0.hasPrefix("fixture") }).count == 4 else {
            throw PerchError("Active download lost its record or file after clearing finished records")
        }
        downloads.clearFinished()
        print("PASS: clearing finished downloads preserves active records and completed files")

        let store = Store(defaults: defaults, downloadDirectory: directory)
        func waitForStore(line: UInt = #line, _ condition: () -> Bool) async throws {
            do { try await AISelfCheck.wait(timeout: 15, line: line, condition) }
            catch {
                throw PerchError("Download navigation wait at line \(line): \(error.localizedDescription); tabs=\(store.tabs.map { "\($0.title):\($0.address)" }); browser=\(store.cachedBrowser(for: store.selected!)?.address ?? "nil"); title=\(store.cachedBrowser(for: store.selected!)?.title ?? "nil"); error=\(store.cachedBrowser(for: store.selected!)?.error ?? "nil"); downloads=\(store.downloads.records.map(\.detail))")
            }
        }
        store.newTab()
        let id = store.selected!
        store.navigate(baseURL + "/redirect-public")
        try await waitForStore { store.downloads.records.first?.state == .completed && store.cachedBrowser(for: id)?.loading == false }
        guard store.tabs.first(where: { $0.id == id })?.address.isEmpty == true &&
                store.cachedBrowser(for: id)?.isHome == true && store.cachedBrowser(for: id)?.error == nil && store.history.isEmpty else {
            throw PerchError("Download from a new home did not preserve its page")
        }
        store.navigate(baseURL + "/page")
        try await waitForStore { store.tabs.first(where: { $0.id == id })?.title == "Downloads fixture" && store.browser?.webView.isLoading == false }
        guard store.history.first?.title == "Downloads fixture" else { throw PerchError("Late WebKit title did not update the browsing history") }
        let historyCount = store.history.count
        store.navigate(baseURL + "/redirect-public")
        try await waitForStore { store.downloads.records.count == 2 && store.downloads.records[0].state == .completed && store.browser?.loading == false }
        guard store.tabs.first(where: { $0.id == id })?.address == baseURL + "/page" &&
                store.tabs.first(where: { $0.id == id })?.title == "Downloads fixture" && store.browser?.error == nil && store.history.count == historyCount else {
            throw PerchError("Download navigation did not preserve the website URL/title/history")
        }
        print("PASS: downloads preserve the home and website without adding browsing history")
        store.navigate("perch://downloads")
        try await waitForStore { store.tabs.first(where: { $0.id == id })?.title == "下载记录" && store.browser?.webView.isLoading == false }
        guard store.selected == id && store.history.count == historyCount else {
            throw PerchError("Typed route changed tab selection or wrote browser history")
        }
        let htmlTitle = try await store.browser!.webView.evaluateJavaScript("document.querySelector('h1')?.textContent") as? String
        guard htmlTitle == "下载记录" else { throw PerchError("Downloads route did not load the bundled HTML document") }
        print("PASS: typed downloads URL reaches the HTML page with an isolated bridge")
        store.navigate(baseURL + "/redirect-public")
        try await waitForStore { store.downloads.records.count == 3 && store.downloads.records[0].state == .completed && store.browser?.loading == false }
        guard DownloadsPage.matches(URL(string: store.tabs.first(where: { $0.id == id })?.address ?? "")),
              store.browser?.error == nil && store.history.count == historyCount else {
            throw PerchError("Download redirect replaced the native downloads page or showed an interruption error")
        }
        print("PASS: cross-origin download redirects preserve home, website and internal pages without interruption errors")
        store.openDownloads()
        guard store.selected == id && store.tabs.count == 1 else { throw PerchError("Full downloads opened a duplicate tab") }
        store.navigate(baseURL + "/page")
        try await waitForStore { store.tabs.first(where: { $0.id == id })?.title == "Downloads fixture" && store.browser?.webView.isLoading == false }
        store.browser!.goBack()
        try await waitForStore { store.tabs.first(where: { $0.id == id })?.title == "下载记录" && store.browser?.webView.isLoading == false }
        guard DownloadsPage.matches(URL(string: store.browser!.address)) else { throw PerchError("Back navigation did not restore the internal address") }
        let returnWeb = store.browser!.webView
        store.downloads.clearFinished()
        try await Task.sleep(nanoseconds: 200_000_000)
        let rowCount = try await returnWeb.evaluateJavaScript("document.querySelectorAll('.row').length") as? Int
        guard rowCount == 0 else { throw PerchError("Restored downloads page stopped receiving record changes") }
        let restored = Store(defaults: defaults)
        guard restored.tabs.first.map({ DownloadsPage.matches(URL(string: $0.address)) }) == true else {
            throw PerchError("Internal downloads tab did not persist: \(restored.tabs.map(\.address))")
        }
        print("PASS: typed downloads URL, existing-tab reuse, native title, persistence and back navigation")
        let previewURL = baseURL + "/page"
        let previewTabs = store.tabs.map(\.id)
        let historyBeforePreview = store.history.map(\.id)
        guard let preview = store.bookmarkPreviewBrowser(for: Site(title: "Preview fixture", address: previewURL)) else {
            throw PerchError("Could not create temporary download preview")
        }
        try await waitForStore { preview.webView.title == "Downloads fixture" && !preview.loading }
        _ = try await preview.webView.evaluateJavaScript("document.getElementById('public').click(); true")
        try await waitForStore { store.downloads.records.first?.state == .completed && !preview.loading }
        guard store.downloads.records.count == 1, let destination = store.downloads.records.first?.destination,
              try Data(contentsOf: destination) == Data("fast fixture".utf8),
              preview.address == previewURL, preview.error == nil,
              store.selected == id, store.tabs.map(\.id) == previewTabs, store.history.map(\.id) == historyBeforePreview else {
            throw PerchError("Preview download did not preserve the page, tabs and browsing history")
        }
        print("PASS: temporary preview downloads a redirected attachment into the shared history without opening a tab")
        func beginTransfer() async throws -> UUID {
            let previous = store.downloads.records.first?.id
            _ = try await preview.webView.evaluateJavaScript("document.getElementById('resumable').click(); true")
            try await waitForStore {
                store.downloads.records.first?.id != previous &&
                    store.downloads.records.first?.state == .downloading &&
                    (store.downloads.records.first?.received ?? 0) > 0
            }
            return store.downloads.records[0].id
        }
        let resumable = try await beginTransfer()
        store.downloads.pause(resumable)
        try await waitForStore { store.downloads.records.first?.state != .downloading }
        guard store.downloads.records.first?.state == .paused else {
            throw PerchError("Could not pause a resumable attachment: \(store.downloads.records[0].detail)")
        }
        store.availableUpdate = .init(tag: "v0.9.0", version: "0.9.0")
        store.updateTargetURL = directory.appendingPathComponent("Perch.app")
        store.updateDownloader = { _, _, _ in
            let folder = directory.appendingPathComponent("test-update-download", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            return folder.appendingPathComponent("Perch.zip")
        }
        store.updatePreparer = { _, release, target in
            let staging = directory.appendingPathComponent("test-update-stage", isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
            return PreparedUpdate(release: release, stagingDirectory: staging, appURL: staging.appendingPathComponent("Perch.app"),
                                  targetApp: target, backupApp: staging.appendingPathComponent("previous.app"))
        }
        var updateLaunched = false
        store.updateLauncher = { _ in updateLaunched = true }
        store.quitForUpdate = {}
        store.performUpdateAction()
        try await waitForStore { store.updatePhase == .ready }
        store.performUpdateAction()
        precondition(store.confirmingUpdate && !updateLaunched, "A paused transfer must gate installing an update")
        store.cancelPendingUpdate()
        store.downloads.clearFinished()
        precondition(store.downloads.records.map(\.id) == [resumable])
        store.downloads.resume(resumable)
        try await waitForStore { store.downloads.records.first?.state == .completed }
        let resumed = store.downloads.records[0]
        let payload = Data((0..<2_097_152).map { UInt8(truncatingIfNeeded: $0) })
        guard resumed.id == resumable, let file = resumed.destination, try Data(contentsOf: file) == payload else {
            throw PerchError("Resumed attachment lost its record or partial file contents")
        }
        let cancelled = try await beginTransfer()
        store.downloads.cancel(cancelled)
        try await waitForStore { store.downloads.records.first?.state == .cancelled }
        guard store.downloads.records.first?.id == cancelled,
              store.downloads.records.first?.detail == "已取消下载",
              !FileManager.default.fileExists(atPath: directory.appendingPathComponent(".perch-download-\(cancelled.uuidString)").path) else {
            throw PerchError("Cancellation did not retain the record and discard its partial file")
        }
        print("PASS: WebKit pause and resume restore the original attachment, while cancellation keeps the record and deletes the partial file")
        try await ui(record: fast)
    }

    private static func ui(record: DownloadRecord) async throws {
        SelfTests.prepareAccessibility()
        let suite = "dev.perch.downloads.ui.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var missing = record
        missing.id = UUID(); missing.filename = "missing.bin"
        missing.destination = record.destination!.deletingLastPathComponent().appendingPathComponent("missing.bin")
        defaults.set(try JSONEncoder().encode([record, missing]), forKey: "downloads")
        let store = Store(defaults: defaults)
        store.newTab()
        let homeID = store.selected!
        let window = Panel(contentRect: NSRect(x: 120, y: 120, width: 1100, height: 750),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true
        window.contentView = RootHostingView(rootView: RootView(store: store).defaultAppStorage(defaults))
        window.bindTabFocus(to: store)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        defer { window.close() }
        try await Task.sleep(nanoseconds: 300_000_000)
        func element(_ label: String, in root: NSObject) -> NSObject? {
            var seen = Set<ObjectIdentifier>()
            func find(_ object: NSObject) -> NSObject? {
                guard seen.insert(ObjectIdentifier(object)).inserted else { return nil }
                if object.responds(to: NSSelectorFromString("accessibilityLabel")),
                   object.value(forKey: "accessibilityLabel") as? String == label,
                   object.responds(to: NSSelectorFromString("accessibilityPerformPress")) { return object }
                var children: [NSObject] = (object as? NSView)?.subviews ?? []
                if object.responds(to: NSSelectorFromString("accessibilityChildren")),
                   let accessible = object.value(forKey: "accessibilityChildren") as? [NSObject] { children += accessible }
                for child in children { if let found = find(child) { return found } }
                return nil
            }
            return find(root)
        }
        func click(_ label: String, in target: NSWindow) async throws {
            guard let root = target.contentView, let button = element(label, in: root),
                  let frame = (button.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue else {
                throw PerchError("Missing download UI button: \(label)")
            }
            let point = target.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
            guard root.hitTest(root.superview?.convert(point, from: nil) ?? point) != nil else {
                throw PerchError("Download UI button has no event path: \(label)")
            }
            SelfTests.click(point, in: target)
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        try await click("近期下载任务", in: window)
        guard let popover = NSApp.windows.first(where: {
            $0 !== window && $0.isVisible && $0.contentView.flatMap { element("完整的下载记录", in: $0) } != nil
        }) else { throw PerchError("Download toolbar did not present recent records") }
        func hoverRegion(_ view: NSView) -> TabGroupMenuHoverView? {
            if let region = view as? TabGroupMenuHoverView, !region.isHiddenOrHasHiddenAncestor,
               region.bounds.width > 100, region.bounds.height > 40 { return region }
            return view.subviews.lazy.compactMap(hoverRegion).first
        }
        guard let region = popover.contentView.flatMap(hoverRegion) else { throw PerchError("Recent downloads have no native hover region") }
        func nativeMove(_ point: NSPoint, in target: NSWindow) {
            NSApp.sendEvent(NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber,
                context: nil, eventNumber: 1, clickCount: 0, pressure: 0)!)
        }
        let regionPoint = region.convert(NSPoint(x: region.bounds.midX, y: region.bounds.midY), to: nil)
        nativeMove(regionPoint, in: popover)
        try await AISelfCheck.wait { region.hovered }
        nativeMove(NSPoint(x: -10, y: -10), in: popover)
        try await AISelfCheck.wait { !region.hovered }
        print("PASS: recent download row hover enters and leaves through native window events")
        try await click("完整的下载记录", in: popover)
        try await AISelfCheck.wait { store.tabs.contains { DownloadsPage.matches(URL(string: $0.address)) } }
        guard !popover.isVisible && store.tabs.count == 2 else { throw PerchError("Full records click did not dismiss the popover and create one tab") }
        try await Task.sleep(nanoseconds: 300_000_000)
        let web = store.browser!.webView
        try await AISelfCheck.wait {
            web.url == DownloadsPage.url && !web.isLoading
        }
        try await Task.sleep(nanoseconds: 200_000_000)
        let downloadsID = store.selected!
        func addressField(_ view: NSView) -> NSTextField? {
            if let field = view as? AddressTextField.Field, field.ownerTab == downloadsID,
               !field.isHiddenOrHasHiddenAncestor { return field }
            return view.subviews.lazy.compactMap(addressField).first
        }
        func verifyPageFocus() throws {
            guard window.contentView.flatMap(addressField)?.currentEditor() == nil,
                  store.pendingAddressFocus == nil else {
                throw PerchError("Opening downloads focused or selected the toolbar address: \(String(describing: window.firstResponder))")
            }
        }
        try verifyPageFocus()
        store.activate(homeID)
        try await Task.sleep(nanoseconds: 300_000_000)
        window.makeKeyAndOrderFront(nil)
        try await click("近期下载任务", in: window)
        guard let reusedPopover = NSApp.windows.first(where: {
            $0 !== window && $0.isVisible && $0.contentView.flatMap { element("完整的下载记录", in: $0) } != nil
        }) else { throw PerchError("Downloads reuse did not present recent records") }
        try await click("完整的下载记录", in: reusedPopover)
        try await Task.sleep(nanoseconds: 300_000_000)
        guard store.selected == downloadsID && store.tabs.count == 2 else { throw PerchError("Downloads reuse created another tab") }
        try verifyPageFocus()
        window.makeKeyAndOrderFront(nil)
        let delegate = AppDelegate(store: store)
        delegate.panel = window
        delegate.installMenu()
        let commandL = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "l", charactersIgnoringModifiers: "l", isARepeat: false, keyCode: 37)!
        guard NSApp.mainMenu?.performKeyEquivalent(with: commandL) == true else { throw PerchError("Command-L was not handled") }
        try await Task.sleep(nanoseconds: 200_000_000)
        guard let field = window.contentView.flatMap(addressField), let editor = field.currentEditor() as? NSTextView,
              window.firstResponder === editor,
              editor.selectedRange() == NSRange(location: 0, length: editor.string.utf16.count),
              !editor.string.isEmpty else { throw PerchError("Explicit Command-L no longer selects the downloads address") }
        editor.setSelectedRange(NSRange(location: 2, length: 3))
        store.activate(homeID)
        try await Task.sleep(nanoseconds: 300_000_000)
        store.activate(downloadsID)
        try await Task.sleep(nanoseconds: 300_000_000)
        guard let returned = window.contentView.flatMap(addressField)?.currentEditor() as? NSTextView,
              returned === window.firstResponder, returned.selectedRange() == NSRange(location: 2, length: 3) else {
            throw PerchError("Downloads address selection was not restored after an explicit edit")
        }
        print("PASS: native downloads popover clicks create/reuse a tab without address focus; Command-L selects the address and tab switching retains an explicit selection")
        func point(_ selector: String) async throws -> NSPoint {
            let value = try await web.callAsyncJavaScript("""
                const element = document.querySelector(selector);
                if (!element) throw new Error('Missing element: ' + selector);
                const rect = element.getBoundingClientRect();
                return {x:rect.x+rect.width/2,y:rect.y+rect.height/2};
                """, arguments: ["selector": selector], in: nil, contentWorld: .defaultClient)
            guard let coordinates = value as? [String: Double], let x = coordinates["x"], let y = coordinates["y"] else {
                throw PerchError("HTML element has no event target: \(selector)")
            }
            return web.convert(NSPoint(x: x, y: web.isFlipped ? y : web.bounds.height - y), to: nil)
        }
        func clickHTML(_ selector: String) async throws {
            let location = try await point(selector)
            SelfTests.click(location, in: window)
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        try await AISelfCheck.wait { NSApp.isActive && window.isKeyWindow }
        let rowPoint = try await web.evaluateJavaScript("""
            const rect=document.querySelector('.row').getBoundingClientRect();
            ({x:rect.x+2,y:rect.y+2})
            """) as! [String: Double]
        let hoverPoint = web.convert(NSPoint(x: rowPoint["x"]!,
            y: web.isFlipped ? rowPoint["y"]! : web.bounds.height-rowPoint["y"]!), to: nil)
        let root = window.contentView!
        let hit = root.hitTest(root.superview?.convert(hoverPoint, from: nil) ?? hoverPoint)
        print("Download pointer: web=\(web.frame), attached=\(web.window === window), key=\(window.isKeyWindow), target=\(String(describing: hit))")
        _ = try await web.evaluateJavaScript("""
            window.pointerEvents=[];
            for(const type of ['mousedown','mouseup','mousemove'])
              document.addEventListener(type,e=>pointerEvents.push([type,e.clientX,e.clientY,e.target.className]));
            """)
        func trackedMove(_ location: NSPoint, opacity: String) async throws {
            guard let hit = root.hitTest(root.superview?.convert(location, from: nil) ?? location),
                  hit === web || hit.isDescendant(of: web) else { throw PerchError("HTML hover missed WebKit") }
            let event = NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 0, pressure: 0)!
            // AppKit derives tracking delivery from the system cursor; dispatch its owners in this isolated fixture.
            var seen = Set<ObjectIdentifier>()
            for area in web.trackingAreas {
                guard let owner = area.owner as? NSObject, seen.insert(ObjectIdentifier(owner)).inserted else { continue }
                let selector = #selector(NSResponder.mouseMoved(with:))
                if owner.responds(to: selector) { owner.perform(selector, with: event) }
            }
            do {
                try await AIChatPageSelfCheck.waitFor(web, "getComputedStyle(document.querySelector('.actions')).opacity===opacity",
                                                    arguments: ["opacity": opacity])
            } catch {
                let trace = try await web.evaluateJavaScript("JSON.stringify({pointerEvents,hover:[...document.querySelectorAll(':hover')].map(e=>e.className)})")
                throw PerchError("Tracked mouse move did not settle actions at opacity \(opacity): \(String(describing: trace))")
            }
        }
        let headingPoint = try await point("h1")
        try await trackedMove(headingPoint, opacity: "0")
        try await trackedMove(hoverPoint, opacity: "1")
        try await trackedMove(headingPoint, opacity: "0")
        try await trackedMove(hoverPoint, opacity: "1")
        print("PASS: native WebKit tracking events reveal and hide HTML row actions without clicking or moving the system pointer")
        let missingDisabled = try await web.evaluateJavaScript("document.querySelectorAll('.file')[1].disabled") as? Bool
        guard missingDisabled == true else { throw PerchError("Missing file can still be opened from HTML") }
        try await clickHTML("[data-filter='done']")
        let completedOnly = try await web.evaluateJavaScript("document.querySelectorAll('#records .row:not([hidden])').length") as? Int
        precondition(completedOnly == 1)
        try await clickHTML("[data-filter='all']")
        if let root = window.contentView, let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
            root.cacheDisplay(in: root.bounds, to: bitmap)
            let preview = FileManager.default.temporaryDirectory.appendingPathComponent("perch-downloads-preview.png")
            try bitmap.representation(using: .png, properties: [:])?.write(to:
                preview)
            print("Download UI preview: \(preview.path)")
        }
        try await trackedMove(hoverPoint, opacity: "1")
        try await clickHTML(".row button[data-action='remove']")
        guard store.downloads.records.count == 1 && store.downloads.records[0].id == missing.id && record.available else {
            throw PerchError("Hovered delete button did not remove only its record")
        }
        try await clickHTML("#clear")
        precondition(store.downloads.records.count == 1)
        try await clickHTML("#confirm-clear")
        precondition(store.downloads.records.isEmpty && record.available)
        print("PASS: native toolbar/popover and HTML records page pointer/delete/clear event paths; missing file disabled and downloaded file preserved")
    }
}
