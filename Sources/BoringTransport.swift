import Foundation

struct BoringHTTPResult {
    let status: Int
    let body: Data
    /// Response headers with lower-cased names.
    let headers: [String: String]
}

/// Lets the non-`Sendable` cancellation object reach the `@Sendable`
/// cancellation handler; `-cancel` only calls `shutdown` on the socket.
private struct SendableBox<T>: @unchecked Sendable {
    let value: T
}

/// One blocking BoringSSL request on its own thread. A target-action thread keeps
/// the non-`Sendable` inputs (the cancellation object and the chunk callback)
/// out of `@Sendable` closure checking.
private final class BoringRequest: NSObject {
    private let host: String
    private let path: String
    private let headers: [String: String]
    private let body: Data
    private let cancellation: BoringHTTPCancellation
    private let onChunk: ((Data) -> Void)?
    private let continuation: CheckedContinuation<BoringHTTPResult, Error>

    init(host: String,
         path: String,
         headers: [String: String],
         body: Data,
         cancellation: BoringHTTPCancellation,
         onChunk: ((Data) -> Void)?,
         continuation: CheckedContinuation<BoringHTTPResult, Error>) {
        self.host = host
        self.path = path
        self.headers = headers
        self.body = body
        self.cancellation = cancellation
        self.onChunk = onChunk
        self.continuation = continuation
    }

    func start() {
        let thread = Thread(target: self, selector: #selector(run), object: nil)
        thread.name = "app.opencodemob.boring-http"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    @objc private func run() {
        var status: Int = 0
        var responseHeaders: NSDictionary?
        var error: NSError?
        // C functions are imported into Swift without argument labels.
        let data = BoringHTTPPost(host, path, headers, body,
                                  cancellation, onChunk,
                                  &status, &responseHeaders, &error)
        if let error {
            continuation.resume(throwing: error)
            return
        }
        continuation.resume(returning: BoringHTTPResult(
            status: status,
            body: data ?? Data(),
            headers: BoringTransport.lowercased(responseHeaders)))
    }
}

enum BoringTransport {
    /// True when `error` is the transport's own "request cancelled" failure.
    static func isCancellation(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.domain == BoringHTTPErrorDomain && ns.code == BoringHTTPErrorCode.cancelled.rawValue
    }

    /// Runs the blocking BoringSSL request on a dedicated thread. Throws the
    /// transport's `NSError` (Russian description, `BoringHTTPErrorDomain`)
    /// instead of returning nil, so nothing is silently swallowed.
    /// `onChunk` receives de-chunked body bytes on the request thread while
    /// a 2xx response is still arriving; the full body is in the result too.
    /// Cancelling the surrounding Task shuts the socket down.
    static func post(host: String,
                     path: String,
                     headers: [String: String],
                     body: Data,
                     onChunk: ((Data) -> Void)? = nil) async throws -> BoringHTTPResult {
        let cancellation = BoringHTTPCancellation()
        let cancelBox = SendableBox(value: cancellation)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<BoringHTTPResult, Error>) in
                BoringRequest(host: host, path: path, headers: headers, body: body,
                              cancellation: cancellation, onChunk: onChunk,
                              continuation: continuation).start()
            }
        } onCancel: {
            cancelBox.value.cancel()
        }
    }

    fileprivate static func lowercased(_ headers: NSDictionary?) -> [String: String] {
        var out: [String: String] = [:]
        guard let headers else { return out }
        for (key, value) in headers {
            if let name = key as? String, let text = value as? String { out[name.lowercased()] = text }
        }
        return out
    }
}
