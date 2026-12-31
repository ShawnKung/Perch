import Foundation
import Darwin

enum UpdatePhase: Equatable {
    case idle
    case downloading
    case staging
    case ready
    case installing
    case failed(String)

    var key: String {
        switch self {
        case .idle: return "idle"
        case .downloading: return "downloading"
        case .staging: return "staging"
        case .ready: return "ready"
        case .installing: return "installing"
        case .failed: return "failed"
        }
    }

    var errorMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}

struct PreparedUpdate: Sendable {
    let release: UpdateCheck.Release
    let stagingDirectory: URL
    let appURL: URL
    let targetApp: URL
    let backupApp: URL
}

private final class UpdateDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let archive: URL
    private let maxBytes: Int64
    private let progress: @Sendable (Double?) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var task: URLSessionDownloadTask?
    private var result: Result<URL, Error>?
    private var limitExceeded = false
    private var cancelled = false
    private var lastFraction: Double?
    private var reportedUnknown = false

    init(archive: URL, maxBytes: Int64, progress: @escaping @Sendable (Double?) -> Void) {
        self.archive = archive
        self.maxBytes = maxBytes
        self.progress = progress
    }

    func start(request: URLRequest, session: URLSession) async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                lock.lock()
                if cancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.continuation = continuation
                let downloadTask = session.downloadTask(with: request)
                task = downloadTask
                lock.unlock()
                downloadTask.resume()
            }
        } onCancel: {
            self.cancel()
        }
    }

    private func cancel() {
        lock.lock()
        cancelled = true
        let task = task
        lock.unlock()
        task?.cancel()
    }

    private func report(_ fraction: Double?) {
        guard let fraction else {
            lock.lock()
            if reportedUnknown {
                lock.unlock()
                return
            }
            reportedUnknown = true
            lock.unlock()
            progress(nil)
            return
        }
        let clamped = min(1, max(0, fraction))
        lock.lock()
        if let lastFraction, clamped - lastFraction < 0.01, clamped < 1 {
            lock.unlock()
            return
        }
        lastFraction = clamped
        lock.unlock()
        progress(clamped)
    }

    private func store(_ result: Result<URL, Error>) {
        lock.lock()
        self.result = result
        lock.unlock()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > maxBytes {
            lock.lock()
            limitExceeded = true
            lock.unlock()
            downloadTask.cancel()
            return
        }
        guard totalBytesExpectedToWrite > 0 else {
            report(nil)
            return
        }
        report(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        lock.lock()
        let exceeded = limitExceeded
        lock.unlock()
        if exceeded { return }
        guard let http = downloadTask.response as? HTTPURLResponse else {
            store(.failure(PerchError("下载更新失败：响应无效。")))
            return
        }
        guard http.statusCode == 200 else {
            store(.failure(PerchError("下载更新失败（HTTP \(http.statusCode)）。")))
            return
        }
        if let final = http.url {
            let host = final.host ?? ""
            guard final.scheme == "https", host == "github.com" || host.hasSuffix(".githubusercontent.com") else {
                store(.failure(PerchError("下载更新被重定向到不受信任的地址。")))
                return
            }
        }
        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: archive.path) { try fm.removeItem(at: archive) }
            try fm.moveItem(at: location, to: archive)
            let size = Int64((try archive.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            guard size > 0, size <= maxBytes else {
                store(.failure(PerchError("更新包大小异常。")))
                return
            }
            report(1)
            store(.success(archive))
        } catch {
            store(.failure(error is PerchError ? error : PerchError("保存更新包失败：\(error.localizedDescription)")))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let exceeded = limitExceeded
        let stored = result
        let continuation = continuation
        self.continuation = nil
        lock.unlock()
        guard let continuation else { return }
        if exceeded {
            continuation.resume(throwing: PerchError("更新包大小异常。"))
        } else if let error {
            if let stored, case .failure(let failure) = stored {
                continuation.resume(throwing: failure)
            } else if (error as? URLError)?.code == .cancelled {
                continuation.resume(throwing: CancellationError())
            } else {
                continuation.resume(throwing: PerchError("下载更新失败：\(error.localizedDescription)"))
            }
        } else if let stored {
            continuation.resume(with: stored)
        } else {
            continuation.resume(throwing: PerchError("下载更新失败：缺少更新包。"))
        }
    }
}

enum UpdateInstaller {
    static let maxDownloadBytes = 64 * 1024 * 1024
    static let appName = "Perch.app"
    static let expectedBundleIdentifier = "dev.perch.menubar"

    static var helperScriptURL: URL? {
        Bundle.main.url(forResource: "update-helper", withExtension: "sh")
    }

    static func download(_ release: UpdateCheck.Release, session: URLSession = .shared,
                         progress: @escaping @Sendable (Double?) -> Void = { _ in }) async throws -> URL {
        let url = release.downloadURL
        let releaseRoot = UpdateCheck.repositoryURL.appendingPathComponent("releases/download")
        guard url.scheme == "https", url.host == UpdateCheck.repositoryURL.host,
              url.path.hasPrefix(releaseRoot.path + "/") else {
            throw PerchError("更新下载地址无效。")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        request.setValue("Perch/\(UpdateCheck.currentVersion)", forHTTPHeaderField: "User-Agent")
        let fm = FileManager.default
        let directory = fm.temporaryDirectory
            .appendingPathComponent("PerchUpdate-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
        } catch {
            throw PerchError("保存更新包失败：\(error.localizedDescription)")
        }
        let archive = directory.appendingPathComponent(UpdateCheck.assetName)
        let delegate = UpdateDownloadDelegate(archive: archive, maxBytes: Int64(maxDownloadBytes), progress: progress)
        let downloadSession = URLSession(configuration: session.configuration, delegate: delegate, delegateQueue: nil)
        defer { downloadSession.invalidateAndCancel() }
        do {
            return try await delegate.start(request: request, session: downloadSession)
        } catch {
            try? fm.removeItem(at: directory)
            throw error
        }
    }

    static func prepareInBackground(archive: URL, release: UpdateCheck.Release, targetApp: URL) async throws -> PreparedUpdate {
        let worker = Task.detached(priority: .utility) {
            try prepare(archive: archive, release: release, targetApp: targetApp)
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    static func prepare(archive: URL, release: UpdateCheck.Release, targetApp: URL) throws -> PreparedUpdate {
        try Task.checkCancellation()
        let fm = FileManager.default
        guard fm.fileExists(atPath: archive.path) else { throw PerchError("更新包不存在。") }
        let target = targetApp.standardizedFileURL
        let parent = target.deletingLastPathComponent()
        guard target.pathExtension == "app" else { throw PerchError("更新目标不是 Perch 应用。") }
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: parent.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw PerchError("更新目标目录不存在：\(parent.path)。")
        }
        guard fm.isWritableFile(atPath: parent.path) else {
            throw PerchError("没有写入 \(parent.path) 的权限，无法自动更新。")
        }
        let staging = parent.appendingPathComponent(".perch-update-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
        } catch {
            throw PerchError("无法创建更新暂存目录：\(error.localizedDescription)")
        }
        do {
            let extracted = staging.appendingPathComponent("extract", isDirectory: true)
            try fm.createDirectory(at: extracted, withIntermediateDirectories: false)
            try run("/usr/bin/ditto", ["-x", "-k", archive.path, extracted.path], errorPrefix: "解压更新包失败")
            let extractedApp = extracted.appendingPathComponent(appName, isDirectory: true)
            var directoryFlag: ObjCBool = false
            guard fm.fileExists(atPath: extractedApp.path, isDirectory: &directoryFlag),
                  directoryFlag.boolValue, !isSymlink(extractedApp) else {
                throw PerchError("更新包内缺少 \(appName)。")
            }
            try verify(app: extractedApp, expectedVersion: release.version)
            if fm.fileExists(atPath: target.path) {
                let requirement = try designatedRequirement(target)
                try run("/usr/bin/codesign",
                        ["--verify", "--all-architectures", "--strict", "-R", "=" + requirement, extractedApp.path],
                        errorPrefix: "更新包签名身份与已安装版本不匹配")
                try checkKeychainCompatibility(newApp: extractedApp, target: target)
            }
            try Task.checkCancellation()
            let stagedApp = staging.appendingPathComponent(appName, isDirectory: true)
            try fm.moveItem(at: extractedApp, to: stagedApp)
            try? fm.removeItem(at: extracted)
            return PreparedUpdate(release: release, stagingDirectory: staging, appURL: stagedApp,
                                  targetApp: target,
                                  backupApp: staging.appendingPathComponent("previous.app", isDirectory: true))
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    static func launchInstall(_ prepared: PreparedUpdate) throws {
        guard let helper = helperScriptURL else {
            throw PerchError("缺少更新辅助脚本，无法自动替换应用。")
        }
        let script = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerchUpdate-\(UUID().uuidString).sh")
        do {
            try Data(contentsOf: helper).write(to: script, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        } catch {
            try? FileManager.default.removeItem(at: script)
            throw PerchError("无法准备更新辅助脚本：\(error.localizedDescription)")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path,
                             String(ProcessInfo.processInfo.processIdentifier),
                             prepared.appURL.path,
                             prepared.targetApp.path,
                             prepared.backupApp.path,
                             prepared.stagingDirectory.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            try? FileManager.default.removeItem(at: script)
            throw PerchError("无法启动更新辅助进程：\(error.localizedDescription)")
        }
    }

    private static func verify(app: URL, expectedVersion: String) throws {
        let plistURL = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw PerchError("更新包缺少有效的 Info.plist。")
        }
        guard plist["CFBundleIdentifier"] as? String == expectedBundleIdentifier else {
            throw PerchError("更新包应用标识不匹配。")
        }
        guard plist["CFBundleExecutable"] as? String == "Perch" else {
            throw PerchError("更新包可执行文件名不匹配。")
        }
        guard plist["CFBundleShortVersionString"] as? String == expectedVersion else {
            throw PerchError("更新包版本与发布版本不一致（期望 \(expectedVersion)）。")
        }
        try run("/usr/bin/codesign",
                ["--verify", "--all-architectures", "--deep", "--strict", app.path],
                errorPrefix: "更新包签名校验失败")
    }

    private static func checkKeychainCompatibility(newApp: URL, target: URL) throws {
        let fm = FileManager.default
        for helper in ["PerchVault", "PerchAIKeys"] {
            let old = target.appendingPathComponent("Contents/MacOS/\(helper)")
            guard fm.fileExists(atPath: old.path) else { continue }
            let new = newApp.appendingPathComponent("Contents/MacOS/\(helper)")
            guard fm.fileExists(atPath: new.path) else {
                throw PerchError("新版本缺少 \(helper)，为保护钥匙串数据已中止自动更新；请手动下载安装。")
            }
            let oldIdentity = try signingIdentity(old)
            let newIdentity = try signingIdentity(new)
            guard oldIdentity == newIdentity else {
                throw PerchError("新版本的 \(helper) 与已安装版本不同，为保护钥匙串数据已中止自动更新；请手动下载安装。")
            }
        }
    }

    // Compare the code identity rather than raw bytes: codesign embeds the
    // signing time in each signature, so identical helpers rebuilt at different
    // times have different bytes but the same CDHash and certificate requirement.
    private static func signingIdentity(_ executable: URL) throws -> String {
        let details = try signingOutput(["-dvvv", executable.path])
        let cdhash = details.split(whereSeparator: \.isNewline)
            .first { $0.hasPrefix("CDHash=") }
            .map { String($0.dropFirst("CDHash=".count)) } ?? ""
        guard !cdhash.isEmpty else {
            throw PerchError("无法读取 \(executable.lastPathComponent) 的签名信息。")
        }
        return cdhash + "|" + (try designatedRequirement(executable))
    }

    private static func designatedRequirement(_ url: URL) throws -> String {
        let prefix = "designated => "
        let requirements = try signingOutput(["-d", "-r-", url.path])
        for line in requirements.split(whereSeparator: \.isNewline) {
            // codesign comments out implicit requirements, such as ad-hoc CDHashes.
            let entry = line.hasPrefix("# ") ? line.dropFirst(2) : line
            if entry.hasPrefix(prefix), entry.count > prefix.count {
                return String(entry.dropFirst(prefix.count))
            }
        }
        throw PerchError("无法读取 \(url.lastPathComponent) 的签名要求。")
    }

    private static func signingOutput(_ arguments: [String]) throws -> String {
        try run("/usr/bin/codesign", arguments, errorPrefix: "无法读取应用签名信息")
    }

    private static func isSymlink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? false
    }

    @discardableResult
    static func run(_ executable: String, _ arguments: [String], errorPrefix: String,
                    timeout: TimeInterval = 120) throws -> String {
        try Task.checkCancellation()
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("PerchUpdateOutput-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: directory) }
        let file = directory.appendingPathComponent("output")
        try Data().write(to: file, options: .withoutOverwriting)
        let writer = try FileHandle(forWritingTo: file)
        defer { try? writer.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        // The child can write diagnostic output while we wait for its exit.
        process.standardError = writer
        process.standardOutput = writer
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() }
        catch { throw PerchError("\(errorPrefix)：\(error.localizedDescription)") }
        let deadline = DispatchTime.now() + timeout
        while exited.wait(timeout: min(deadline, .now() + .milliseconds(50))) == .timedOut {
            if Task.isCancelled || DispatchTime.now() >= deadline {
                if process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                    _ = exited.wait(timeout: .now() + .seconds(1))
                }
                try Task.checkCancellation()
                throw PerchError("\(errorPrefix)：操作超时。")
            }
        }
        try Task.checkCancellation()
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        let output = String(decoding: try reader.read(upToCount: 64 * 1024) ?? Data(), as: UTF8.self)
        if process.terminationStatus != 0 {
            let firstLine = output.trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: "\n").first.map { String($0.prefix(500)) } ?? ""
            throw PerchError(firstLine.isEmpty
                ? "\(errorPrefix)（退出码 \(process.terminationStatus)）。"
                : "\(errorPrefix)：\(firstLine)")
        }
        return output
    }
}
