import AppKit
import SwiftUI

private final class UpdateFixtureProtocol: URLProtocol {
    static var status = 200
    static var remaining: String?
    static var body = Data(#"{"tag_name":"v0.2.10","draft":false,"prerelease":false}"#.utf8)
    static var fallbackStatus = 200
    static var responseURL = UpdateCheck.repositoryURL.appendingPathComponent("releases/tag/v0.2.10")
    static var feedStatus = 200
    static var feedBody = Data()
    static var assetStatus = 200
    static var assetURL: URL?
    static var assetBody = Data()
    static var failure: Error?
    static var requests = 0
    static var urls: [URL] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests += 1
        Self.urls.append(request.url!)
        let api = request.url == UpdateCheck.apiURL
        let feed = request.url == UpdateCheck.feedURL
        let asset = request.url == Self.assetURL
        precondition(api || feed || asset || request.url == UpdateCheck.releaseURL)
        precondition(request.httpMethod == (api || feed || asset ? "GET" : "HEAD"))
        if api {
            precondition(request.value(forHTTPHeaderField: "Accept") == "application/vnd.github.html+json")
        }
        precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
        if let failure = Self.failure {
            client?.urlProtocol(self, didFailWithError: failure)
            return
        }
        let headers = api ? Self.remaining.map { ["X-RateLimit-Remaining": $0] } : nil
        let response = HTTPURLResponse(url: api || feed || asset ? request.url! : Self.responseURL,
                                       statusCode: api ? Self.status : feed ? Self.feedStatus : asset ? Self.assetStatus : Self.fallbackStatus,
                                       httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if api { client?.urlProtocol(self, didLoad: Self.body) }
        if feed { client?.urlProtocol(self, didLoad: Self.feedBody) }
        if asset { client?.urlProtocol(self, didLoad: Self.assetBody) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

enum UpdateSelfCheck {
    private static func releaseData(_ tag: String, draft: Bool = false, prerelease: Bool = false, notes: String = "") -> Data {
        try! JSONSerialization.data(withJSONObject: ["tag_name": tag, "draft": draft, "prerelease": prerelease, "body_html": notes])
    }

    private static func release(_ tag: String) -> URL {
        UpdateCheck.repositoryURL.appendingPathComponent("releases/tag").appendingPathComponent(tag)
    }

    @MainActor static func run() async throws {
        for (current, remote, expected) in [
            ("0.2.9", "v0.2.10", "0.2.10"),
            ("0.2.5", "v0.3.0", "0.3.0"),
            ("0.9.9", "v1.0.0", "1.0.0"),
            ("0.2.5", "v0.2.5", nil),
            ("0.3.0", "v0.2.10", nil)
        ] as [(String, String, String?)] {
            let actual = try UpdateCheck.newerRelease(at: release(remote), than: current)?.version
            precondition(actual == expected, "Unexpected version comparison: \(current), \(remote)")
            let api = try UpdateCheck.newerRelease(in: releaseData(remote), than: current)?.version
            precondition(api == expected)
        }
        for data in [releaseData("v1.0.0", draft: true), releaseData("v1.0.0", prerelease: true)] {
            let actual = try UpdateCheck.newerRelease(in: data, than: "0.2.5")
            precondition(actual == nil)
        }
        for url in [
            release("v01.0.0"), release("v1.0.0-beta"), release("v1..0"),
            release("v999999999999999999999999999.0.0"),
            UpdateCheck.releaseURL,
            URL(string: "https://github.com/login")!,
            URL(string: "https://github.com/Other/Perch/releases/tag/v1.0.0")!,
            URL(string: "https://example.com/ShawnKung/Perch/releases/tag/v1.0.0")!,
            URL(string: "http://github.com/ShawnKung/Perch/releases/tag/v1.0.0")!
        ] {
            do {
                _ = try UpdateCheck.newerRelease(at: url, than: "0.2.5")
                preconditionFailure("An invalid release URL must not report an up-to-date version")
            } catch is PerchError {}
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UpdateFixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        UpdateFixtureProtocol.body = releaseData("v0.2.10", notes: "<p>API notes</p>")
        let beforeAPI = UpdateFixtureProtocol.requests
        let latest = try await UpdateCheck.latestRelease(current: "0.2.9", session: session)
        precondition(latest?.url == release("v0.2.10") && latest?.notesHTML == "<p>API notes</p>" &&
                     UpdateFixtureProtocol.requests == beforeAPI + 1 &&
                     UpdateFixtureProtocol.urls.last == UpdateCheck.apiURL)
        for status in [404, 403, 429, 500] {
            UpdateFixtureProtocol.status = status
            let before = UpdateFixtureProtocol.requests
            do {
                _ = try await UpdateCheck.latestRelease(current: "0.2.9", session: session)
                preconditionFailure("HTTP failure must not report an up-to-date version")
            } catch is PerchError {}
            precondition(UpdateFixtureProtocol.requests == before + 1, "Other HTTP errors must not fall back")
        }
        UpdateFixtureProtocol.status = 200
        UpdateFixtureProtocol.body = Data("{}".utf8)
        let beforeInvalid = UpdateFixtureProtocol.requests
        do {
            _ = try await UpdateCheck.latestRelease(current: "0.2.9", session: session)
            preconditionFailure("Invalid API data must fail")
        } catch is DecodingError {}
        precondition(UpdateFixtureProtocol.requests == beforeInvalid + 1)
        UpdateFixtureProtocol.body = releaseData("v0.2.10")
        UpdateFixtureProtocol.status = 403
        UpdateFixtureProtocol.remaining = "1"
        let beforeForbidden = UpdateFixtureProtocol.requests
        do {
            _ = try await UpdateCheck.latestRelease(current: "0.2.9", session: session)
            preconditionFailure("A non-exhausted 403 must fail")
        } catch is PerchError {}
        precondition(UpdateFixtureProtocol.requests == beforeForbidden + 1)
        UpdateFixtureProtocol.remaining = "0"
        UpdateFixtureProtocol.feedBody = Data("""
            <feed xmlns="http://www.w3.org/2005/Atom">
              <entry><link rel="alternate" href="\(release("v0.2.11"))"/><content type="html">Wrong version</content></entry>
              <entry><content type="html">&lt;p&gt;Atom notes &amp;amp; details&lt;/p&gt;</content>
                <link rel="alternate" href="\(release("v0.2.10"))"/></entry>
            </feed>
            """.utf8)
        let beforeFallback = UpdateFixtureProtocol.requests
        let fallback = try await UpdateCheck.latestRelease(current: "0.2.9", session: session)
        precondition(fallback?.url == release("v0.2.10") && fallback?.notesHTML == "<p>Atom notes &amp; details</p>" &&
                     UpdateFixtureProtocol.requests == beforeFallback + 3 &&
                     Array(UpdateFixtureProtocol.urls.suffix(3)) == [UpdateCheck.apiURL, UpdateCheck.releaseURL, UpdateCheck.feedURL])
        let beforeCurrent = UpdateFixtureProtocol.requests
        let current = try await UpdateCheck.latestRelease(current: "0.2.10", session: session)
        precondition(current == nil && UpdateFixtureProtocol.requests == beforeCurrent + 2)
        UpdateFixtureProtocol.feedStatus = 503
        let withoutNotes = try await UpdateCheck.latestRelease(current: "0.2.9", session: session)
        precondition(withoutNotes?.url == release("v0.2.10") && withoutNotes?.notesHTML == nil)
        UpdateFixtureProtocol.feedStatus = 200
        for status in [403, 500] {
            UpdateFixtureProtocol.fallbackStatus = status
            do {
                _ = try await UpdateCheck.latestRelease(current: "0.2.9", session: session)
                preconditionFailure("A failed fallback must not report a current version")
            } catch is PerchError {}
        }
        UpdateFixtureProtocol.fallbackStatus = 200
        UpdateFixtureProtocol.responseURL = UpdateCheck.releaseURL
        do {
            _ = try await UpdateCheck.latestRelease(current: "0.2.9", session: session)
            preconditionFailure("A missing version redirect must fail")
        } catch is PerchError {}
        UpdateFixtureProtocol.responseURL = release("v0.2.10")
        UpdateFixtureProtocol.status = 200
        UpdateFixtureProtocol.remaining = nil
        do {
            _ = try await UpdateCheck.latestRelease(current: "invalid", session: session)
            preconditionFailure("An invalid installed version must fail")
        } catch is PerchError {}
        UpdateFixtureProtocol.failure = URLError(.notConnectedToInternet)
        let beforeOffline = UpdateFixtureProtocol.requests
        do {
            _ = try await UpdateCheck.latestRelease(current: "0.2.9", session: session)
            preconditionFailure("Offline check must fail")
        } catch is URLError {}
        precondition(UpdateFixtureProtocol.requests == beforeOffline + 1, "Offline errors must not fall back")
        let suite = "dev.perch.update-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = Store(defaults: defaults)
        print("PASS: API notes, exhausted-403 HEAD and version-matched Atom, stable releases, trusted redirects and failure boundaries")
        UpdateFixtureProtocol.failure = nil
        UpdateFixtureProtocol.body = releaseData("v0.2.9")
        let before = UpdateFixtureProtocol.requests
        store.checkForUpdates(manual: true, current: "0.2.9", session: session)
        precondition(store.checkingUpdate && store.updateCheckMessage == nil)
        store.checkForUpdates(manual: true, current: "0.2.9", session: session)
        try await AISelfCheck.wait { !store.checkingUpdate }
        precondition(UpdateFixtureProtocol.requests == before + 1 &&
                     store.availableUpdate == nil && store.updateCheckMessage == "当前已是最新版本")
        UpdateFixtureProtocol.status = 429
        store.checkForUpdates(manual: true, current: "0.2.9", session: session)
        try await AISelfCheck.wait { !store.checkingUpdate }
        precondition(store.updateCheckMessage?.contains("429") == true)
        store.checkForUpdates(current: "0.2.9", session: session)
        try await AISelfCheck.wait { !store.checkingUpdate }
        precondition(store.updateCheckMessage == nil, "Automatic check failures must stay silent")
        UpdateFixtureProtocol.status = 200
        UpdateFixtureProtocol.body = releaseData("v0.2.10")
        store.checkForUpdates(manual: true, current: "0.2.9", session: session)
        try await AISelfCheck.wait { !store.checkingUpdate }
        precondition(store.availableUpdate?.version == "0.2.10" && store.updateCheckMessage == nil)
        UpdateFixtureProtocol.failure = URLError(.notConnectedToInternet)
        store.checkForUpdates(manual: true, current: "0.2.9", session: session)
        try await AISelfCheck.wait { !store.checkingUpdate }
        precondition(store.updateCheckMessage != nil && store.availableUpdate?.version == "0.2.10",
                     "A failed recheck must preserve an already detected update")
        store.checkForUpdates(manual: true, current: "0.2.9", session: session)
        store.cancelUpdateCheck()
        precondition(!store.checkingUpdate)
        UpdateFixtureProtocol.failure = nil
        store.checkForUpdates(manual: true, current: "0.2.9", session: session)
        try await AISelfCheck.wait { !store.checkingUpdate }
        precondition(store.availableUpdate?.version == "0.2.10" && store.updateCheckMessage == nil)

        // In-app download, staging, one-click replacement handoff and failure retry.
        let flowStore = Store(defaults: defaults)
        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("perch-update-flow-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingRoot) }
        var downloadTag = ""
        var preparedTarget: URL?
        var launched = false
        var quit = false
        flowStore.availableUpdate = .init(tag: "v0.2.10", version: "0.2.10")
        flowStore.updateTargetURL = stagingRoot.appendingPathComponent("Perch.app")
        flowStore.updateDownloader = { release, _ in
            downloadTag = release.tag
            let dir = stagingRoot.appendingPathComponent("download-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir.appendingPathComponent("Perch.zip")
        }
        flowStore.updatePreparer = { _, release, target in
            preparedTarget = target
            let staging = stagingRoot.appendingPathComponent("stage-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            return PreparedUpdate(release: release, stagingDirectory: staging,
                                  appURL: staging.appendingPathComponent("Perch.app"),
                                  targetApp: target,
                                  backupApp: staging.appendingPathComponent("previous.app"))
        }
        flowStore.updateLauncher = { _ in launched = true }
        flowStore.quitForUpdate = { quit = true }
        flowStore.performUpdateAction()
        try await AISelfCheck.wait { flowStore.updatePhase == .ready }
        precondition(downloadTag == "v0.2.10" && preparedTarget == flowStore.updateTargetURL)
        flowStore.performUpdateAction()
        precondition(launched && quit && flowStore.updatePhase == .installing)

        let failureStore = Store(defaults: defaults)
        var attempts = 0
        failureStore.availableUpdate = .init(tag: "v0.2.10", version: "0.2.10")
        failureStore.updateDownloader = { _, _ in
            attempts += 1
            throw PerchError("下载更新失败：网络不可用")
        }
        failureStore.performUpdateAction()
        try await AISelfCheck.wait { failureStore.updatePhase.errorMessage != nil }
        precondition(attempts == 1 && failureStore.updatePhase.errorMessage == "下载更新失败：网络不可用")
        failureStore.performUpdateAction()
        try await AISelfCheck.wait { attempts == 2 }
        try await Task.sleep(nanoseconds: 20_000_000)
        precondition(attempts == 2 && failureStore.updatePhase.errorMessage != nil)

        // Release assets and isolated installer/helper checks.
        let updateRelease = UpdateCheck.Release(tag: "v0.4.2", version: "0.4.2")
        precondition(updateRelease.downloadURL.absoluteString ==
                     "https://github.com/ShawnKung/Perch/releases/download/v0.4.2/Perch-macOS-arm64.zip")
        UpdateFixtureProtocol.failure = nil
        UpdateFixtureProtocol.assetURL = updateRelease.downloadURL
        UpdateFixtureProtocol.assetStatus = 200
        UpdateFixtureProtocol.assetBody = Data("fixture zip".utf8)
        let archive = try await UpdateInstaller.download(updateRelease, session: session)
        precondition((try? Data(contentsOf: archive)) == Data("fixture zip".utf8))
        try? FileManager.default.removeItem(at: archive.deletingLastPathComponent())
        UpdateFixtureProtocol.assetStatus = 503
        do {
            _ = try await UpdateInstaller.download(updateRelease, session: session)
            preconditionFailure("HTTP failures must fail downloads")
        } catch is PerchError {}
        UpdateFixtureProtocol.assetStatus = 200
        UpdateFixtureProtocol.assetBody = Data()
        do {
            _ = try await UpdateInstaller.download(updateRelease, session: session)
            preconditionFailure("Empty downloads must fail")
        } catch is PerchError {}
        UpdateFixtureProtocol.assetURL = nil
        try installFixtureChecks()
        print("PASS: shared automatic/manual checks, duplicate prevention, current version feedback, HTTP/offline errors, cancellation and retry")
        print("PASS: in-app download phases, one-click launch handoff, failure retry and installer/helper isolation")
    }

    private enum HelperFailure: Error { case exitCode }

    private static func plistVersion(_ app: URL) -> String? {
        guard let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        return plist["CFBundleShortVersionString"] as? String
    }

    private static func makeApp(at app: URL, version: String, main: Data, vault: Data, aiKeys: Data) throws {
        let fm = FileManager.default
        let macos = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try fm.createDirectory(at: macos, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleExecutable": "Perch",
            "CFBundleIdentifier": "dev.perch.menubar",
            "CFBundleName": "Perch",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": version,
            "CFBundleVersion": "1",
            "LSMinimumSystemVersion": "13.0"
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: app.appendingPathComponent("Contents/Info.plist"))
        for (name, data) in [("Perch", main), ("PerchVault", vault), ("PerchAIKeys", aiKeys)] {
            let url = macos.appendingPathComponent(name)
            try data.write(to: url)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", "-", "--deep", app.path]
        sign.standardOutput = FileHandle.nullDevice
        sign.standardError = FileHandle.nullDevice
        try sign.run()
        sign.waitUntilExit()
        precondition(sign.terminationStatus == 0, "Unable to sign fixture app")
    }

    private static func zipApp(_ app: URL, to archive: URL) throws {
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        zip.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", app.path, archive.path]
        zip.standardOutput = FileHandle.nullDevice
        zip.standardError = FileHandle.nullDevice
        try zip.run()
        zip.waitUntilExit()
        precondition(zip.terminationStatus == 0, "Unable to zip fixture app")
    }

    private static func runHelper(_ bytes: Data, root: URL, pid: Int, staged: URL, target: URL,
                                  backup: URL, staging: URL) throws {
        let script = root.appendingPathComponent("helper-\(UUID().uuidString).sh")
        try bytes.write(to: script, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path, String(pid), staged.path, target.path, backup.path, staging.path]
        var env = ProcessInfo.processInfo.environment
        env["PERCH_UPDATE_NO_OPEN"] = "1"
        process.environment = env
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw HelperFailure.exitCode }
    }

    private static func installFixtureChecks() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("perch-update-install-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let trueBytes = try Data(contentsOf: URL(fileURLWithPath: "/usr/bin/true"))
        let falseBytes = try Data(contentsOf: URL(fileURLWithPath: "/usr/bin/false"))
        let targetParent = root.appendingPathComponent("Applications", isDirectory: true)
        try fm.createDirectory(at: targetParent, withIntermediateDirectories: true)
        let target = targetParent.appendingPathComponent("Perch.app", isDirectory: true)
        try makeApp(at: target, version: "0.4.1", main: trueBytes, vault: trueBytes, aiKeys: trueBytes)
        let source = root.appendingPathComponent("source/Perch.app", isDirectory: true)
        try makeApp(at: source, version: "0.4.2", main: trueBytes, vault: trueBytes, aiKeys: trueBytes)
        let archive = root.appendingPathComponent("Perch.zip")
        try zipApp(source, to: archive)
        let release = UpdateCheck.Release(tag: "v0.4.2", version: "0.4.2")

        let prepared = try UpdateInstaller.prepare(archive: archive, release: release, targetApp: target)
        precondition(plistVersion(prepared.appURL) == "0.4.2")
        precondition(!fm.fileExists(atPath: prepared.stagingDirectory.appendingPathComponent("extract").path))
        precondition(prepared.targetApp == target.standardizedFileURL)
        try fm.removeItem(at: prepared.stagingDirectory)

        do {
            _ = try UpdateInstaller.prepare(archive: archive,
                                            release: UpdateCheck.Release(tag: "v0.4.3", version: "0.4.3"),
                                            targetApp: target)
            preconditionFailure("A version mismatch must fail")
        } catch let error as PerchError {
            precondition(error.message.contains("版本"))
        }
        do {
            _ = try UpdateInstaller.prepare(archive: root.appendingPathComponent("missing.zip"),
                                            release: release, targetApp: target)
            preconditionFailure("A missing archive must fail")
        } catch is PerchError {}

        let mismatchSource = root.appendingPathComponent("mismatch/Perch.app", isDirectory: true)
        try makeApp(at: mismatchSource, version: "0.4.2", main: trueBytes, vault: falseBytes, aiKeys: trueBytes)
        let mismatchArchive = root.appendingPathComponent("mismatch.zip")
        try zipApp(mismatchSource, to: mismatchArchive)
        do {
            _ = try UpdateInstaller.prepare(archive: mismatchArchive, release: release, targetApp: target)
            preconditionFailure("Changed keychain helpers must block updates")
        } catch let error as PerchError {
            precondition(error.message.contains("PerchVault"))
        }

        guard let bundledHelper = UpdateInstaller.helperScriptURL else {
            preconditionFailure("update-helper.sh must be bundled in the app resources")
        }
        let helperBytes = try Data(contentsOf: bundledHelper)

        let stageSuccess = try UpdateInstaller.prepare(archive: archive, release: release, targetApp: target)
        try runHelper(helperBytes, root: root, pid: 999_999, staged: stageSuccess.appURL,
                      target: target, backup: stageSuccess.backupApp, staging: stageSuccess.stagingDirectory)
        precondition(plistVersion(target) == "0.4.2")
        precondition(!fm.fileExists(atPath: stageSuccess.stagingDirectory.path))

        let rollbackParent = root.appendingPathComponent("RollbackApplications", isDirectory: true)
        try fm.createDirectory(at: rollbackParent, withIntermediateDirectories: true)
        let rollbackTarget = rollbackParent.appendingPathComponent("Perch.app", isDirectory: true)
        try makeApp(at: rollbackTarget, version: "0.4.1", main: trueBytes, vault: trueBytes, aiKeys: trueBytes)
        let rollbackStage = try UpdateInstaller.prepare(archive: archive, release: release, targetApp: rollbackTarget)
        let binary = rollbackStage.appURL.appendingPathComponent("Contents/MacOS/Perch")
        var broken = try Data(contentsOf: binary)
        broken.append(0)
        try broken.write(to: binary)
        do {
            try runHelper(helperBytes, root: root, pid: 999_999, staged: rollbackStage.appURL,
                          target: rollbackTarget, backup: rollbackStage.backupApp, staging: rollbackStage.stagingDirectory)
            preconditionFailure("The helper must reject an invalid staged app")
        } catch HelperFailure.exitCode {}
        precondition(plistVersion(rollbackTarget) == "0.4.1")
        precondition(!fm.fileExists(atPath: rollbackStage.stagingDirectory.path))
        print("PASS: release asset download, archive/version/signature/keychain checks and atomic replacement with rollback")
    }

    @MainActor static func ui() async {
        func precondition(_ condition: @autoclosure () -> Bool, _ message: String = "", line: UInt = #line) {
            if !condition() { fputs("FAIL: update sidebar line \(line): \(message)\n", stderr); exit(1) }
        }
        let suite = "dev.perch.update-ui-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = Store(defaults: defaults)
        store.tabs = (0..<30).map { Tab(title: "合成标签 \($0)", address: "") }
        store.selected = store.tabs[0].id
        let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 850, height: 660),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = RootHostingView(rootView: RootView(store: store).defaultAppStorage(defaults))
        window.contentView = root
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        defer { window.close() }
        SelfTests.prepareAccessibility()
        func settle() async {
            try? await Task.sleep(nanoseconds: 250_000_000)
            root.layoutSubtreeIfNeeded()
        }
        func find(_ label: String, in node: NSObject) -> NSObject? {
            if node.responds(to: NSSelectorFromString("accessibilityLabel")),
               node.value(forKey: "accessibilityLabel") as? String == label { return node }
            var children: [NSObject] = (node as? NSView)?.subviews ?? []
            if node.responds(to: NSSelectorFromString("accessibilityChildren")),
               let accessible = node.value(forKey: "accessibilityChildren") as? [NSObject] { children += accessible }
            return children.lazy.compactMap { find(label, in: $0) }.first
        }
        func tabList(in view: NSView) -> TabListContainer? {
            if let list = view as? TabListContainer { return list }
            return view.subviews.lazy.compactMap { tabList(in: $0) }.first
        }
        await settle()
        precondition(find("更新 Perch", in: root) == nil, "No update indicator is shown before detection")
        store.availableUpdate = .init(tag: "v0.2.10", version: "0.2.10")
        await settle()
        precondition(window.attachedSheet == nil && NSApp.modalWindow == nil,
                     "Detecting an update must not open a dialog")
        let expanded = snapshot(root, rect: NSRect(x: 0, y: 0, width: 199, height: root.bounds.height))
        defaults.set(true, forKey: "sidebarHidden")
        await settle()
        let compact = snapshot(root, rect: NSRect(x: 0, y: 0, width: 48, height: root.bounds.height))
        for collapsed in [true, false] {
            defaults.set(collapsed, forKey: "sidebarHidden")
            await settle()
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            for _ in 0..<60 where !NSApp.isActive || !window.isKeyWindow {
                try? await Task.sleep(nanoseconds: 16_000_000)
            }
            precondition(NSApp.isActive && window.isKeyWindow,
                         "Update clicks require an active isolated window")
            let button = find("更新 Perch", in: root)!
            let nativeButton = button as! NSButton
            precondition(nativeButton.toolTip == "检测到新 0.2.10 版，点击更新" &&
                         nativeButton.title == (collapsed ? "" : "发现新版本"),
                         "The update indicator must show the correct label and version tooltip")
            let frame = (button.value(forKey: "accessibilityFrame") as! NSValue).rectValue
            precondition(frame.width > (collapsed ? 20 : 100) && frame.height >= 32,
                         "The entire update row must be clickable")
            let list = tabList(in: root)!
            let table = list.scroll.documentView as! TabTable
            let listFrame = list.convert(list.bounds, to: nil)
            let newTab = find("新建标签页", in: root)!
            let newTabFrame = window.convertFromScreen((newTab.value(forKey: "accessibilityFrame") as! NSValue).rectValue)
            precondition(list.layer?.masksToBounds == true && listFrame.minY >= newTabFrame.maxY,
                         "Tabs must be clipped above the bottom actions")
            precondition(newTabFrame.minY > window.convertFromScreen(frame).maxY && find("设置", in: root) == nil,
                         "The update indicator remains below the tabs after moving Settings to More")
            precondition(list.layer?.mask is CAGradientLayer,
                         "An overflowing tab list must fade above the bottom actions")
            let scrollPoint = list.convert(NSPoint(x: list.bounds.midX,
                                                  y: list.bounds.height - TabListContainer.bottomFadeHeight / 2), to: nil)
            let scrollHit = root.hitTest(root.superview!.convert(scrollPoint, from: nil))!
            precondition(scrollHit === list.scroll || scrollHit.isDescendant(of: list.scroll),
                         "The gradient must not intercept tab-list scrolling")
            let before = list.scroll.contentView.bounds.minY
            let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                wheel1: -180, wheel2: 0, wheel3: 0)!
            wheel.location = CGPoint(x: scrollPoint.x, y: NSScreen.screens[0].frame.height - scrollPoint.y)
            scrollHit.scrollWheel(with: NSEvent(cgEvent: wheel)!)
            await settle()
            precondition(list.scroll.contentView.bounds.minY > before,
                         "Native wheel events must scroll through the fade")
            table.scrollRowToVisible(table.numberOfRows - 1)
            await settle()
            let lastRow = table.rect(ofRow: table.numberOfRows - 1)
            try? await AISelfCheck.wait(timeout: 2) {
                list.layer?.mask == nil && table.visibleRect.minY <= lastRow.minY && table.visibleRect.maxY >= lastRow.maxY
            }
            precondition(list.layer?.mask == nil && table.visibleRect.minY <= lastRow.minY && table.visibleRect.maxY >= lastRow.maxY,
                         "The last tab must remain fully readable without a bottom fade: visible=\(table.visibleRect), last=\(table.rect(ofRow: table.numberOfRows - 1)), viewport=\(list.scroll.contentView.bounds), mask=\(String(describing: list.layer?.mask))")
            table.scrollRowToVisible(0)
            await settle()
            // Hit-test the expanded row's trailing whitespace as well as the compact icon.
            let buttonRect = nativeButton.convert(nativeButton.bounds, to: nil)
            let point = NSPoint(x: collapsed ? buttonRect.midX : buttonRect.maxX - 4, y: buttonRect.midY)
            let hit = root.hitTest(root.superview!.convert(point, from: nil))
            precondition(hit === nativeButton,
                         "The full update row must hit the native button: point=\(point), button=\(buttonRect), hit=\(String(describing: hit))")
            precondition(nativeButton.isEnabled && nativeButton.target != nil && nativeButton.action != nil,
                         "The update button must retain its enabled target/action")
        }
        defaults.set(false, forKey: "sidebarHidden")
        await settle()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        for _ in 0..<60 where !NSApp.isActive || !window.isKeyWindow {
            try? await Task.sleep(nanoseconds: 16_000_000)
        }
        let updateButton = find("更新 Perch", in: root) as! NSButton
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("perch-update-ui-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        store.updateTargetURL = tempRoot.appendingPathComponent("Perch.app")
        store.updatePreparer = { _, release, target in
            let staging = tempRoot.appendingPathComponent("stage-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            return PreparedUpdate(release: release, stagingDirectory: staging,
                                  appURL: staging.appendingPathComponent("Perch.app"),
                                  targetApp: target,
                                  backupApp: staging.appendingPathComponent("previous.app"))
        }
        store.updateDownloader = { _, _ in throw PerchError("下载更新失败：网络不可用") }
        _ = updateButton.accessibilityPerformPress()
        try? await AISelfCheck.wait(timeout: 2) { store.updatePhase.errorMessage != nil }
        await settle()
        precondition(updateButton.title == "重试更新" && updateButton.toolTip?.contains("更新失败") == true &&
                     updateButton.isEnabled && window.attachedSheet == nil && NSApp.modalWindow == nil,
                     "Download failure must stay in the update row without a dialog")
        var launched = false
        var quit = false
        store.updateDownloader = { _, _ in
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("PerchUpdate-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir.appendingPathComponent("Perch.zip")
        }
        store.updateLauncher = { _ in launched = true }
        store.quitForUpdate = { quit = true }
        _ = updateButton.accessibilityPerformPress()
        try? await AISelfCheck.wait(timeout: 2) { store.updatePhase == .ready }
        await settle()
        precondition(updateButton.title == "立即更新" && updateButton.isEnabled &&
                     updateButton.toolTip == "已下载 0.2.10，点击替换并重启" && !launched,
                     "Retry must download and offer one-click replace")
        _ = updateButton.accessibilityPerformPress()
        try? await AISelfCheck.wait(timeout: 2) { launched && quit && store.updatePhase == .installing }
        await settle()
        precondition(launched && quit && store.updatePhase == .installing && !updateButton.isEnabled,
                     "One-click update must launch the replacement and quit")
        preview(expanded: expanded, compact: compact)
        print("PASS: clipped long tab list, bottom gradient, native wheel routing and fully visible last tab in both sidebar widths")
        print("PASS: passive sidebar indicator, expanded/compact labels, full-row hits and one-click download/replace states")
    }

    @MainActor static func aboutUI() async {
        let suite = "dev.perch.about-ui-tests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = Store(defaults: defaults)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UpdateFixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        UpdateFixtureProtocol.status = 200
        UpdateFixtureProtocol.remaining = nil
        UpdateFixtureProtocol.failure = nil
        UpdateFixtureProtocol.body = releaseData("v0.2.9")
        let panel = Panel(contentRect: NSRect(x: 150, y: 150, width: 990, height: 650),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        store.openSettings(.about)
        let browser = store.browser!
        let web = browser.webView
        panel.contentView = RootHostingView(rootView: RootView(store: store).defaultAppStorage(defaults))
        panel.bindTabFocus(to: store)
        panel.makeKeyAndOrderFront(nil)
        defer { panel.close() }
        do {
            try await AISelfCheck.wait { web.url == SettingsRoute.about.url && !web.isLoading }
            try await AIChatPageSelfCheck.waitFor(web, "document.body.innerText.includes('开源仓库')")
            store.checkForUpdates(manual: true, current: "0.2.9", session: session)
            try await AIChatPageSelfCheck.waitFor(web, """
                (() => {
                    const [version, status] = document.querySelectorAll('.about-value');
                    const button = document.querySelector('#check-update');
                    if (!version || status?.textContent !== '当前已是最新版本' || !button || button.hidden) return false;
                    const v = version.getBoundingClientRect(), s = status.getBoundingClientRect(),
                          b = button.getBoundingClientRect();
                    return v.left > version.previousElementSibling.getBoundingClientRect().right &&
                        Math.abs(v.right - b.right) <= 1 && s.right < b.left && s.top < b.bottom && s.bottom > b.top;
                })()
                """)
            UpdateFixtureProtocol.status = 403
            store.checkForUpdates(manual: true, current: "0.2.9", session: session)
            try await AIChatPageSelfCheck.waitFor(web, "document.body.innerText.includes('403')")
            UpdateFixtureProtocol.status = 200
            UpdateFixtureProtocol.body = releaseData("v0.2.10", notes: """
                <p class="remote">Fixture release notes</p><ul><li><strong>Native updates</strong></li></ul>
                <img src="https://example.invalid/pixel" onerror="alert(1)">
                <script>alert(1)</script><a href="https://example.invalid/">External link text</a>
                """)
            store.checkForUpdates(manual: true, current: "0.2.9", session: session)
            try await AIChatPageSelfCheck.waitFor(web, """
                document.querySelector('#check-update')?.hidden &&
                    document.querySelector('#view-release:not([hidden])')?.textContent==='下载更新' &&
                    document.body.innerText.includes('0.2.10') &&
                    document.querySelector('.release-notes li strong')?.textContent==='Native updates' &&
                    document.querySelector('.release-notes')?.textContent.includes('External link text') &&
                    !document.querySelector('.release-notes :is(a,img,script,[class])')
                """)
            let fixture = HomePageFixture(store: store, panel: panel)
            let tempRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("perch-about-update-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tempRoot) }
            var launched = false
            var quit = false
            store.updateTargetURL = tempRoot.appendingPathComponent("Perch.app")
            store.updateDownloader = { _, _ in
                let dir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("PerchUpdate-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                return dir.appendingPathComponent("Perch.zip")
            }
            store.updatePreparer = { _, release, target in
                let staging = tempRoot.appendingPathComponent("stage-\(UUID().uuidString)", isDirectory: true)
                try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                return PreparedUpdate(release: release, stagingDirectory: staging,
                                      appURL: staging.appendingPathComponent("Perch.app"),
                                      targetApp: target,
                                      backupApp: staging.appendingPathComponent("previous.app"))
            }
            store.updateLauncher = { _ in launched = true }
            store.quitForUpdate = { quit = true }
            try await fixture.click("#view-release", web: web)
            try await AIChatPageSelfCheck.waitFor(web, """
                document.querySelector('#view-release')?.textContent === '立即更新并重启' &&
                    document.body.innerText.includes('已下载 0.2.10')
                """)
            UpdateFixtureProtocol.body = releaseData("v0.2.11")
            store.checkForUpdates(manual: true, current: "0.2.9", session: session)
            try await AIChatPageSelfCheck.waitFor(web, """
                !document.querySelector('.release-notes') &&
                    document.querySelector('#view-release:not([hidden])')?.textContent === '下载更新' &&
                    document.body.innerText.includes('0.2.11')
                """)
            try await fixture.click("#view-release", web: web)
            try await AIChatPageSelfCheck.waitFor(web, """
                document.querySelector('#view-release')?.textContent === '立即更新并重启' &&
                    document.body.innerText.includes('已下载 0.2.11')
                """)
            try await fixture.click("#view-release", web: web)
            try await AISelfCheck.wait { launched && quit && store.updatePhase == .installing }
            try await AIChatPageSelfCheck.waitFor(web, """
                document.querySelector('#view-release')?.textContent === '正在更新…' &&
                    document.querySelector('#view-release')?.disabled
                """)
            print("PASS: HTML About safely shows release notes and drives download, one-click replace and restart states")
        } catch { fputs("FAIL: HTML About: \(error.localizedDescription)\n", stderr); exit(1) }
    }

    @MainActor private static func snapshot(_ view: NSView, rect: NSRect) -> NSImage {
        let bitmap = view.bitmapImageRepForCachingDisplay(in: rect)!
        view.cacheDisplay(in: rect, to: bitmap)
        let image = NSImage(size: rect.size)
        image.addRepresentation(bitmap)
        return image
    }

    @MainActor private static func preview(expanded: NSImage, compact: NSImage) {
        guard let index = CommandLine.arguments.firstIndex(of: "--update-preview"),
              CommandLine.arguments.count > index + 1 else { return }
        let image = NSImage(size: NSSize(width: 300, height: 530))
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: image.size).fill()
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14, weight: .medium),
                                                        .foregroundColor: NSColor.secondaryLabelColor]
        for (text, x) in [("展开侧栏", 24.0), ("收起侧栏", 205.0)] {
            (text as NSString).draw(at: NSPoint(x: x, y: 495), withAttributes: attributes)
        }
        expanded.draw(in: NSRect(x: 24, y: 20, width: expanded.size.width * 0.7, height: expanded.size.height * 0.7))
        compact.draw(in: NSRect(x: 205, y: 20, width: compact.size.width * 0.7, height: compact.size.height * 0.7))
        image.unlockFocus()
        let data = NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
        do { try data.write(to: URL(fileURLWithPath: CommandLine.arguments[index + 1])) }
        catch { preconditionFailure("Cannot save update preview: \(error)") }
    }
}
