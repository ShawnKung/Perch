import AppKit
import SwiftUI

private final class UpdateFixtureProtocol: URLProtocol {
    static var status = 200
    static var remaining: String?
    static var link: String?
    static var body = Data(#"[{"tag_name":"v0.2.10","draft":false,"prerelease":false}]"#.utf8)
    static var pageBodies: [Int: Data] = [:]
    static var fallbackStatus = 200
    static var responseURL = UpdateCheck.repositoryURL.appendingPathComponent("releases/tag/v0.2.10")
    static var feedStatus = 200
    static var feedBody = Data()
    static var webStatus = 200
    static var webBodies: [Int: Data] = [:]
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
        let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
        let query = Dictionary(uniqueKeysWithValues: (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let api = request.url?.host == UpdateCheck.apiBaseURL.host && request.url?.path == UpdateCheck.apiBaseURL.path
        let apiPage = Int(query["page"] ?? "1") ?? 1
        let feed = request.url == UpdateCheck.feedURL
        let web = request.url?.host == UpdateCheck.repositoryURL.host
            && request.url?.path == UpdateCheck.repositoryURL.appendingPathComponent("releases").path
            && query["page"] != nil
        let asset = request.url == Self.assetURL
        precondition(api || feed || web || asset || request.url == UpdateCheck.releaseURL)
        precondition(request.httpMethod == (api || feed || web || asset ? "GET" : "HEAD"))
        if api {
            precondition(request.value(forHTTPHeaderField: "Accept") == "application/vnd.github.html+json")
            precondition(query["per_page"] == "\(UpdateCheck.pageSize)" && apiPage >= 1)
        }
        if web {
            precondition(request.value(forHTTPHeaderField: "Accept") == "text/html")
        }
        precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
        if let failure = Self.failure {
            client?.urlProtocol(self, didFailWithError: failure)
            return
        }
        let headers: [String: String]?
        if api {
            var fields: [String: String] = [:]
            if let remaining = Self.remaining { fields["X-RateLimit-Remaining"] = remaining }
            if let link = apiPage == 1 ? Self.link : nil { fields["Link"] = link }
            headers = fields
        } else if asset {
            headers = ["Content-Length": "\(Self.assetBody.count)"]
        } else {
            headers = nil
        }
        let response = HTTPURLResponse(url: api || feed || web || asset ? request.url! : Self.responseURL,
                                       statusCode: api ? Self.status : feed ? Self.feedStatus : web ? Self.webStatus : asset ? Self.assetStatus : Self.fallbackStatus,
                                       httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if api { client?.urlProtocol(self, didLoad: Self.pageBodies[apiPage] ?? Self.body) }
        if feed { client?.urlProtocol(self, didLoad: Self.feedBody) }
        if web { client?.urlProtocol(self, didLoad: Self.webBodies[apiPage] ?? Data()) }
        if asset { client?.urlProtocol(self, didLoad: Self.assetBody) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class UpdateTestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var opened = false

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if opened {
                lock.unlock()
                continuation.resume()
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }

    func open() {
        lock.lock()
        opened = true
        let continuation = continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume()
    }
}

private final class UpdateProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Double?] = []

    func append(_ value: Double?) {
        lock.lock()
        storage.append(value)
        lock.unlock()
    }

    var values: [Double?] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

enum UpdateSelfCheck {
    private static func releaseData(_ tag: String, draft: Bool = false, prerelease: Bool = false, notes: String = "") -> Data {
        try! JSONSerialization.data(withJSONObject: ["tag_name": tag, "draft": draft, "prerelease": prerelease, "body_html": notes])
    }

    private static func apiRelease(_ tag: String, draft: Bool = false, prerelease: Bool = false,
                                   notes: String = "", published: String = "2026-12-23T00:00:00Z") -> [String: Any] {
        ["tag_name": tag, "draft": draft, "prerelease": prerelease, "body_html": notes, "published_at": published]
    }

    private static func releaseListData(_ entries: [[String: Any]]) -> Data {
        try! JSONSerialization.data(withJSONObject: entries)
    }

    private static func releaseListData(_ tag: String, draft: Bool = false, prerelease: Bool = false,
                                        notes: String = "", published: String = "2026-12-23T00:00:00Z") -> Data {
        releaseListData([apiRelease(tag, draft: draft, prerelease: prerelease, notes: notes, published: published)])
    }

    private static func bumpVersion(_ version: String, by delta: Int) -> String {
        var parts = version.split(separator: ".").compactMap { Int($0) }
        while parts.count < 3 { parts.append(0) }
        parts[2] = max(0, parts[2] + delta)
        return parts.prefix(3).map(String.init).joined(separator: ".")
    }

    private static func release(_ tag: String) -> URL {
        UpdateCheck.repositoryURL.appendingPathComponent("releases/tag").appendingPathComponent(tag)
    }

    @MainActor static func run() async throws {
        let diagnostics = try UpdateInstaller.run("/usr/bin/head", ["-c", "131072", "/dev/zero"],
                                                   errorPrefix: "fixture", timeout: 2)
        precondition(diagnostics.utf8.count == 65_536, "A chatty updater subprocess must finish with bounded diagnostics")
        do {
            _ = try UpdateInstaller.run("/bin/sleep", ["5"], errorPrefix: "fixture", timeout: 0.1)
            preconditionFailure("A stuck updater subprocess must time out")
        } catch {
            precondition(error.localizedDescription == "fixture：操作超时。")
        }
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
        UpdateFixtureProtocol.status = 200
        UpdateFixtureProtocol.remaining = nil
        UpdateFixtureProtocol.link = nil
        UpdateFixtureProtocol.pageBodies = [:]
        UpdateFixtureProtocol.body = releaseListData([
            apiRelease("v0.2.10", notes: "<p>API notes</p>", published: "2026-12-23T10:00:00Z"),
            apiRelease("v0.2.9", notes: "<p>Older notes</p>", published: "2026-12-20T10:00:00Z"),
            apiRelease("v0.9.0", draft: true),
            apiRelease("v0.8.0", prerelease: true),
            apiRelease("vbad")
        ])
        UpdateFixtureProtocol.link = "<\(UpdateCheck.releasesURL(page: 1))&page=2>; rel=\"next\""
        let beforeAPI = UpdateFixtureProtocol.requests
        let check = try await UpdateCheck.checkForUpdate(current: "0.2.9", session: session)
        precondition(check.latest?.url == release("v0.2.10") && check.latest?.notesHTML == "<p>API notes</p>" &&
                     check.latest?.publishedAt != nil &&
                     check.page.releases.map(\.version) == ["0.2.10", "0.2.9"] &&
                     check.page.hasMore && UpdateFixtureProtocol.requests == beforeAPI + 1 &&
                     UpdateFixtureProtocol.urls.last == UpdateCheck.releasesURL(page: 1))
        let currentCheck = try await UpdateCheck.checkForUpdate(current: "0.2.10", session: session)
        precondition(currentCheck.latest == nil && currentCheck.page.releases.map(\.version) == ["0.2.10", "0.2.9"],
                     "An up-to-date check must still return release history")
        UpdateFixtureProtocol.link = nil
        let terminalPage = try await UpdateCheck.releases(page: 1, current: "0.2.9", session: session)
        precondition(!terminalPage.hasMore)
        UpdateFixtureProtocol.pageBodies[2] = releaseListData("v0.2.8", notes: "<p>Page two</p>")
        let secondPage = try await UpdateCheck.releases(page: 2, current: "0.2.9", session: session)
        precondition(secondPage.releases.map(\.version) == ["0.2.8"] && !secondPage.hasMore &&
                     UpdateFixtureProtocol.urls.last == UpdateCheck.releasesURL(page: 2))
        UpdateFixtureProtocol.pageBodies = [:]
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
        UpdateFixtureProtocol.body = releaseListData("v0.2.10")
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
              <entry>
                <link rel="alternate" href="\(release("v0.2.11"))"/>
                <updated>2026-12-23T10:00:00Z</updated>
                <content type="html">&lt;p&gt;Newer notes&lt;/p&gt;</content>
              </entry>
              <entry>
                <content type="html">&lt;p&gt;Atom notes &amp;amp; details&lt;/p&gt;</content>
                <link rel="alternate" href="\(release("v0.2.10"))"/>
                <updated>2026-12-20T10:00:00Z</updated>
              </entry>
              <entry>
                <link rel="alternate" href="https://example.com/ShawnKung/Perch/releases/tag/v0.2.8"/>
                <content type="html">Ignored</content>
              </entry>
              <entry>
                <link rel="alternate" href="\(release("v9.9.9-pre"))"/>
                <content type="html">Ignored</content>
              </entry>
            </feed>
            """.utf8)
        let beforeFallback = UpdateFixtureProtocol.requests
        let fallback = try await UpdateCheck.checkForUpdate(current: "0.2.9", session: session)
        precondition(fallback.latest?.url == release("v0.2.11") &&
                     fallback.latest?.notesHTML == "<p>Newer notes</p>" &&
                     fallback.page.releases.map(\.version) == ["0.2.11", "0.2.10"] &&
                     !fallback.page.hasMore &&
                     UpdateFixtureProtocol.requests == beforeFallback + 2 &&
                     Array(UpdateFixtureProtocol.urls.suffix(2)) == [UpdateCheck.releasesURL(page: 1), UpdateCheck.feedURL])
        let beforeCurrent = UpdateFixtureProtocol.requests
        let current = try await UpdateCheck.latestRelease(current: "0.2.11", session: session)
        precondition(current == nil && UpdateFixtureProtocol.requests == beforeCurrent + 2)
        UpdateFixtureProtocol.feedStatus = 503
        let beforeHeadFallback = UpdateFixtureProtocol.requests
        let withoutNotes = try await UpdateCheck.latestRelease(current: "0.2.9", session: session)
        precondition(withoutNotes?.url == release("v0.2.10") && withoutNotes?.notesHTML == nil &&
                     UpdateFixtureProtocol.requests == beforeHeadFallback + 3)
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
        UpdateFixtureProtocol.feedStatus = 200
        UpdateFixtureProtocol.status = 200
        UpdateFixtureProtocol.remaining = nil
        let beforeInvalidCurrent = UpdateFixtureProtocol.requests
        do {
            _ = try await UpdateCheck.latestRelease(current: "invalid", session: session)
            preconditionFailure("An invalid installed version must fail")
        } catch is PerchError {}
        precondition(UpdateFixtureProtocol.requests == beforeInvalidCurrent, "Invalid installed versions must fail before requesting")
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
        let scheduleNow = Date(timeIntervalSince1970: 1_700_000_000)
        precondition(UpdateSchedule.isDue(lastCheck: nil, now: scheduleNow))
        precondition(UpdateSchedule.isDue(lastCheck: scheduleNow.addingTimeInterval(-UpdateSchedule.interval),
                                          now: scheduleNow))
        precondition(!UpdateSchedule.isDue(lastCheck: scheduleNow.addingTimeInterval(-UpdateSchedule.interval + 1),
                                           now: scheduleNow))
        precondition(abs(UpdateSchedule.nextCheckDate(
            lastCheck: scheduleNow.addingTimeInterval(-30), now: scheduleNow)
            .timeIntervalSince(scheduleNow) - (UpdateSchedule.interval - 30)) < 0.001)
        precondition(UpdateSchedule.nextCheckDate(lastCheck: nil, now: scheduleNow) == scheduleNow)
        UpdateSchedule.recordCheck(at: scheduleNow, in: defaults)
        precondition(abs((UpdateSchedule.lastCheck(in: defaults) ?? .distantPast)
            .timeIntervalSince(scheduleNow)) < 0.001)
        defaults.removeObject(forKey: UpdateSchedule.lastCheckKey)
        let store = Store(defaults: defaults)
        store.updateDownloader = { _, _, _ in throw PerchError("下载更新失败：测试未配置") }
        print("PASS: API notes, exhausted-403 HEAD and version-matched Atom, stable releases, trusted redirects and failure boundaries")
        UpdateFixtureProtocol.failure = nil
        UpdateFixtureProtocol.body = releaseListData("v0.2.9")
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
        defaults.removeObject(forKey: UpdateSchedule.lastCheckKey)
        store.checkForUpdates(current: "0.2.9", session: session)
        try await AISelfCheck.wait { !store.checkingUpdate }
        precondition(store.updateCheckMessage == nil, "Automatic check failures must stay silent")
        UpdateFixtureProtocol.status = 200
        UpdateFixtureProtocol.body = releaseListData("v0.2.10")
        store.checkForUpdates(manual: true, current: "0.2.9", session: session)
        try await AISelfCheck.wait { !store.checkingUpdate }
        precondition(store.availableUpdate?.version == "0.2.10" && store.updateCheckMessage == nil)
        try await AISelfCheck.wait { store.updatePhase.errorMessage != nil }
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

        // Rate-limited Atom fallback advertises full pages and older history falls back to the public releases page.
        UpdateFixtureProtocol.failure = nil
        UpdateFixtureProtocol.status = 403
        UpdateFixtureProtocol.remaining = "0"
        UpdateFixtureProtocol.feedStatus = 200
        UpdateFixtureProtocol.webStatus = 200
        UpdateFixtureProtocol.webBodies = [:]
        let atomEntries = (0..<UpdateCheck.pageSize).map { index in
            """
            <entry>
              <link rel="alternate" href="\(release("v0.2.\(40 - index)"))"/>
              <updated>2026-12-23T10:00:00Z</updated>
              <content type="html">&lt;p&gt;Notes&lt;/p&gt;</content>
            </entry>
            """
        }.joined()
        UpdateFixtureProtocol.feedBody = Data("<feed xmlns=\"http://www.w3.org/2005/Atom\">\(atomEntries)</feed>".utf8)
        let fullFallback = try await UpdateCheck.releases(page: 1, current: "0.2.9", session: session)
        precondition(fullFallback.releases.count == UpdateCheck.pageSize && fullFallback.hasMore,
                     "A full Atom page must not claim the history is exhausted")
        let repoPath = UpdateCheck.repositoryURL.path
        UpdateFixtureProtocol.webBodies[2] = Data("""
            <html><body>
            <section id="release-v0.2.31" data-release-anchor="release-v0.2.31">
              <a href="\(repoPath)/releases/tag/v0.2.31">v0.2.31</a>
              <relative-time datetime="2026-12-10T08:00:00Z"></relative-time>
              <div data-pjax="true" data-test-selector="body-content" data-view-component="true" class="markdown-body">
                <p>Older notes</p><div class="nested">nested</div><ul><li>item</li></ul>
              </div>
            </section>
            <section id="release-v0.2.30" data-release-anchor="release-v0.2.30">
              <a href="\(repoPath)/releases/tag/v0.2.30">v0.2.30</a>
              <div data-test-selector="body-content" class="markdown-body"><p>No date</p></div>
            </section>
            <a href="\(repoPath)/releases?page=3">Next</a>
            </body></html>
            """.utf8)
        let webPage = try await UpdateCheck.releases(page: 2, current: "0.2.9", session: session)
        precondition(webPage.releases.map(\.version) == ["0.2.31", "0.2.30"] &&
                     webPage.hasMore &&
                     webPage.releases[0].notesHTML?.contains("<p>Older notes</p><div class=\"nested\">nested</div><ul><li>item</li></ul>") == true &&
                     webPage.releases[0].publishedAt != nil &&
                     webPage.releases[1].publishedAt == nil,
                     "Rate-limited older pages must parse the public releases page without claiming exhaustion")
        UpdateFixtureProtocol.webBodies[3] = Data("<html><body></body></html>".utf8)
        let lastWebPage = try await UpdateCheck.releases(page: 3, current: "0.2.9", session: session)
        precondition(lastWebPage.releases.isEmpty && !lastWebPage.hasMore)
        UpdateFixtureProtocol.webStatus = 503
        do {
            _ = try await UpdateCheck.releases(page: 4, current: "0.2.9", session: session)
            preconditionFailure("A failed web fallback must report an error")
        } catch is PerchError {}
        UpdateFixtureProtocol.status = 200
        UpdateFixtureProtocol.remaining = nil
        UpdateFixtureProtocol.webStatus = 200
        UpdateFixtureProtocol.webBodies = [:]
        UpdateFixtureProtocol.feedStatus = 200
        UpdateFixtureProtocol.failure = nil

        // Recent release history shares the update request, caches across launches and paginates on demand.
        UpdateFixtureProtocol.failure = nil
        UpdateFixtureProtocol.status = 200
        UpdateFixtureProtocol.remaining = nil
        UpdateFixtureProtocol.link = "<page=2>; rel=\"next\""
        UpdateFixtureProtocol.body = releaseListData([
            apiRelease("v0.2.10", notes: "<h2>0.2.10 更新</h2><ul><li>最新说明</li></ul>", published: "2026-12-23T10:00:00Z"),
            apiRelease("v0.2.9", notes: "<p>Only English release notes</p>", published: "2026-12-20T10:00:00Z")
        ])
        UpdateFixtureProtocol.pageBodies[2] = releaseListData([
            apiRelease("v0.2.8", notes: "", published: "2026-12-18T10:00:00Z"),
            apiRelease("v0.2.9", notes: "duplicate", published: "2026-12-20T10:00:00Z")
        ])
        let historySuite = "dev.perch.update-history-tests.\(UUID().uuidString)"
        let historyDefaults = UserDefaults(suiteName: historySuite)!
        defer { historyDefaults.removePersistentDomain(forName: historySuite) }
        let historyStore = Store(defaults: historyDefaults)
        historyStore.updateDownloader = { _, _, _ in throw PerchError("下载更新失败：测试未配置") }
        let beforeHistory = UpdateFixtureProtocol.requests
        historyStore.checkForUpdates(manual: true, current: "0.2.9", session: session)
        try await AISelfCheck.wait { !historyStore.checkingUpdate }
        precondition(UpdateFixtureProtocol.requests == beforeHistory + 1 &&
                     historyStore.recentReleases.map(\.version) == ["0.2.10", "0.2.9"] &&
                     historyStore.recentReleasesHasMore &&
                     historyStore.availableUpdate?.version == "0.2.10" &&
                     historyStore.recentReleases.first?.notesHTML?.contains("最新说明") == true)
        try await AISelfCheck.wait { historyStore.updatePhase.errorMessage != nil }
        let reloadedHistory = Store(defaults: historyDefaults)
        precondition(reloadedHistory.recentReleases.map(\.version) == ["0.2.10", "0.2.9"] &&
                     reloadedHistory.recentReleasesHasMore && reloadedHistory.availableUpdate == nil,
                     "Cached release history must survive a relaunch without another request")
        let beforeMore = UpdateFixtureProtocol.requests
        historyStore.loadMoreReleases(current: "0.2.9", session: session)
        try await AISelfCheck.wait { !historyStore.loadingMoreReleases }
        precondition(UpdateFixtureProtocol.requests == beforeMore + 1 &&
                     UpdateFixtureProtocol.urls.last == UpdateCheck.releasesURL(page: 2) &&
                     historyStore.recentReleases.map(\.version) == ["0.2.10", "0.2.9", "0.2.8"] &&
                     !historyStore.recentReleasesHasMore && historyStore.releaseHistoryError == nil,
                     "Load more must append one page, deduplicate tags and update hasMore")
        historyStore.loadMoreReleases(current: "0.2.9", session: session)
        try await Task.sleep(nanoseconds: 30_000_000)
        precondition(UpdateFixtureProtocol.requests == beforeMore + 1, "An exhausted history must not request again")
        let cachedMore = Store(defaults: historyDefaults)
        precondition(cachedMore.recentReleases.map(\.version) == ["0.2.10", "0.2.9", "0.2.8"] &&
                     !cachedMore.recentReleasesHasMore)
        UpdateFixtureProtocol.link = nil
        UpdateFixtureProtocol.pageBodies = [:]
        print("PASS: release history shares the update request, caches across launches and paginates once per page")

        func stagedPreparer(root: URL) -> (URL, UpdateCheck.Release, URL) async throws -> PreparedUpdate {
            { _, release, target in
                let staging = root.appendingPathComponent("stage-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                return PreparedUpdate(release: release, stagingDirectory: staging,
                                      appURL: staging.appendingPathComponent("Perch.app"),
                                      targetApp: target,
                                      backupApp: staging.appendingPathComponent("previous.app"))
            }
        }

        // Shared 3-hour throttling across launches, manual bypass, wake handling and persisted timestamps.
        UpdateFixtureProtocol.failure = nil
        UpdateFixtureProtocol.status = 200
        UpdateFixtureProtocol.remaining = nil
        UpdateFixtureProtocol.responseURL = release("v0.2.10")
        UpdateFixtureProtocol.body = releaseListData("v0.2.9")
        let scheduleSuite = "dev.perch.update-schedule-tests.\(UUID().uuidString)"
        let scheduleDefaults = UserDefaults(suiteName: scheduleSuite)!
        defer { scheduleDefaults.removePersistentDomain(forName: scheduleSuite) }
        let scheduleStore = Store(defaults: scheduleDefaults)
        scheduleStore.updateDownloader = { _, _, _ in throw PerchError("下载更新失败：测试未配置") }
        UpdateSchedule.recordCheck(at: Date(), in: scheduleDefaults)
        let beforeRecent = UpdateFixtureProtocol.requests
        scheduleStore.checkForUpdates(current: "0.2.9", session: session)
        precondition(!scheduleStore.checkingUpdate && UpdateFixtureProtocol.requests == beforeRecent,
                     "Automatic checks must reuse the persisted 3-hour interval")
        let relaunched = Store(defaults: scheduleDefaults)
        relaunched.checkForUpdates(current: "0.2.9", session: session)
        precondition(UpdateFixtureProtocol.requests == beforeRecent,
                     "A new process must share the same throttling timestamp")
        scheduleStore.checkForUpdates(manual: true, current: "0.2.9", session: session)
        try await AISelfCheck.wait { !scheduleStore.checkingUpdate }
        precondition(UpdateFixtureProtocol.requests == beforeRecent + 1 &&
                     abs((scheduleStore.lastUpdateCheckAt ?? .distantPast).timeIntervalSinceNow) < 5,
                     "Manual checks bypass the interval and reset the next automatic time")
        UpdateSchedule.recordCheck(at: Date().addingTimeInterval(-UpdateSchedule.interval - 1), in: scheduleDefaults)
        let beforeDue = UpdateFixtureProtocol.requests
        relaunched.checkForUpdates(current: "0.2.9", session: session)
        try await AISelfCheck.wait { !relaunched.checkingUpdate }
        precondition(UpdateFixtureProtocol.requests == beforeDue + 1 &&
                     abs((relaunched.lastUpdateCheckAt ?? .distantPast).timeIntervalSinceNow) < 5,
                     "Expired automatic checks must run and record the attempt time")
        UpdateSchedule.recordCheck(at: Date().addingTimeInterval(-UpdateSchedule.interval - 1), in: scheduleDefaults)
        UpdateFixtureProtocol.failure = URLError(.notConnectedToInternet)
        let beforeOfflineAttempt = UpdateFixtureProtocol.requests
        relaunched.checkForUpdates(current: "0.2.9", session: session)
        try await AISelfCheck.wait { !relaunched.checkingUpdate }
        precondition(UpdateFixtureProtocol.requests == beforeOfflineAttempt + 1 &&
                     abs((relaunched.lastUpdateCheckAt ?? .distantPast).timeIntervalSinceNow) < 5,
                     "Failed automatic attempts must still advance the timestamp")
        relaunched.checkForUpdates(current: "0.2.9", session: session)
        precondition(UpdateFixtureProtocol.requests == beforeOfflineAttempt + 1,
                     "A recent failed attempt must not be retried on the next launch")
        UpdateFixtureProtocol.failure = nil
        scheduleDefaults.removeObject(forKey: UpdateSchedule.lastCheckKey)
        let schedulerStore = Store(defaults: scheduleDefaults)
        schedulerStore.updateDownloader = { _, _, _ in throw PerchError("下载更新失败：测试未配置") }
        let beforeStart = UpdateFixtureProtocol.requests
        schedulerStore.startUpdateScheduling(current: "0.2.9", session: session)
        try await AISelfCheck.wait { !schedulerStore.checkingUpdate }
        precondition(UpdateFixtureProtocol.requests == beforeStart + 1 && schedulerStore.updateCheckScheduled,
                     "Starting automatic scheduling must check when due and arm one timer")
        let afterStart = UpdateFixtureProtocol.requests
        schedulerStore.handleUpdateWake(current: "0.2.9", session: session)
        precondition(UpdateFixtureProtocol.requests == afterStart && schedulerStore.updateCheckScheduled,
                     "Wake handling must only compare timestamps while the interval is still fresh")
        UpdateSchedule.recordCheck(at: Date().addingTimeInterval(-UpdateSchedule.interval - 1), in: scheduleDefaults)
        schedulerStore.handleUpdateWake(current: "0.2.9", session: session)
        try await AISelfCheck.wait { !schedulerStore.checkingUpdate }
        precondition(UpdateFixtureProtocol.requests == afterStart + 1,
                     "Wake handling must check once the persisted interval has expired")
        schedulerStore.stopUpdateScheduling()
        precondition(!schedulerStore.updateCheckScheduled)

        // Running AI conversations include active turns, ACP children and subagents, but not archived sessions.
        precondition(!AISession().isExecuting)
        precondition(AISession(requestID: UUID()).isExecuting)
        precondition(!AISession(requestID: UUID(), isArchived: true).isExecuting)
        precondition(AISession(acpChildren: [
            ACPChildSession(remoteID: "fixture", parentID: nil, status: "running")
        ]).isExecuting)
        precondition(AISession(acpChildren: [
            ACPChildSession(remoteID: "fixture", parentID: nil, status: "requires_action")
        ]).isExecuting)
        precondition(!AISession(acpChildren: [
            ACPChildSession(remoteID: "fixture", parentID: nil, status: "completed")
        ]).isExecuting)
        let executingSuite = "dev.perch.update-ai-tests.\(UUID().uuidString)"
        let executingDefaults = UserDefaults(suiteName: executingSuite)!
        defer { executingDefaults.removePersistentDomain(forName: executingSuite) }
        let executingStore = Store(defaults: executingDefaults)
        precondition(!executingStore.ai.hasRunningConversation)
        executingStore.ai.seedPreview(generating: true)
        precondition(executingStore.ai.hasRunningConversation)
        executingStore.ai.stop(AIController.homeID)
        precondition(!executingStore.ai.hasRunningConversation)

        // New versions download automatically; the same failed tag waits for a manual retry.
        let autoSuite = "dev.perch.update-auto-tests.\(UUID().uuidString)"
        let autoDefaults = UserDefaults(suiteName: autoSuite)!
        defer { autoDefaults.removePersistentDomain(forName: autoSuite) }
        let autoRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("perch-update-auto-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: autoRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: autoRoot) }
        var autoDownloads: [String] = []
        let autoGate = UpdateTestGate()
        let autoStore = Store(defaults: autoDefaults)
        autoStore.updateTargetURL = autoRoot.appendingPathComponent("Perch.app")
        autoStore.updatePreparer = stagedPreparer(root: autoRoot)
        autoStore.updateDownloader = { release, _, progress in
            autoDownloads.append(release.tag)
            progress(0.35)
            await autoGate.wait()
            let dir = autoRoot.appendingPathComponent("download-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir.appendingPathComponent("Perch.zip")
        }
        UpdateFixtureProtocol.failure = nil
        UpdateFixtureProtocol.status = 200
        UpdateFixtureProtocol.remaining = nil
        UpdateFixtureProtocol.body = releaseListData("v0.2.10")
        autoStore.checkForUpdates(manual: true, current: "0.2.9", session: session)
        try await AISelfCheck.wait { autoStore.updatePhase == .downloading && autoStore.updateDownloadProgress == 0.35 }
        precondition(autoStore.updateDownloadProgress == 0.35,
                     "Automatic downloads must publish progress before staging")
        autoGate.open()
        try await AISelfCheck.wait { !autoStore.checkingUpdate }
        try await AISelfCheck.wait { autoStore.updatePhase == .ready }
        precondition(autoStore.availableUpdate?.version == "0.2.10" && autoDownloads == ["v0.2.10"] &&
                     autoStore.updateDownloadProgress == nil,
                     "A detected release must download automatically without a click")
        let autoFailSuite = "dev.perch.update-auto-fail-tests.\(UUID().uuidString)"
        let autoFailDefaults = UserDefaults(suiteName: autoFailSuite)!
        defer { autoFailDefaults.removePersistentDomain(forName: autoFailSuite) }
        var failedAttempts: [String] = []
        let autoFailStore = Store(defaults: autoFailDefaults)
        autoFailStore.updateTargetURL = autoRoot.appendingPathComponent("PerchFail.app")
        autoFailStore.updatePreparer = stagedPreparer(root: autoRoot)
        autoFailStore.updateDownloader = { release, _, _ in
            failedAttempts.append(release.tag)
            if release.tag == "v0.2.10" { throw PerchError("下载更新失败：网络不可用") }
            let dir = autoRoot.appendingPathComponent("download-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir.appendingPathComponent("Perch.zip")
        }
        UpdateFixtureProtocol.body = releaseListData("v0.2.10")
        autoFailStore.checkForUpdates(manual: true, current: "0.2.9", session: session)
        try await AISelfCheck.wait { !autoFailStore.checkingUpdate }
        try await AISelfCheck.wait { autoFailStore.updatePhase.errorMessage != nil }
        precondition(failedAttempts == ["v0.2.10"] &&
                     autoFailStore.updatePhase.errorMessage == "下载更新失败：网络不可用")
        UpdateSchedule.recordCheck(at: Date().addingTimeInterval(-UpdateSchedule.interval - 1), in: autoFailDefaults)
        autoFailStore.checkForUpdates(current: "0.2.9", session: session)
        try await AISelfCheck.wait { !autoFailStore.checkingUpdate }
        try await Task.sleep(nanoseconds: 30_000_000)
        precondition(failedAttempts == ["v0.2.10"] && autoFailStore.updatePhase.errorMessage != nil,
                     "The same failed tag must not retry automatically")
        UpdateFixtureProtocol.body = releaseListData("v0.2.11")
        UpdateSchedule.recordCheck(at: Date().addingTimeInterval(-UpdateSchedule.interval - 1), in: autoFailDefaults)
        autoFailStore.checkForUpdates(current: "0.2.9", session: session)
        try await AISelfCheck.wait { !autoFailStore.checkingUpdate }
        try await AISelfCheck.wait { autoFailStore.updatePhase == .ready }
        precondition(autoFailStore.availableUpdate?.version == "0.2.11" &&
                     failedAttempts == ["v0.2.10", "v0.2.11"],
                     "A newer tag must reset a failed download and download automatically")

        // Confirmation gating for ready updates while AI is running.
        let confirmSuite = "dev.perch.update-confirm-tests.\(UUID().uuidString)"
        let confirmDefaults = UserDefaults(suiteName: confirmSuite)!
        defer { confirmDefaults.removePersistentDomain(forName: confirmSuite) }
        let confirmRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("perch-update-confirm-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: confirmRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: confirmRoot) }
        let confirmStore = Store(defaults: confirmDefaults)
        var confirmLaunched = false
        var confirmQuit = false
        confirmStore.updateTargetURL = confirmRoot.appendingPathComponent("Perch.app")
        confirmStore.updatePreparer = stagedPreparer(root: confirmRoot)
        confirmStore.updateDownloader = { _, _, _ in
            let dir = confirmRoot.appendingPathComponent("download-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir.appendingPathComponent("Perch.zip")
        }
        confirmStore.updateLauncher = { _ in confirmLaunched = true }
        confirmStore.quitForUpdate = { confirmQuit = true }
        confirmStore.availableUpdate = .init(tag: "v0.2.10", version: "0.2.10")
        confirmStore.performUpdateAction()
        try await AISelfCheck.wait { confirmStore.updatePhase == .ready }
        confirmStore.ai.seedPreview(generating: true)
        confirmStore.performUpdateAction()
        precondition(confirmStore.confirmingUpdate && !confirmLaunched && !confirmQuit &&
                     confirmStore.updatePhase == .ready,
                     "Running AI conversations must gate installing an update")
        confirmStore.cancelUpdateConfirmation()
        precondition(!confirmStore.confirmingUpdate && confirmStore.updatePhase == .ready && !confirmLaunched)
        confirmStore.performUpdateAction()
        precondition(confirmStore.confirmingUpdate)
        confirmStore.confirmUpdateInstall()
        precondition(confirmLaunched && confirmQuit && confirmStore.updatePhase == .installing &&
                     !confirmStore.confirmingUpdate)
        print("PASS: 3-hour persisted throttling, manual bypass, wake comparison, automatic downloads and AI confirmation gating")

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
        let flowGate = UpdateTestGate()
        let stageGate = UpdateTestGate()
        flowStore.availableUpdate = .init(tag: "v0.2.10", version: "0.2.10")
        flowStore.updateTargetURL = stagingRoot.appendingPathComponent("Perch.app")
        flowStore.updateDownloader = { release, _, progress in
            downloadTag = release.tag
            progress(0.42)
            await flowGate.wait()
            progress(0.73)
            let dir = stagingRoot.appendingPathComponent("download-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir.appendingPathComponent("Perch.zip")
        }
        flowStore.updatePreparer = { _, release, target in
            preparedTarget = target
            await stageGate.wait()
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
        try await AISelfCheck.wait { flowStore.updatePhase == .downloading && flowStore.updateDownloadProgress == 0.42 }
        precondition(flowStore.updateDownloadProgress == 0.42, "Downloads must publish progress")
        flowGate.open()
        try await AISelfCheck.wait { flowStore.updatePhase == .staging && preparedTarget != nil }
        precondition(flowStore.updateDownloadProgress == nil)
        stageGate.open()
        try await AISelfCheck.wait { flowStore.updatePhase == .ready }
        precondition(downloadTag == "v0.2.10" && preparedTarget == flowStore.updateTargetURL &&
                     flowStore.updateDownloadProgress == nil,
                     "Progress must clear after download completes")
        flowStore.performUpdateAction()
        precondition(launched && quit && flowStore.updatePhase == .installing)

        let cancelledStage = Store(defaults: defaults)
        let cancelGate = UpdateTestGate()
        let staleStage = stagingRoot.appendingPathComponent("cancelled-stage", isDirectory: true)
        let staleDownload = stagingRoot.appendingPathComponent("cancelled-download", isDirectory: true)
        cancelledStage.availableUpdate = flowStore.availableUpdate
        cancelledStage.updateDownloader = { _, _, _ in
            try FileManager.default.createDirectory(at: staleDownload, withIntermediateDirectories: false)
            return staleDownload.appendingPathComponent("Perch.zip")
        }
        cancelledStage.updatePreparer = { _, release, target in
            try FileManager.default.createDirectory(at: staleStage, withIntermediateDirectories: false)
            await cancelGate.wait()
            return PreparedUpdate(release: release, stagingDirectory: staleStage,
                                  appURL: staleStage.appendingPathComponent("Perch.app"), targetApp: target,
                                  backupApp: staleStage.appendingPathComponent("previous.app"))
        }
        cancelledStage.performUpdateAction()
        try await AISelfCheck.wait { cancelledStage.updatePhase == .staging && FileManager.default.fileExists(atPath: staleStage.path) }
        cancelledStage.cancelPendingUpdate()
        cancelGate.open()
        try await AISelfCheck.wait { !FileManager.default.fileExists(atPath: staleStage.path) && !FileManager.default.fileExists(atPath: staleDownload.path) }
        precondition(cancelledStage.updatePhase == .idle)

        let failureStore = Store(defaults: defaults)
        var attempts = 0
        failureStore.availableUpdate = .init(tag: "v0.2.10", version: "0.2.10")
        failureStore.updateDownloader = { _, _, _ in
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
        let assetProgress = UpdateProgressRecorder()
        let archive = try await UpdateInstaller.download(updateRelease, session: session) {
            assetProgress.append($0)
        }
        precondition((try? Data(contentsOf: archive)) == Data("fixture zip".utf8) &&
                     assetProgress.values.compactMap { $0 }.last == 1.0,
                     "Release download must report byte progress")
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

    private static func makeApp(at app: URL, version: String, main: Data, vault: Data, aiKeys: Data,
                                signer: String = "trusted") throws {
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
            "LSMinimumSystemVersion": "13.0",
            "FixtureSigner": signer
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: app.appendingPathComponent("Contents/Info.plist"))
        for (name, data) in [("Perch", main), ("PerchVault", vault), ("PerchAIKeys", aiKeys)] {
            let url = macos.appendingPathComponent(name)
            try data.write(to: url)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            if name != "Perch" {
                try UpdateInstaller.run("/usr/bin/codesign", ["--force", "--sign", "-", url.path],
                                        errorPrefix: "Unable to sign fixture helper")
            }
        }
        try UpdateInstaller.run("/usr/bin/codesign",
                                ["--force", "--sign", "-",
                                 "-r", "=designated => identifier \"dev.perch.menubar\" and info[FixtureSigner] = \"\(signer)\"",
                                 app.path],
                                errorPrefix: "Unable to sign fixture app")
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
                                  backup: URL, staging: URL, noOpen: Bool = true) throws {
        let script = root.appendingPathComponent("helper-\(UUID().uuidString).sh")
        try bytes.write(to: script, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path, String(pid), staged.path, target.path, backup.path, staging.path]
        var env = ProcessInfo.processInfo.environment
        env["PERCH_UPDATE_NO_OPEN"] = noOpen ? "1" : "0"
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

        let otherSource = root.appendingPathComponent("other/Perch.app", isDirectory: true)
        try makeApp(at: otherSource, version: "0.4.2", main: trueBytes, vault: trueBytes, aiKeys: trueBytes, signer: "other")
        let otherArchive = root.appendingPathComponent("other.zip")
        try zipApp(otherSource, to: otherArchive)
        do {
            _ = try UpdateInstaller.prepare(archive: otherArchive, release: release, targetApp: target)
            preconditionFailure("A valid app with the wrong signing identity must be rejected")
        } catch let error as PerchError {
            precondition(error.message.contains("签名身份"))
        }
        precondition(plistVersion(target) == "0.4.1")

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
        let launchStage = try UpdateInstaller.prepare(archive: archive, release: release, targetApp: rollbackTarget)
        let failingOpener = Data(String(decoding: helperBytes, as: UTF8.self)
            .replacingOccurrences(of: "/usr/bin/open", with: "/usr/bin/false").utf8)
        do {
            try runHelper(failingOpener, root: root, pid: 999_999, staged: launchStage.appURL,
                          target: rollbackTarget, backup: launchStage.backupApp, staging: launchStage.stagingDirectory, noOpen: false)
            preconditionFailure("A launch failure must trigger rollback")
        } catch HelperFailure.exitCode {}
        precondition(plistVersion(rollbackTarget) == "0.4.1")
        precondition(!fm.fileExists(atPath: launchStage.stagingDirectory.path))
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
        store.updateDownloader = { _, _, _ in throw PerchError("下载更新失败：网络不可用") }
        _ = updateButton.accessibilityPerformPress()
        try? await AISelfCheck.wait(timeout: 2) { store.updatePhase.errorMessage != nil }
        await settle()
        precondition(updateButton.title == "重试更新" && updateButton.toolTip?.contains("更新失败") == true &&
                     updateButton.isEnabled && window.attachedSheet == nil && NSApp.modalWindow == nil,
                     "Download failure must stay in the update row without a dialog")
        var launched = false
        var quit = false
        let downloadGate = UpdateTestGate()
        store.updateDownloader = { _, _, progress in
            progress(0.42)
            await downloadGate.wait()
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("PerchUpdate-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir.appendingPathComponent("Perch.zip")
        }
        store.updateLauncher = { _ in launched = true }
        store.quitForUpdate = { quit = true }
        _ = updateButton.accessibilityPerformPress()
        try? await AISelfCheck.wait(timeout: 2) { store.updatePhase == .downloading && store.updateDownloadProgress == 0.42 }
        await settle()
        let downloadingIndicator = updateButton as? UpdateIndicatorButton
        precondition(updateButton.title == "正在下载" && !updateButton.isEnabled &&
                     updateButton.toolTip == "正在下载 0.2.10… 42%" &&
                     downloadingIndicator?.progress == 0.42 &&
                     downloadingIndicator?.percentText == "42%" &&
                     downloadingIndicator?.symbolName == "arrow.down.circle",
                     "Downloading must expose the ring progress and percent in the sidebar: title=\(updateButton.title) enabled=\(updateButton.isEnabled) tip=\(updateButton.toolTip ?? "nil") progress=\(String(describing: downloadingIndicator?.progress)) percent=\(downloadingIndicator?.percentText ?? "nil") symbol=\(downloadingIndicator?.symbolName ?? "nil") store=\(String(describing: store.updateDownloadProgress)) \(store.updatePhase)")
        downloadGate.open()
        try? await AISelfCheck.wait(timeout: 2) { store.updatePhase == .ready }
        await settle()
        let readyIndicator = updateButton as? UpdateIndicatorButton
        precondition(updateButton.title == "立即更新" && updateButton.isEnabled &&
                     updateButton.toolTip == "已下载 0.2.10，点击替换并重启" && !launched &&
                     readyIndicator?.symbolName == "arrow.up.circle" &&
                     readyIndicator?.versionText == "0.2.10",
                     "Retry must download and offer one-click replace with the outline icon and version")
        store.ai.seedPreview(generating: true)
        await settle()
        precondition(store.ai.hasRunningConversation)
        _ = updateButton.accessibilityPerformPress()
        try? await AISelfCheck.wait(timeout: 2) { store.confirmingUpdate }
        await settle()
        precondition(store.confirmingUpdate && !launched && !quit && store.updatePhase == .ready &&
                     window.attachedSheet == nil && NSApp.modalWindow == nil,
                     "Running AI conversations must show the centered confirmation before replacing")
        try? await AISelfCheck.wait(timeout: 2) { find("稍后更新", in: root) != nil }
        let cancelButton = find("稍后更新", in: root)
        precondition(cancelButton != nil, "The confirmation must offer the safe default action")
        _ = cancelButton?.perform(NSSelectorFromString("accessibilityPerformPress"))
        await settle()
        precondition(!store.confirmingUpdate && store.updatePhase == .ready && !launched && !quit,
                     "Choosing later must keep the downloaded update ready")
        _ = updateButton.accessibilityPerformPress()
        try? await AISelfCheck.wait(timeout: 2) { find("仍然重启更新", in: root) != nil }
        await settle()
        let confirmButton = find("仍然重启更新", in: root)
        precondition(confirmButton != nil && store.confirmingUpdate,
                     "The confirmation must offer an explicit restart action")
        _ = confirmButton?.perform(NSSelectorFromString("accessibilityPerformPress"))
        try? await AISelfCheck.wait(timeout: 2) { launched && quit && store.updatePhase == .installing }
        await settle()
        precondition(launched && quit && store.updatePhase == .installing && !updateButton.isEnabled,
                     "Confirming the dialog must launch the replacement and quit")
        preview(expanded: expanded, compact: compact)
        print("PASS: clipped long tab list, bottom gradient, native wheel routing and fully visible last tab in both sidebar widths")
        print("PASS: passive sidebar indicator, expanded/compact labels, full-row hits and one-click download/replace states")
        print("PASS: AI Busy confirm dialog cancel keeps ready and confirm launches replacement")
    }

    @MainActor static func aboutUI() async {
        let suite = "dev.perch.about-ui-tests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = Store(defaults: defaults)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UpdateFixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            session.invalidateAndCancel()
            UpdateFixtureProtocol.link = nil
            UpdateFixtureProtocol.pageBodies = [:]
        }
        store.updateSession = session
        let installed = UpdateCheck.currentVersion
        let newer = bumpVersion(installed, by: 1)
        let newest = bumpVersion(installed, by: 2)
        let older = bumpVersion(installed, by: -1)
        UpdateFixtureProtocol.status = 200
        UpdateFixtureProtocol.remaining = nil
        UpdateFixtureProtocol.failure = nil
        UpdateFixtureProtocol.link = nil
        UpdateFixtureProtocol.pageBodies = [:]
        UpdateFixtureProtocol.webBodies = [:]
        UpdateFixtureProtocol.webStatus = 200
        UpdateFixtureProtocol.body = releaseListData("v\(installed)")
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
            try await AIChatPageSelfCheck.waitFor(web, """
                (() => {
                    const section = [...document.querySelectorAll('main section')].find(node => node.querySelector('.release-list'));
                    return section?.hidden === true && !document.querySelector('.release-item') &&
                        !document.body.innerText.includes('近期更新');
                })()
                """)
            store.checkForUpdates(manual: true, current: installed, session: session)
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
            try await AIChatPageSelfCheck.waitFor(web, """
                document.querySelector('.release-item[data-version="\(installed)"] .release-badge.current')?.textContent === '当前版本' &&
                document.querySelector('.release-item.is-new') === null &&
                document.querySelector('.release-notes-empty')?.textContent === '该版本未提供更新说明。' &&
                document.querySelector('.release-foot-end')?.textContent === '没有更多' &&
                !document.querySelector('.release-foot')?.textContent.includes('已显示')
                """)
            UpdateFixtureProtocol.status = 403
            store.checkForUpdates(manual: true, current: installed, session: session)
            try await AIChatPageSelfCheck.waitFor(web, "document.body.innerText.includes('403')")
            UpdateFixtureProtocol.status = 200
            let fixture = HomePageFixture(store: store, panel: panel)
            let tempRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("perch-about-update-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tempRoot) }
            var launched = false
            var quit = false
            store.updateTargetURL = tempRoot.appendingPathComponent("Perch.app")
            let aboutGate = UpdateTestGate()
            store.updateDownloader = { _, _, progress in
                progress(0.42)
                await aboutGate.wait()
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
            UpdateFixtureProtocol.link = "<page=2>; rel=\"next\""
            UpdateFixtureProtocol.pageBodies[2] = releaseListData([
                apiRelease("v\(older)", notes: "<p>Only English release notes</p>", published: "2026-12-18T10:00:00Z")
            ])
            UpdateFixtureProtocol.body = releaseListData([
                apiRelease("v\(newer)", notes: """
                <p class="remote">Fixture release notes</p><ul><li><strong>Native updates</strong></li></ul>
                <img src="https://example.invalid/pixel" onerror="alert(1)">
                <script>alert(1)</script><a href="https://example.invalid/">External link text</a>
                """, published: "2026-12-23T10:00:00Z"),
                apiRelease("v\(installed)", notes: "<p>历史版本说明</p>", published: "2026-12-20T10:00:00Z")
            ])
            store.checkForUpdates(manual: true, current: installed, session: session)
            try await AIChatPageSelfCheck.waitFor(web, """
                (() => {
                    const pct = document.querySelector('.update-percent');
                    const fill = document.querySelector('.update-fill');
                    const track = document.querySelector('.update-track');
                    const row = document.querySelector('.update-row');
                    const line = document.querySelector('.update-progress-line');
                    const release = document.querySelector('#view-release');
                    const status = document.querySelector('.update-row .about-value');
                    return pct?.textContent === '42%' && fill?.style.width === '42%' &&
                        track?.getAttribute('aria-valuenow') === '42' &&
                        row?.classList.contains('is-downloading') && line && !line.hidden &&
                        release?.textContent === '下载中…' && release?.disabled &&
                        status?.textContent === '正在下载 \(newer)…';
                })()
                """)
            aboutGate.open()
            try await AIChatPageSelfCheck.waitFor(web, """
                document.querySelector('#check-update')?.hidden &&
                    document.querySelector('#view-release:not([hidden])')?.textContent==='立即更新并重启' &&
                    document.body.innerText.includes('已下载 \(newer)') &&
                    document.querySelector('.update-progress-line')?.hidden &&
                    !document.querySelector('.update-row')?.classList.contains('is-downloading') &&
                    document.querySelector('.release-notes li strong')?.textContent==='Native updates' &&
                    document.querySelector('.release-notes')?.textContent.includes('External link text') &&
                    !document.querySelector('.release-notes :is(a,img,script,[class])')
                """)
            try await AIChatPageSelfCheck.waitFor(web, """
                (() => {
                    const filled = document.querySelector('.release-item.is-new[data-version="\(newer)"]');
                    const currentItem = document.querySelector('.release-item[data-version="\(installed)"]');
                    return filled?.classList.contains('open') &&
                        filled.querySelector('.release-badge.new')?.textContent === '可更新' &&
                        currentItem?.querySelector('.release-badge.current')?.textContent === '当前版本' &&
                        document.querySelector('#load-more-releases')?.textContent === '加载更多' &&
                        document.querySelectorAll('.release-item').length === 2;
                })()
                """)
            try await fixture.click("#load-more-releases", web: web)
            try await AIChatPageSelfCheck.waitFor(web, """
                document.querySelector('.release-item[data-version="\(older)"]') &&
                    document.querySelector('.release-foot-end')?.textContent === '没有更多' &&
                    document.querySelectorAll('.release-item').length === 3 &&
                    !document.querySelector('#load-more-releases')
                """)
            try await fixture.click(".release-item[data-version=\"\(older)\"] .release-head", web: web)
            try await AIChatPageSelfCheck.waitFor(web, """
                document.querySelector('.release-item[data-version="\(older)"]')?.classList.contains('open') &&
                    document.querySelector('.release-item[data-version="\(older)"] .release-notes')?.textContent.includes('Only English release notes') &&
                    !document.querySelector('.release-item[data-version="\(newer)"]')?.classList.contains('open')
                """)
            UpdateFixtureProtocol.link = nil
            UpdateFixtureProtocol.pageBodies = [:]
            UpdateFixtureProtocol.body = releaseListData("v\(newest)")
            store.checkForUpdates(manual: true, current: installed, session: session)
            try await AIChatPageSelfCheck.waitFor(web, """
                document.querySelector('.release-item[data-version="\(newest)"] .release-badge.new')?.textContent === '可更新' &&
                    document.querySelector('.release-item[data-version="\(newest)"] .release-notes-empty')?.textContent === '该版本未提供更新说明。' &&
                    document.querySelector('#view-release:not([hidden])')?.textContent === '立即更新并重启' &&
                    document.body.innerText.includes('\(newest)') &&
                    document.body.innerText.includes('已下载 \(newest)')
                """)
            try await fixture.click("#view-release", web: web)
            try await AISelfCheck.wait { launched && quit && store.updatePhase == .installing }
            try await AIChatPageSelfCheck.waitFor(web, """
                document.querySelector('#view-release')?.textContent === '正在更新…' &&
                    document.querySelector('#view-release')?.disabled
                """)
            print("PASS: HTML About safely shows release notes and drives automatic download, one-click replace and restart states")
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
