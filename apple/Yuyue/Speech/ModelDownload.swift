import CryptoKit
import Foundation
import YuyueCore

/// 本机模型与字体的统一多源自动下载与断点续传。
///
/// 1. 自动选路：中国大陆地区 / 中国时区 / 简体中文环境优先走魔搭（ModelScope）国内 CDN，
///    超时或报错时自动无感回退 GitHub Releases；海外环境优先 GitHub Releases，失败回退魔搭。
/// 2. 断点续传：保留 `.part` 临时文件，重连或切源时自动带 `Range` 头续传；最终按 BLAKE3 强校验。
nonisolated enum ModelDownload {
    static let githubReleaseBase = "https://github.com/inokoru/yuyue/releases/download/models-1/"
    static let modelScopeRepo = "nowtin/yuyue-models"
    static let modelScopeBase = "https://modelscope.cn/models/\(modelScopeRepo)/resolve/master/"

    /// 判断当前设备是否大概率处于中国大陆网络环境。
    static var prefersChinaMirror: Bool {
        if Locale.current.region?.identifier.uppercased() == "CN" { return true }
        let tz = TimeZone.current.identifier
        if tz == "Asia/Shanghai" || tz == "Asia/Chongqing" || tz == "Asia/Harbin" || tz == "Asia/Urumqi" {
            return true
        }
        if let first = Locale.preferredLanguages.first,
           first.hasPrefix("zh-Hans") || first == "zh-CN" {
            return true
        }
        return false
    }

    /// 构造按优先级排列的候选下载地址列表（自动去重）。
    /// - Parameters:
    ///   - asset: `models-1` 里的文件名（如 `live-zipvoice-1.zip`），或字体的文件名。
    ///   - officialURL: 官方源完整地址；未传时默认拼 `githubReleaseBase + asset`。
    ///   - mirrorPath: 在镜像仓里的相对路径；未传时同 `asset`（字体传 `fonts/<file>`）。
    static func candidateURLs(
        for asset: String,
        officialURL: URL? = nil,
        mirrorPath: String? = nil
    ) -> [URL] {
        let rel = (mirrorPath ?? asset).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let official = officialURL ?? URL(string: githubReleaseBase + asset)
        let mirror = URL(string: modelScopeBase + rel)
        let raw = prefersChinaMirror ? [mirror, official] : [official, mirror]

        var result: [URL] = []
        for url in raw.compactMap({ $0 }) where !result.contains(url) {
            result.append(url)
        }
        return result
    }

    /// 为 Hugging Face 兜底链接在中国大陆网络下补充 `hf-mirror.com` 镜像（自动去重）。
    static func huggingFaceFallbackURLs(
        for hfURL: URL,
        preferChina: Bool = prefersChinaMirror
    ) -> [URL] {
        if preferChina,
           var comps = URLComponents(url: hfURL, resolvingAgainstBaseURL: false),
           comps.host?.lowercased() == "huggingface.co" {
            comps.host = "hf-mirror.com"
            if let mirror = comps.url, mirror != hfURL {
                return [mirror, hfURL]
            }
        }
        return [hfURL]
    }

    /// 支持多源回退、HTTP Range 断点续传与 BLAKE3 校验的文件下载。
    /// 下载中断或暂停时保留 `partFile`，下次重试直接从断点继续；仅在校验不匹配时清理重下。
    @concurrent
    static func downloadWithResume(
        urls: [URL],
        to partFile: URL,
        expectedBytes: Int64? = nil,
        expectedBlake3: String? = nil,
        sessionConfig: (@Sendable () -> URLSessionConfiguration)? = nil,
        progress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        guard !urls.isEmpty else { throw URLError(.badURL) }
        try FileManager.default.createDirectory(
            at: partFile.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        // 若本地已有完整且校验通过的 .part，直接复用（避免上次校验前被暂停白下）。
        if let existingSize = fileSize(partFile), existingSize > 0, let expected = expectedBytes, expected > 0 {
            let hasDigest = expectedBlake3?.isEmpty == false
            if existingSize >= expected {
                let valid = hasDigest
                    ? (try verifyDigest(of: partFile, blake3: expectedBlake3))
                    : (existingSize == expected)
                if valid {
                    progress(existingSize, existingSize)
                    return
                } else {
                    try? FileManager.default.removeItem(at: partFile)
                }
            }
        }

        var lastError: Error = URLError(.cannotLoadFromNetwork)
        for url in urls {
            try Task.checkCancellation()
            if url.isFileURL {
                try? FileManager.default.removeItem(at: partFile)
                try FileManager.default.copyItem(at: url, to: partFile)
                let size = fileSize(partFile) ?? expectedBytes ?? 1
                progress(size, size)
                return
            }

            let hadExistingPart = (fileSize(partFile) ?? 0) > 0
            do {
                try await streamOneSource(
                    url: url,
                    to: partFile,
                    expectedBytes: expectedBytes,
                    expectedBlake3: expectedBlake3,
                    sessionConfig: sessionConfig,
                    progress: progress
                )
                if try verifyFile(of: partFile, expectedBytes: expectedBytes, blake3: expectedBlake3) {
                    return
                }
                // 校验失败：先删掉损坏的 .part；若是续传拼接了损坏前缀，在同一源上从头重试一次。
                try? FileManager.default.removeItem(at: partFile)
                if hadExistingPart {
                    try Task.checkCancellation()
                    try await streamOneSource(
                        url: url,
                        to: partFile,
                        expectedBytes: expectedBytes,
                        expectedBlake3: expectedBlake3,
                        sessionConfig: sessionConfig,
                        progress: progress
                    )
                    if try verifyFile(of: partFile, expectedBytes: expectedBytes, blake3: expectedBlake3) {
                        return
                    }
                    try? FileManager.default.removeItem(at: partFile)
                }
                lastError = URLError(.cannotDecodeContentData)
            } catch is CancellationError {
                // 暂停或取消时保留 .part，方便下次断点续传。
                throw CancellationError()
            } catch {
                // 网络或 HTTP 错误：保留已下载的 .part，换下一个源继续 Range 续传。
                lastError = error
            }
        }
        throw lastError
    }

    private static func streamOneSource(
        url: URL,
        to partFile: URL,
        expectedBytes: Int64?,
        expectedBlake3: String?,
        sessionConfig: (@Sendable () -> URLSessionConfiguration)?,
        progress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        let offset = fileSize(partFile) ?? 0
        let outcome = try await runStreamingRequest(
            url: url,
            partFile: partFile,
            offset: offset,
            expectedBytes: expectedBytes,
            sessionConfig: sessionConfig,
            progress: progress
        )
        if outcome == .rangeNotSatisfiable {
            let hasDigest = expectedBlake3?.isEmpty == false
            let looksComplete = hasDigest
                ? (try verifyDigest(of: partFile, blake3: expectedBlake3))
                : (expectedBytes != nil && expectedBytes! > 0 && offset == expectedBytes!)
            if offset > 0 && looksComplete {
                progress(offset, offset)
                return
            }
            try? FileManager.default.removeItem(at: partFile)
            let retry = try await runStreamingRequest(
                url: url,
                partFile: partFile,
                offset: 0,
                expectedBytes: expectedBytes,
                sessionConfig: sessionConfig,
                progress: progress
            )
            if retry != .ok {
                throw URLError(.badServerResponse)
            }
        }
    }

    private enum StreamOutcome: Sendable {
        case ok
        case rangeNotSatisfiable
    }

    private static func runStreamingRequest(
        url: URL,
        partFile: URL,
        offset: Int64,
        expectedBytes: Int64?,
        sessionConfig: (@Sendable () -> URLSessionConfiguration)?,
        progress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> StreamOutcome {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        if offset > 0 {
            request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        }

        let config: URLSessionConfiguration
        if let sessionConfig {
            config = sessionConfig()
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 30
            cfg.timeoutIntervalForResource = 60 * 60
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            config = cfg
        }

        let state = Mutex<StreamTaskBox>(StreamTaskBox())

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let delegate = StreamingDelegate(
                    partFile: partFile,
                    initialOffset: offset,
                    expectedBytes: expectedBytes,
                    progress: progress,
                    continuation: continuation
                )
                let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
                let task = session.dataTask(with: request)
                let shouldCancel = state.withLock { box -> Bool in
                    box.session = session
                    box.task = task
                    return box.cancelled
                }
                if shouldCancel {
                    delegate.cancelImmediately()
                    task.cancel()
                    session.invalidateAndCancel()
                } else {
                    task.resume()
                    session.finishTasksAndInvalidate()
                }
            }
        } onCancel: {
            let pair = state.withLock { box -> (URLSessionDataTask?, URLSession?) in
                box.cancelled = true
                return (box.task, box.session)
            }
            pair.0?.cancel()
            pair.1?.invalidateAndCancel()
        }
    }

    private struct StreamTaskBox: @unchecked Sendable {
        var task: URLSessionDataTask?
        var session: URLSession?
        var cancelled = false
    }

    private final class StreamingDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let partFile: URL
        private let initialOffset: Int64
        private let expectedBytes: Int64?
        private let progress: @Sendable (Int64, Int64) -> Void

        private let lock = Mutex<DelegateState>(DelegateState())

        private struct DelegateState: @unchecked Sendable {
            var continuation: CheckedContinuation<StreamOutcome, Error>?
            var handle: FileHandle?
            var written: Int64 = 0
            var total: Int64 = 0
            var lastReported: Int64 = 0
            var lastReportTime: ContinuousClock.Instant?
            var outcome: StreamOutcome = .ok
            var failedError: Error?
        }

        init(
            partFile: URL,
            initialOffset: Int64,
            expectedBytes: Int64?,
            progress: @escaping @Sendable (Int64, Int64) -> Void,
            continuation: CheckedContinuation<StreamOutcome, Error>
        ) {
            self.partFile = partFile
            self.initialOffset = initialOffset
            self.expectedBytes = expectedBytes
            self.progress = progress
            self.lock.withLock { $0.continuation = continuation }
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            guard let http = response as? HTTPURLResponse else {
                fail(URLError(.badServerResponse))
                completionHandler(.cancel)
                return
            }

            if http.statusCode == 416 {
                lock.withLock { $0.outcome = .rangeNotSatisfiable }
                completionHandler(.cancel)
                return
            }

            guard http.statusCode == 200 || http.statusCode == 206 else {
                fail(URLError(.badServerResponse))
                completionHandler(.cancel)
                return
            }

            let isPartial = http.statusCode == 206
            let contentLength = http.expectedContentLength > 0 ? http.expectedContentLength : 0
            let totalBytes: Int64
            if isPartial {
                guard initialOffset > 0,
                      let parsed = ModelDownload.parseContentRange(http.value(forHTTPHeaderField: "Content-Range")),
                      parsed.start == initialOffset else {
                    fail(URLError(.badServerResponse))
                    completionHandler(.cancel)
                    return
                }
                if let parsedTotal = parsed.total {
                    totalBytes = parsedTotal
                } else if contentLength > 0 {
                    totalBytes = initialOffset + contentLength
                } else {
                    totalBytes = max(expectedBytes ?? 0, parsed.end + 1)
                }
            } else {
                totalBytes = contentLength > 0 ? contentLength : (expectedBytes ?? 0)
            }

            do {
                let path = partFile.path(percentEncoded: false)
                if isPartial {
                    guard FileManager.default.fileExists(atPath: path) else {
                        throw URLError(.badServerResponse)
                    }
                } else if !FileManager.default.fileExists(atPath: path) {
                    FileManager.default.createFile(atPath: path, contents: nil)
                }
                let handle = try FileHandle(forWritingTo: partFile)
                var transferred = false
                defer { if !transferred { try? handle.close() } }
                let startPos: Int64
                if isPartial {
                    let endOffset = try handle.seekToEnd()
                    guard endOffset == UInt64(initialOffset) else {
                        throw URLError(.badServerResponse)
                    }
                    startPos = initialOffset
                } else {
                    try handle.truncate(atOffset: 0)
                    startPos = 0
                }
                let now = ContinuousClock.now
                lock.withLock { st in
                    st.handle = handle
                    st.written = startPos
                    st.total = max(totalBytes, startPos)
                    st.lastReported = startPos
                    st.lastReportTime = startPos > 0 ? now : nil
                }
                transferred = true
                if startPos > 0 {
                    progress(startPos, max(totalBytes, startPos))
                }
                completionHandler(.allow)
            } catch {
                fail(error)
                completionHandler(.cancel)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let report: (Int64, Int64)? = lock.withLock { st in
                guard st.failedError == nil, let handle = st.handle else { return nil }
                do {
                    try handle.write(contentsOf: data)
                    st.written += Int64(data.count)
                    let total = max(st.total, st.written)
                    st.total = total
                    let now = ContinuousClock.now
                    let dueByTime = st.lastReportTime.map { now - $0 >= .milliseconds(100) } ?? true
                    let isDone = total > 0 && st.written >= total
                    if (dueByTime && st.written - st.lastReported >= 65_536) || isDone {
                        st.lastReported = st.written
                        st.lastReportTime = now
                        return (st.written, total)
                    }
                    return nil
                } catch {
                    st.failedError = error
                    return nil
                }
            }
            if let report {
                progress(report.0, report.1)
            }
            let hasError = lock.withLock { $0.failedError != nil }
            if hasError {
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let snapshot = lock.withLock { st -> (CheckedContinuation<StreamOutcome, Error>?, StreamOutcome, Error?, Int64, Int64) in
                try? st.handle?.close()
                st.handle = nil
                let cont = st.continuation
                st.continuation = nil
                return (cont, st.outcome, st.failedError, st.written, st.total)
            }
            guard let continuation = snapshot.0 else { return }
            if snapshot.1 == .rangeNotSatisfiable {
                continuation.resume(returning: .rangeNotSatisfiable)
                return
            }
            if let writeErr = snapshot.2 {
                continuation.resume(throwing: writeErr)
                return
            }
            if let error {
                if (error as? URLError)?.code == .cancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    continuation.resume(throwing: error)
                }
                return
            }
            if snapshot.3 > 0 {
                progress(snapshot.3, max(snapshot.4, snapshot.3))
            }
            continuation.resume(returning: .ok)
        }

        func cancelImmediately() {
            let continuation = lock.withLock { st -> CheckedContinuation<StreamOutcome, Error>? in
                try? st.handle?.close()
                st.handle = nil
                let cont = st.continuation
                st.continuation = nil
                return cont
            }
            continuation?.resume(throwing: CancellationError())
        }

        private func fail(_ error: Error) {
            lock.withLock { st in
                if st.failedError == nil { st.failedError = error }
            }
        }
    }

    struct ByteContentRange: Equatable, Sendable {
        let start: Int64
        let end: Int64
        let total: Int64?
    }

    /// Parses an HTTP `Content-Range` header of the form `bytes <start>-<end>/<total|*>`.
    static func parseContentRange(_ raw: String?) -> ByteContentRange? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 6, trimmed.prefix(5).lowercased() == "bytes" else { return nil }
        let restStart = trimmed.index(trimmed.startIndex, offsetBy: 5)
        guard trimmed[restStart].isWhitespace else { return nil }
        let rest = trimmed[restStart...].trimmingCharacters(in: .whitespaces)
        guard let slash = rest.firstIndex(of: "/"),
              let dash = rest[..<slash].firstIndex(of: "-") else { return nil }
        let startStr = rest[..<dash].trimmingCharacters(in: .whitespaces)
        let endStr = rest[rest.index(after: dash) ..< slash].trimmingCharacters(in: .whitespaces)
        let totalStr = rest[rest.index(after: slash)...].trimmingCharacters(in: .whitespaces)
        guard let start = Int64(startStr),
              let end = Int64(endStr),
              start >= 0,
              end >= start,
              end < Int64.max else { return nil }
        let total: Int64?
        if totalStr == "*" {
            total = nil
        } else if let parsedTotal = Int64(totalStr), parsedTotal > end {
            total = parsedTotal
        } else {
            return nil
        }
        return ByteContentRange(start: start, end: end, total: total)
    }

    static func fileSize(_ url: URL) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)),
              let size = attrs[.size] as? NSNumber else { return nil }
        return size.int64Value
    }

    static func verifyFile(of file: URL, expectedBytes: Int64?, blake3: String?) throws -> Bool {
        if let blake3, !blake3.isEmpty {
            return try verifyDigest(of: file, blake3: blake3)
        }
        guard let size = fileSize(file), size > 0 else { return false }
        if let expectedBytes, expectedBytes > 0 {
            return size == expectedBytes
        }
        return true
    }

    static func verifyDigest(of file: URL, blake3: String?) throws -> Bool {
        guard let expected = blake3, !expected.isEmpty else { return true }
        if expected.lowercased().hasPrefix("sha256:") {
            let wantHex = String(expected.dropFirst("sha256:".count))
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var hasher = SHA256()
            while true {
                let chunk = try handle.read(upToCount: 1_048_576) ?? Data()
                if chunk.isEmpty { break }
                hasher.update(data: chunk)
            }
            let actual = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            return actual.caseInsensitiveCompare(wantHex) == .orderedSame
        }
        let actual = try fileDigest(path: file.path(percentEncoded: false))
        return actual.caseInsensitiveCompare(expected) == .orderedSame
    }

    /// 合并高频后台下载进度回调，确保同一时刻最多只有一个 `@MainActor` 更新排队，
    /// 避免高速宽带下密集刷新把主线程事件循环堵死。
    final class ProgressRelay: @unchecked Sendable {
        private struct State {
            var latest: Double = -1
            var delivered: Double = -1
            var scheduled = false
        }

        private let state = Mutex(State())
        private let minStep: Double
        private let deliver: @MainActor @Sendable (Double) -> Void

        init(minStep: Double = 0.005, deliver: @escaping @MainActor @Sendable (Double) -> Void) {
            self.minStep = minStep
            self.deliver = deliver
        }

        func send(_ raw: Double) {
            let value = min(1, max(0, raw))
            let shouldSchedule = state.withLock { st -> Bool in
                st.latest = value
                guard !st.scheduled else { return false }
                if st.delivered >= 0, value < 1, abs(value - st.delivered) < minStep {
                    return false
                }
                st.scheduled = true
                return true
            }
            guard shouldSchedule else { return }
            Task { @MainActor in
                while true {
                    let next = self.state.withLock { st -> Double? in
                        let v = st.latest
                        if st.delivered >= 0, v < 1, abs(v - st.delivered) < self.minStep {
                            st.scheduled = false
                            return nil
                        }
                        st.delivered = v
                        return v
                    }
                    guard let next else { break }
                    self.deliver(next)
                    let more = self.state.withLock { st -> Bool in
                        if st.latest != st.delivered,
                           st.latest >= 1 || abs(st.latest - st.delivered) >= self.minStep {
                            return true
                        }
                        st.scheduled = false
                        return false
                    }
                    if !more { break }
                    await Task.yield()
                }
            }
        }
    }
}
