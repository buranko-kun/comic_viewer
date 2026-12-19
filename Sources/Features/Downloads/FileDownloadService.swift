import Foundation

protocol FileTransferring: Sendable {
    func perform(from url: URL, title: String, destinationFolder: URL, referrer: URL?,
                 onProgress: @escaping @Sendable (Double?) -> Void) async throws -> URL
}

/// Keep file staging and archive validation off the UI actor. Network waits can overlap,
/// but selecting a unique filename and publishing it run together on this actor.
actor FileDownloadService: FileTransferring {
    /// Validate file signatures, including small archives, before moving anything into the library.
    @discardableResult
    func perform(from url: URL, title: String,
                                destinationFolder: URL, referrer: URL?,
                                onProgress: @escaping @Sendable (Double?) -> Void) async throws -> URL {
        try Task.checkCancellation()
        let fm = FileManager.default

        let tempURL: URL
        if url.isFileURL {
            tempURL = try TemporaryWorkStore.shared.makeURL(beside: destinationFolder, extension: "part")
            do { try fm.copyItem(at: url, to: tempURL) }
            catch {
                try? fm.removeItem(at: tempURL)
                TemporaryWorkStore.shared.release(tempURL)
                throw error
            }
        }
        else {
            var request = URLRequest(url: url)
            request.timeoutInterval = 60
            if let referrer, ["http", "https"].contains(referrer.scheme ?? "") {
                // Do not leak signed source queries to a mirror or downgrade HTTPS referrers.
                if !(referrer.scheme == "https" && url.scheme == "http") {
                    var safe = URLComponents(url: referrer, resolvingAgainstBaseURL: false)
                    safe?.query = nil; safe?.fragment = nil; safe?.user = nil; safe?.password = nil
                    if referrer.host != url.host { safe?.path = "/" }
                    request.setValue(safe?.url?.absoluteString, forHTTPHeaderField: "Referer")
                }
            }
            tempURL = try await transfer(request, destinationFolder: destinationFolder, onProgress: onProgress)
        }
        defer {
            try? fm.removeItem(at: tempURL)
            TemporaryWorkStore.shared.release(tempURL)
        }
        try Task.checkCancellation()
        let handle = try FileHandle(forReadingFrom: tempURL)
        defer { try? handle.close() }
        let prefix = try handle.read(upToCount: 512) ?? Data()
        let detected = try DownloadValidationError.archiveExtension(prefix)
        if detected != "pdf" {
            let valid = await Task.detached(priority: .utility) {
                ArchiveExtractor.isReadableComicArchive(tempURL)
            }.value
            guard valid else { throw DownloadValidationError.invalidFile }
        }
        try Task.checkCancellation()
        let dest = destinationURL(title: title, ext: detected, folder: destinationFolder)
        // Staging lives beside the destination: the final rename cannot leave a half-copied book.
        try fm.moveItem(at: tempURL, to: dest)

        return await Task.detached(priority: .utility) {
            // If the downloaded archive is a bundle of nested comics (no page images at the top level),
            // auto-extract it into a folder so those comics are browsable, then drop the wrapper.
            if ArchiveExtractor.isArchive(dest), !ArchiveExtractor.hasImageEntries(dest),
               let folder = ArchiveExtractor.extractInto(dest, preferred: dest.deletingPathExtension()) {
                try? fm.removeItem(at: dest)
                return folder
            }
            // Normalise a RAR-backed comic to ZIP (in place) so it streams page-by-page for fast opens.
            // Best-effort and lossless; on failure the original is kept and still opens via full extract.
            if ArchiveExtractor.isArchive(dest), ArchiveExtractor.hasImageEntries(dest) {
                ArchiveExtractor.normalizeToZip(dest)
            }
            return dest
        }.value
    }

    private func transfer(_ request: URLRequest, destinationFolder: URL,
                                 onProgress: @escaping @Sendable (Double?) -> Void) async throws -> URL {
        for attempt in 0..<3 {
            do {
                let delegate = try ProgressDelegate(destinationFolder: destinationFolder, onProgress: onProgress)
                let configuration = URLSessionConfiguration.default
                configuration.urlCache = nil
                configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
                let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
                defer { session.finishTasksAndInvalidate() }
                let (url, response) = try await delegate.download(request, using: session)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    try? FileManager.default.removeItem(at: url)
                    TemporaryWorkStore.shared.release(url)
                    throw DownloadValidationError.http(http.statusCode)
                }
                return url
            } catch {
                try Task.checkCancellation()
                let retryable: Bool
                if let error = error as? DownloadValidationError { retryable = error.retryable }
                else if let error = error as? URLError { retryable = [.timedOut, .networkConnectionLost, .cannotConnectToHost].contains(error.code) }
                else { retryable = false }
                guard retryable, attempt < 2 else { throw error }
                try await Task.sleep(for: .seconds(attempt + 1))
            }
        }
        throw DownloadValidationError.invalidFile
    }

    /// A unique, filesystem-safe destination inside the selected folder.
    private func destinationURL(title: String, ext: String, folder: URL) -> URL {
        let base = sanitize(title)
        let fm = FileManager.default
        var candidate = folder.appendingPathComponent("\(base).\(ext)")
        var n = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base) (\(n)).\(ext)")
            n += 1
        }
        return candidate
    }

    private func sanitize(_ name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>"))
            .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "comic" : cleaned
    }
}

/// Reports progress without rejecting valid small comics.
private final class ProgressDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let onProgress: @Sendable (Double?) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var task: URLSessionDataTask?
    private var finished = false
    private let stagedURL: URL
    private var handle: FileHandle?
    private var response: URLResponse?
    private var received: Int64 = 0
    init(destinationFolder: URL, onProgress: @escaping @Sendable (Double?) -> Void) throws {
        self.onProgress = onProgress
        stagedURL = try TemporaryWorkStore.shared.makeURL(beside: destinationFolder, extension: "part")
        guard FileManager.default.createFile(atPath: stagedURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            TemporaryWorkStore.shared.release(stagedURL)
            throw CocoaError(.fileWriteUnknown)
        }
        do { handle = try FileHandle(forWritingTo: stagedURL) }
        catch {
            try? FileManager.default.removeItem(at: stagedURL)
            TemporaryWorkStore.shared.release(stagedURL)
            throw error
        }
    }

    func download(_ request: URLRequest, using session: URLSession) async throws -> (URL, URLResponse) {
        // The async convenience API takes over download delegate callbacks. Use a
        // delegate-backed task so didWriteData is delivered throughout the transfer.
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if finished {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                } else {
                    self.continuation = continuation
                    let task = session.dataTask(with: request)
                    self.task = task
                    task.resume()
                    lock.unlock()
                }
            }
        } onCancel: {
            self.finish(.failure(CancellationError()), cancelTransport: true)
        }
    }

    private func finish(_ result: Result<(URL, URLResponse), Error>, cancelTransport: Bool = false) {
        lock.lock()
        // Only one callback owns the continuation and staged file. A late cancellation
        // must not delete a file already handed off for validation.
        guard !finished else { lock.unlock(); return }
        finished = true
        let taskToCancel = cancelTransport ? task : nil
        let continuation = self.continuation
        self.continuation = nil
        self.task = nil
        try? handle?.close()
        handle = nil
        lock.unlock()
        taskToCancel?.cancel()
        if case .failure = result {
            try? FileManager.default.removeItem(at: stagedURL)
            TemporaryWorkStore.shared.release(stagedURL)
        }
        continuation?.resume(with: result)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finish(.failure(DownloadValidationError.http(http.statusCode)))
            completionHandler(.cancel)
            return
        }
        self.response = response
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard let handle else { lock.unlock(); return }
        do {
            try handle.write(contentsOf: data)
            received += Int64(data.count)
            let length = response?.expectedContentLength ?? -1
            let fraction = length > 0 ? min(1, Double(received) / Double(length)) : nil
            lock.unlock()
            onProgress(fraction)
        } catch {
            lock.unlock()
            dataTask.cancel()
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) }
        else if let response { finish(.success((stagedURL, response))) }
        else { finish(.failure(URLError(.badServerResponse))) }
    }
}

enum DownloadValidationError: LocalizedError {
    case http(Int), webpage, invalidFile
    var needsBrowser: Bool {
        switch self { case .webpage, .http(401), .http(403): return true; default: return false }
    }
    var retryable: Bool {
        if case .http(let status) = self { return (500...599).contains(status) }
        return false
    }
    var errorDescription: String? {
        switch self {
        case .http(401): return "The download requires login. Open the source in your browser."
        case .http(403): return "The host blocked this download. Open the source in your browser."
        case .http(429): return "The download host is rate limiting requests. Wait before retrying."
        case .http(let code): return "The download host returned HTTP \(code)."
        case .webpage: return "The mirror returned a webpage instead of a comic archive. Open it in your browser."
        case .invalidFile: return "The download is damaged or isn't a readable comic archive or PDF. Try another mirror."
        }
    }
    static func archiveExtension(_ prefix: Data) throws -> String {
        let bytes = Array(prefix)
        if bytes.count >= 22, bytes.starts(with: [0x50, 0x4b, 0x03, 0x04]) || bytes.starts(with: [0x50, 0x4b, 0x05, 0x06]) { return "cbz" }
        if bytes.count >= 14, bytes.starts(with: [0x52, 0x61, 0x72, 0x21, 0x1a, 0x07]) { return "cbr" }
        if bytes.count >= 32, bytes.starts(with: [0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c]) { return "7z" }
        if bytes.count >= 8, bytes.starts(with: Array("%PDF-".utf8)) { return "pdf" }
        let text = String(decoding: prefix, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.hasPrefix("<!doctype html") || text.hasPrefix("<html") || text.contains("<head") { throw Self.webpage }
        throw Self.invalidFile
    }
}
