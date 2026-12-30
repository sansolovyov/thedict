import Foundation

public enum DownloadPhase: Equatable, Sendable {
    case downloading(receivedBytes: Int64, totalBytes: Int64)
    case extracting
    case importing

    public var progress: Double? {
        guard case .downloading(let received, let total) = self, total > 0 else {
            return nil
        }
        return min(1.0, max(0.0, Double(received) / Double(total)))
    }

    public var percent: Int? {
        guard let progress else { return nil }
        return Int((progress * 100.0).rounded())
    }

    public var statusText: String {
        switch self {
        case .downloading(let received, let total):
            if total > 0 {
                let pct = Int((min(1.0, max(0.0, Double(received) / Double(total))) * 100.0).rounded())
                let recvStr = CatalogDictionary.formatByteCount(received)
                let totalStr = CatalogDictionary.formatByteCount(total)
                return "Downloading (\(pct)% · \(recvStr) / \(totalStr))"
            } else if received > 0 {
                return "Downloading (\(CatalogDictionary.formatByteCount(received)))"
            } else {
                return "Downloading…"
            }
        case .extracting:
            return "Extracting…"
        case .importing:
            return "Importing…"
        }
    }
}

public struct ActiveDownload: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public var phase: DownloadPhase

    public init(id: String, title: String, phase: DownloadPhase) {
        self.id = id
        self.title = title
        self.phase = phase
    }
}

/// Downloads a remote dictionary file to a temporary directory with real byte-level
/// progress reporting and structured Swift Task cancellation.
public enum CatalogDownloader {
    private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private let sourceURL: URL
        private let expectedSizeBytes: Int64?
        private let onProgress: @Sendable (Int64, Int64) -> Void
        private var continuation: CheckedContinuation<URL, Error>?
        private var savedFileURL: URL?
        private var savedTempDir: URL?
        private var fileMoveError: Error?
        private var finished = false

        init(
            sourceURL: URL,
            expectedSizeBytes: Int64?,
            onProgress: @escaping @Sendable (Int64, Int64) -> Void
        ) {
            self.sourceURL = sourceURL
            self.expectedSizeBytes = expectedSizeBytes
            self.onProgress = onProgress
        }

        func attachContinuation(_ cont: CheckedContinuation<URL, Error>) {
            lock.lock()
            continuation = cont
            lock.unlock()
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64,
            totalBytesExpectedToWrite: Int64
        ) {
            let total: Int64
            if totalBytesExpectedToWrite > 0 {
                total = totalBytesExpectedToWrite
            } else if let expectedSizeBytes, expectedSizeBytes > 0 {
                total = expectedSizeBytes
            } else {
                total = 0
            }
            onProgress(totalBytesWritten, total)
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didFinishDownloadingTo location: URL
        ) {
            let fileName = Self.resolveFileName(
                response: downloadTask.response,
                sourceURL: sourceURL
            )
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("thedict-dl-\(UUID().uuidString)", isDirectory: true)
            let destURL = tempDir.appendingPathComponent(fileName)

            do {
                try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: destURL.path) {
                    try FileManager.default.removeItem(at: destURL)
                }
                try FileManager.default.moveItem(at: location, to: destURL)
                lock.lock()
                savedTempDir = tempDir
                savedFileURL = destURL
                lock.unlock()
            } catch {
                try? FileManager.default.removeItem(at: tempDir)
                lock.lock()
                fileMoveError = error
                lock.unlock()
            }
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            didCompleteWithError error: Error?
        ) {
            lock.lock()
            if finished {
                lock.unlock()
                return
            }
            finished = true
            let cont = continuation
            continuation = nil
            let fileURL = savedFileURL
            let tempDir = savedTempDir
            let moveErr = fileMoveError
            lock.unlock()

            session.finishTasksAndInvalidate()

            guard let cont else {
                if let tempDir {
                    try? FileManager.default.removeItem(at: tempDir)
                }
                return
            }

            if let error {
                if let tempDir {
                    try? FileManager.default.removeItem(at: tempDir)
                }
                if let urlErr = error as? URLError, urlErr.code == .cancelled {
                    cont.resume(throwing: CancellationError())
                } else {
                    cont.resume(throwing: error)
                }
                return
            }

            if let http = task.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                if let tempDir {
                    try? FileManager.default.removeItem(at: tempDir)
                }
                cont.resume(throwing: TheDictError("Download failed (HTTP \(http.statusCode))."))
                return
            }

            if let moveErr {
                if let tempDir {
                    try? FileManager.default.removeItem(at: tempDir)
                }
                cont.resume(throwing: moveErr)
                return
            }

            guard let fileURL else {
                cont.resume(throwing: TheDictError("Download completed without producing a file."))
                return
            }

            cont.resume(returning: fileURL)
        }

        private static func resolveFileName(response: URLResponse?, sourceURL: URL) -> String {
            if let suggested = response?.suggestedFilename,
               !suggested.isEmpty,
               suggested != "/",
               !suggested.contains("/") {
                return suggested
            }
            let last = sourceURL.lastPathComponent
            if !last.isEmpty && last != "/" {
                return last
            }
            return "dictionary.download"
        }
    }

    private final class TaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionDownloadTask?

        func set(_ task: URLSessionDownloadTask) {
            lock.lock()
            self.task = task
            lock.unlock()
        }

        func cancel() {
            lock.lock()
            let t = task
            lock.unlock()
            t?.cancel()
        }
    }

    /// Downloads `url` to a temporary directory and returns the downloaded file URL.
    /// Caller is responsible for deleting `downloadedURL.deletingLastPathComponent()` when done.
    public static func download(
        from url: URL,
        expectedSizeBytes: Int64? = nil,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> URL {
        let delegate = DownloadDelegate(
            sourceURL: url,
            expectedSizeBytes: expectedSizeBytes,
            onProgress: onProgress
        )
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60 * 30
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let taskBox = TaskBox()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                delegate.attachContinuation(cont)
                let task = session.downloadTask(with: url)
                taskBox.set(task)
                task.resume()
            }
        } onCancel: {
            taskBox.cancel()
        }
    }
}
