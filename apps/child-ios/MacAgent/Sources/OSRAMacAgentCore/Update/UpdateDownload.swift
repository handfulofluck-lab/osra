import CryptoKit
import Foundation

/// Fetches from one host and follows no redirect. A package goes straight into its file, and is hashed on the way.
enum UpdateDownload {
    static let mostSmall = 64 * 1024

    /// The manifest or its signature; nil for anything but a whole, small 200 answer. It stops at the first byte too many:
    /// the daemon must not fill its memory with what somebody else sends.
    static func small(_ url: URL, configuration: URLSessionConfiguration = UpdateDownload.configuration()) async -> Data? {
        await withCheckedContinuation { continuation in
            start(url, configuration, Reader { continuation.resume(returning: $0) })
        }
    }

    /// Nil when the file at `target` has exactly the size and hash of the manifest.
    static func package(_ manifest: UpdateManifest, to target: URL) async -> UpdateProblem? {
        guard let url = URL(string: manifest.url) else { return .badAddress }
        try? FileManager.default.removeItem(at: target)
        guard FileManager.default.createFile(atPath: target.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let file = try? FileHandle(forWritingTo: target) else { return .cutOff }
        defer { try? file.close() }
        return await withCheckedContinuation { continuation in
            let writer = Writer(file: file, manifest: manifest) { continuation.resume(returning: $0) }
            start(url, configuration(), writer)
        }
    }

    private static func start(_ url: URL, _ configuration: URLSessionConfiguration, _ delegate: URLSessionDataDelegate) {
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        session.dataTask(with: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)).resume()
        session.finishTasksAndInvalidate()
    }

    static func isWhole(_ file: URL, sha256: String) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        var hash = SHA256()
        while let piece = try? handle.read(upToCount: 1 << 20), !piece.isEmpty { hash.update(data: piece) }
        return Data(hash.finalize()).hex == sha256
    }

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60 * 60
        configuration.httpShouldSetCookies = false
        return configuration
    }

    /// URLSession calls it on one queue, so its state needs no lock; the same goes for `Writer`.
    private final class Reader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let done: (Data?) -> Void
        private var body: Data? = Data()

        init(done: @escaping (Data?) -> Void) { self.done = done }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            if (response as? HTTPURLResponse)?.statusCode != 200 { body = nil }
            completionHandler(body == nil ? .cancel : .allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard let size = body?.count else { return }
            guard size + data.count <= UpdateDownload.mostSmall else {
                body = nil
                return dataTask.cancel()
            }
            body?.append(data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            done(error == nil ? body : nil)
        }
    }

    private final class Writer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let file: FileHandle
        private let manifest: UpdateManifest
        private let done: (UpdateProblem?) -> Void
        private var digest = SHA256()
        private var size = 0
        private var problem: UpdateProblem?

        init(file: FileHandle, manifest: UpdateManifest, done: @escaping (UpdateProblem?) -> Void) {
            self.file = file
            self.manifest = manifest
            self.done = done
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            if (response as? HTTPURLResponse)?.statusCode != 200 { problem = .cutOff }
            completionHandler(problem == nil ? .allow : .cancel)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard problem == nil else { return }
            size += data.count
            if size > manifest.size {
                problem = .wrongFile
            } else if (try? file.write(contentsOf: data)) == nil {
                problem = .cutOff
            } else {
                digest.update(data: data)
            }
            if problem != nil { dataTask.cancel() }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if problem == nil, error != nil || size < manifest.size { problem = .cutOff }
            if problem == nil, Data(digest.finalize()).hex != manifest.sha256 { problem = .wrongFile }
            done(problem)
        }
    }
}
