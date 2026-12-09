// URLSession on Linux lives in FoundationNetworking and has no streaming
// `bytes(for:)`. The web app's AI server runs there, so it gets one here:
// the response body streamed through a delegate, read the same way as on
// Apple platforms (byte by byte, or by line).
#if canImport(FoundationNetworking)
@_exported import FoundationNetworking
import Foundation
import Synchronization

extension URLSession {
    /// A response body as it arrives.
    public struct AsyncBytes: AsyncSequence, Sendable {
        public typealias Element = UInt8
        let chunks: AsyncThrowingStream<Data, any Error>

        public struct AsyncIterator: AsyncIteratorProtocol {
            var chunks: AsyncThrowingStream<Data, any Error>.AsyncIterator
            var buffer: [UInt8] = []
            var index = 0

            public mutating func next() async throws -> UInt8? {
                while index >= buffer.count {
                    guard let chunk = try await chunks.next() else { return nil }
                    buffer = [UInt8](chunk)
                    index = 0
                }
                defer { index += 1 }
                return buffer[index]
            }
        }

        public func makeAsyncIterator() -> AsyncIterator {
            AsyncIterator(chunks: chunks.makeAsyncIterator())
        }

        /// The body's lines, without their line endings. Empty lines are
        /// skipped, as on Apple platforms.
        public var lines: AsyncThrowingStream<String, any Error> {
            AsyncThrowingStream { continuation in
                let task = Task {
                    var line: [UInt8] = []
                    do {
                        for try await byte in self {
                            if byte == UInt8(ascii: "\n") {
                                if line.last == UInt8(ascii: "\r") { line.removeLast() }
                                if !line.isEmpty { continuation.yield(String(decoding: line, as: UTF8.self)) }
                                line.removeAll(keepingCapacity: true)
                            } else {
                                line.append(byte)
                            }
                        }
                        if !line.isEmpty { continuation.yield(String(decoding: line, as: UTF8.self)) }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
    }

    /// Starts `request` and returns once the response's headers are in; the
    /// body follows as `AsyncBytes`. Every stream shares one session that
    /// lives as long as the process: FoundationNetworking aborts the process
    /// when a session it was streaming through is torn down ("_MultiHandle
    /// deallocated with non-zero retain count"), so none ever is.
    public func bytes(for request: URLRequest) async throws -> (AsyncBytes, URLResponse) {
        let (chunks, body) = AsyncThrowingStream<Data, any Error>.makeStream()
        let stream = StreamingTask(body: body)
        let router = StreamingRouter.shared
        let response = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URLResponse, any Error>) in
            stream.waitForResponse(continuation)
            let task = StreamingRouter.session.dataTask(with: request)
            router.add(stream, for: task)
            body.onTermination = { _ in task.cancel() }
            task.resume()
        }
        return (AsyncBytes(chunks: chunks), response)
    }
}

/// The one streaming session and the delegate that hands each task's events
/// to its own stream.
private final class StreamingRouter: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = StreamingRouter()
    /// Static, so made once, safely, on first use.
    static let session = URLSession(configuration: .default, delegate: shared, delegateQueue: nil)
    private let streams = Mutex<[Int: StreamingTask]>([:])

    func add(_ stream: StreamingTask, for task: URLSessionTask) {
        streams.withLock { $0[task.taskIdentifier] = stream }
    }

    private func stream(for task: URLSessionTask) -> StreamingTask? {
        streams.withLock { $0[task.taskIdentifier] }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        completionHandler(.allow)
        stream(for: dataTask)?.received(response)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        stream(for: dataTask)?.received(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let stream = streams.withLock { $0.removeValue(forKey: task.taskIdentifier) }
        stream?.completed(error)
    }
}

private final class StreamingTask: @unchecked Sendable {
    private let body: AsyncThrowingStream<Data, any Error>.Continuation
    private let response = Mutex<CheckedContinuation<URLResponse, any Error>?>(nil)

    init(body: AsyncThrowingStream<Data, any Error>.Continuation) {
        self.body = body
    }

    func waitForResponse(_ continuation: CheckedContinuation<URLResponse, any Error>) {
        response.withLock { $0 = continuation }
    }

    func received(_ response: URLResponse) {
        self.response.withLock { $0.take() }?.resume(returning: response)
    }

    func received(_ data: Data) {
        body.yield(data)
    }

    func completed(_ error: (any Error)?) {
        // Network failures come as NSErrors; callers catch URLError.
        let failure = error.map { error -> any Error in
            let nsError = error as NSError
            guard nsError.domain == NSURLErrorDomain, let code = URLError.Code(rawValue: nsError.code) else { return error }
            return URLError(code, userInfo: nsError.userInfo)
        }
        if let waiting = response.withLock({ $0.take() }) {
            waiting.resume(throwing: failure ?? URLError(.badServerResponse))
        }
        if let failure { body.finish(throwing: failure) } else { body.finish() }
    }
}
#endif
