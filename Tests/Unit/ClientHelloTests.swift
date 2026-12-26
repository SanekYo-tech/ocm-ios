import Darwin
import Foundation
import XCTest
@testable import OpenCodeMobile

/// The TLS handshake the transport offers, held against the one the official client's runtime
/// sends (read off the wire from OpenCode 2.6.7 on 2026-12-26). The free gateway tells clients
/// apart by it: the official request, byte for byte, is answered over that handshake and
/// refused over any other.
final class ClientHelloTests: XCTestCase {

    // MARK: reference

    /// The cipher suites of the reference ClientHello, in its order.
    private static let ciphers: [UInt16] = [
        0x1301, 0x1302, 0x1303, 0xc02b, 0xc02f, 0xc02c, 0xc030, 0xcca9, 0xcca8,
        0xc009, 0xc013, 0xc00a, 0xc014, 0x009c, 0x009d, 0x002f, 0x0035
    ]
    /// Its extensions without a server name (the reference was read against an address); a
    /// host name adds `server_name` in front.
    private static let extensions: [UInt16] = [
        0x0017, 0xff01, 0x000a, 0x000b, 0x0023, 0x0010, 0x0005, 0x000d, 0x0012, 0x0033, 0x002d, 0x002b
    ]
    private static let groups: [UInt16] = [0x11ec, 0x001d, 0x0017, 0x0018]
    /// X25519MLKEM768 (1 216 bytes) and x25519 (32 bytes).
    private static let keyShares: [(group: UInt16, length: Int)] = [(0x11ec, 1216), (0x001d, 32)]
    private static let signatureAlgorithms: [UInt16] = [
        0x0403, 0x0804, 0x0401, 0x0503, 0x0805, 0x0501, 0x0806, 0x0601, 0x0807, 0x0603, 0x0201
    ]
    private static let versions: [UInt16] = [0x0304, 0x0303]

    // MARK: a listener that only listens

    /// Accepts one connection on 127.0.0.1, keeps what the client sends until its first TLS
    /// record is complete, and closes.
    private final class OneShotListener: @unchecked Sendable {
        private let server: Int32
        let port: UInt16

        init() throws {
            // Locals only: a closure that names a property would capture `self` before
            // every property is set.
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { throw NSError(domain: NSURLErrorDomain, code: Int(errno)) }
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) }
            }
            guard bound == 0, listen(fd, 1) == 0 else {
                close(fd)
                throw NSError(domain: NSURLErrorDomain, code: Int(errno))
            }
            var name = sockaddr_in()
            var length = size
            let named = withUnsafeMutablePointer(to: &name) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
            }
            guard named == 0 else {
                close(fd)
                throw NSError(domain: NSURLErrorDomain, code: Int(errno))
            }
            server = fd
            port = UInt16(bigEndian: name.sin_port)
        }

        /// The first record the client sends, or whatever arrived before it went away.
        func firstRecord() -> Data {
            let client = Darwin.accept(server, nil, nil)
            guard client >= 0 else {
                close(server)
                return Data()
            }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 8192)
            while data.count < 16_384 {
                let count = recv(client, &buffer, buffer.count, 0)
                if count <= 0 { break }
                data.append(buffer, count: count)
                // A TLS record: type, version, two bytes of length.
                if data.count >= 5 {
                    let length = Int(data[3]) << 8 | Int(data[4])
                    if data.count >= 5 + length { break }
                }
            }
            close(client)
            close(server)
            return data
        }
    }

    private final class DataBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _data: Data?
        var data: Data? {
            get { lock.lock(); defer { lock.unlock() }; return _data }
            set { lock.lock(); _data = newValue; lock.unlock() }
        }
    }

    // MARK: reading a ClientHello

    private struct Hello {
        let bytes: [UInt8]
        let extensions: [(type: UInt16, body: ArraySlice<UInt8>)]

        init(_ bytes: [UInt8]) throws {
            self.bytes = bytes
            XCTAssertEqual(bytes[0], 0x16, "not a handshake record")
            XCTAssertEqual([bytes[1], bytes[2]], [0x03, 0x01], "record version")
            XCTAssertEqual(5 + (Int(bytes[3]) << 8 | Int(bytes[4])), bytes.count, "more than one record, or a cut one")
            XCTAssertEqual(bytes[5], 0x01, "not a ClientHello")
            XCTAssertEqual([bytes[9], bytes[10]], [0x03, 0x03], "legacy version")
            let sessionLength = Int(bytes[43])
            var cursor = 44 + sessionLength
            let cipherLength = Int(bytes[cursor]) << 8 | Int(bytes[cursor + 1])
            cipherStart = cursor + 2
            cipherEnd = cipherStart + cipherLength
            cursor = cipherEnd
            let compressionLength = Int(bytes[cursor])
            compression = Array(bytes[(cursor + 1)..<(cursor + 1 + compressionLength)])
            cursor += 1 + compressionLength
            let extensionsLength = Int(bytes[cursor]) << 8 | Int(bytes[cursor + 1])
            let end = cursor + 2 + extensionsLength
            XCTAssertEqual(end, bytes.count, "extensions do not end with the record")
            var list: [(type: UInt16, body: ArraySlice<UInt8>)] = []
            cursor += 2
            while cursor < end {
                let type = UInt16(bytes[cursor]) << 8 | UInt16(bytes[cursor + 1])
                let length = Int(bytes[cursor + 2]) << 8 | Int(bytes[cursor + 3])
                list.append((type, bytes[(cursor + 4)..<(cursor + 4 + length)]))
                cursor += 4 + length
            }
            XCTAssertEqual(cursor, end, "an extension runs past the end")
            extensions = list
        }

        let cipherStart: Int
        let cipherEnd: Int
        let compression: [UInt8]

        var ciphers: [UInt16] {
            stride(from: cipherStart, to: cipherEnd, by: 2).map { UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1]) }
        }
        var sessionIDLength: Int { Int(bytes[43]) }

        func words(_ body: ArraySlice<UInt8>) -> [UInt16] {
            var out: [UInt16] = []
            var index = body.startIndex + 2
            while index + 1 < body.endIndex {
                out.append(UInt16(body[index]) << 8 | UInt16(body[index + 1]))
                index += 2
            }
            return out
        }
        func body(_ type: UInt16) -> ArraySlice<UInt8>? {
            extensions.first { $0.type == type }?.body
        }
    }

    // MARK: tests

    /// Opens the transport's handshake to a listener that only listens.
    private func hello(host: String) async throws -> [UInt8] {
        let listener = try OneShotListener()
        let box = DataBox()
        DispatchQueue.global(qos: .userInitiated).async { box.data = listener.firstRecord() }
        var status: Int = 0
        var responseHeaders: NSDictionary?
        var transportError: NSError?
        // The listener closes without answering: the handshake fails, which is the point.
        _ = try await withinSync(30, "handshake to the listener") {
            BoringHTTPPostToPort(listener.port, host, "/", [:], Data(), nil, nil, &status, &responseHeaders, &transportError)
        }
        try await waitUntil(timeout: 20, "the listener saw the ClientHello") { box.data?.isEmpty == false }
        let data = try XCTUnwrap(box.data, "nothing reached the listener; transport error: \(transportError?.localizedDescription ?? "none")")
        NSLog("[tls test] hello to %@: %d bytes; transport error afterwards: %@", host, data.count,
              transportError?.localizedDescription ?? "none")
        return [UInt8](data)
    }

    func testTheHandshakeIsTheOfficialClients() async throws {
        let hello = try Hello(try await hello(host: "localhost"))
        XCTAssertEqual(hello.sessionIDLength, 32, "the TLS 1.3 compatibility session ID")
        XCTAssertEqual(hello.ciphers, Self.ciphers)
        XCTAssertEqual(hello.compression, [0])
        XCTAssertEqual(hello.extensions.map { $0.type }, [0x0000] + Self.extensions)
        XCTAssertTrue(String(decoding: hello.body(0x0000) ?? [], as: UTF8.self).contains("localhost"), "server name")

        XCTAssertEqual(hello.words(hello.body(0x000a) ?? []), Self.groups, "supported groups")
        XCTAssertEqual(Array(hello.body(0x000b) ?? []), [1, 0], "ec point formats: uncompressed only")
        XCTAssertEqual(Array(hello.body(0x0010) ?? []).dropFirst(2), [8] + Array("http/1.1".utf8), "ALPN: HTTP/1.1 alone")
        XCTAssertEqual(Array(hello.body(0x0005) ?? []), [1, 0, 0, 0, 0], "OCSP status request")
        XCTAssertEqual(hello.words(hello.body(0x000d) ?? []), Self.signatureAlgorithms, "signature algorithms")
        XCTAssertEqual(hello.body(0x0012)?.count, 0, "signed certificate timestamps")
        XCTAssertEqual(Array(hello.body(0x0017) ?? []), [], "extended master secret")
        XCTAssertEqual(Array(hello.body(0x0023) ?? []), [], "session ticket")
        XCTAssertEqual(Array(hello.body(0xff01) ?? []), [0], "renegotiation info: an empty renegotiated_connection")
        XCTAssertEqual(Array(hello.body(0x002d) ?? []), [1, 1], "psk_key_exchange_modes: one mode, psk_dhe_ke")
        XCTAssertEqual(Array(hello.body(0x002b) ?? []), [UInt8(Self.versions.count * 2)] + Self.versions.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xff)] }, "TLS 1.3, then 1.2")

        // Key shares: one post-quantum hybrid, then x25519.
        let shares = hello.body(0x0033) ?? []
        XCTAssertGreaterThan(shares.count, 2)
        var cursor = shares.startIndex + 2
        var found: [(group: UInt16, length: Int)] = []
        while cursor + 3 < shares.endIndex {
            let group = UInt16(shares[cursor]) << 8 | UInt16(shares[cursor + 1])
            let length = Int(shares[cursor + 2]) << 8 | Int(shares[cursor + 3])
            found.append((group, length))
            cursor += 4 + length
        }
        XCTAssertEqual(cursor, shares.endIndex, "key shares do not end with the extension")
        XCTAssertEqual(found.map { $0.group }, Self.keyShares.map { $0.group }, "key share groups")
        XCTAssertEqual(found.map { $0.length }, Self.keyShares.map { $0.length }, "key share lengths")

        // The reference ClientHello is 1 482 bytes against an address; a host name adds its extension.
        XCTAssertEqual(hello.bytes.count - (hello.body(0x0000)?.count ?? 0) - (hello.body(0x0000) == nil ? 0 : 4), 1482)
    }

    /// Against an address no server name is sent: the reference ClientHello, exactly.
    func testNoServerNameForAnAddress() async throws {
        let hello = try Hello(try await hello(host: "127.0.0.1"))
        XCTAssertEqual(hello.extensions.map { $0.type }, Self.extensions)
        XCTAssertEqual(hello.bytes.count, 1482)
    }
}
