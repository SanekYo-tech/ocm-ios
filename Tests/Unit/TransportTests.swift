import Foundation
import XCTest
@testable import OpenCodeMobile

/// The BoringSSL transport. Certificate verification is checked against the iOS
/// trust store, so two tests need the internet and are gated; the DNS test is not.
final class TransportTests: XCTestCase {

    private struct Response {
        let data: Data?
        let status: Int
        let headers: [String: String]?
        let error: NSError?
    }

    private func post(_ host: String, path: String = "/", bound: TimeInterval = 45) async throws -> Response {
        try await withinSync(bound, "POST https://\(host)\(path)") {
            var status: Int = 0
            var responseHeaders: NSDictionary?
            var error: NSError?
            let headers = ["Content-Type": "application/json", "Accept": "application/json"]
            let data = BoringHTTPPost(host, path, headers, Data(), nil, nil,
                                      &status, &responseHeaders, &error)
            return Response(data: data, status: status,
                            headers: responseHeaders as? [String: String], error: error)
        }
    }

    /// A host nobody can resolve fails before any socket is opened, with the DNS code
    /// and a description in the user's language.
    func testUnknownHostFailsWithTheDNSError() async throws {
        let response = try await post("ocm-tests.invalid")
        XCTAssertNil(response.data)
        XCTAssertEqual(response.status, 0)

        let error = try XCTUnwrap(response.error, "an unknown host must produce an error")
        XCTAssertEqual(error.domain, BoringHTTPErrorDomain, error.localizedDescription)
        XCTAssertEqual(error.code, BoringHTTPErrorCode.DNS.rawValue, error.localizedDescription)
        XCTAssertTrue(error.localizedDescription.contains("Не удалось определить адрес сервера"),
                      error.localizedDescription)
    }

    func testTrustedHostPassesCertificateVerification() async throws {
        try NetworkGate.require()
        // `POST /` is refused with 405 and no body at all: the transport must take that for
        // the complete response it is, not for one that was cut off.
        let root = try await post("opencode.ai", bound: 60)
        if let error = root.error {
            XCTFail("request failed: \(error.localizedDescription)")
            XCTAssertNotEqual(error.code, BoringHTTPErrorCode.certificate.rawValue,
                              "certificate verification rejected a valid host: \(error.localizedDescription)")
        } else {
            XCTAssertTrue((100...599).contains(root.status), "unexpected status \(root.status)")
        }
        // An API route answers with a status of its own; the response head must come through
        // parsed. Its content type is reported, not asserted: what the gateway returns to an
        // empty body is its business, and may change.
        let api = try await post("opencode.ai", path: "/zen/v1/chat/completions", bound: 60)
        if let error = api.error {
            XCTFail("request failed: \(error.localizedDescription)")
        } else {
            XCTAssertTrue((100...599).contains(api.status), "unexpected status \(api.status)")
            let headers = api.headers ?? [:]
            XCTAssertFalse(headers.isEmpty, "status \(api.status): the response head was not parsed")
            print("transport probe: /zen/v1/chat/completions -> HTTP \(api.status), content-type: \(headers["content-type"] ?? "(none)")")
        }
    }

    func testSelfSignedCertificateIsRejected() async throws {
        try NetworkGate.require()
        let response = try await post("self-signed.badssl.com")
        guard let error = response.error else {
            return XCTFail("a self-signed certificate must not be trusted; status \(response.status)")
        }
        XCTAssertEqual(error.domain, BoringHTTPErrorDomain, error.localizedDescription)
        switch BoringHTTPErrorCode(rawValue: error.code) {
        case .certificate:
            XCTAssertTrue(error.localizedDescription.contains("Не удалось проверить сертификат сервера"),
                          error.localizedDescription)
        case .DNS, .connect, .timeout:
            throw XCTSkip("badssl.com is unreachable from here: \(error.localizedDescription)")
        default:
            XCTFail("expected a certificate error, got \(error.localizedDescription)")
        }
    }
}
