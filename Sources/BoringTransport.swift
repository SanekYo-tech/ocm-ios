import Foundation

struct BoringHTTPResult {
    let status: Int
    let body: Data
    /// Response headers with lower-cased names.
    let headers: [String: String]
}

enum BoringTransport {
    /// True when `error` is the transport's own "request cancelled" failure.
    static func isCancellation(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.domain == BoringHTTPErrorDomain && ns.code == BoringHTTPErrorCode.cancelled.rawValue
    }

    /// Runs the blocking BoringSSL request off the main actor. Throws the
    /// transport's `NSError` (Russian description, `BoringHTTPErrorDomain`)
    /// instead of returning nil, so nothing is silently swallowed.
    /// `onChunk` receives de-chunked body bytes on the transport's thread while
    /// a 2xx response is still arriving; the full body is in the result too.
    /// Cancelling the surrounding Task shuts the socket down.
    static func post(host: String,
                     path: String,
                     headers: [String: String],
                     body: Data,
                     onChunk: ((Data) -> Void)? = nil) async throws -> BoringHTTPResult {
        let cancellation = BoringHTTPCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<BoringHTTPResult, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    var status: Int = 0
                    var responseHeaders: NSDictionary?
                    var error: NSError?
                    let data = BoringHTTPPost(host, path: path, headers: headers, body: body,
                                              cancellation: cancellation, onChunk: onChunk,
                                              status: &status, responseHeaders: &responseHeaders, error: &error)
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }
                    continuation.resume(returning: BoringHTTPResult(
                        status: status,
                        body: data ?? Data(),
                        headers: lowercased(responseHeaders)))
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    private static func lowercased(_ headers: NSDictionary?) -> [String: String] {
        var out: [String: String] = [:]
        guard let headers else { return out }
        for (key, value) in headers {
            if let name = key as? String, let text = value as? String { out[name.lowercased()] = text }
        }
        return out
    }
}
