#import "BoringHTTP.h"
#import "AppLogShim.h"

#define BORINGSSL_PREFIX OCMBoring
#include <openssl/ssl.h>
#include <openssl/err.h>
#include <arpa/inet.h>
#include <netdb.h>
#include <fcntl.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>
#include <errno.h>
#include <string.h>
#include <limits.h>
#import <Security/Security.h>
#import <os/lock.h>

NSString *const BoringHTTPErrorDomain = @"BoringHTTP";
NSString *const BoringHTTPReasonKey = @"reason";

/// Seconds without incoming bytes before the blocking socket gives up.
static const int BoringReceiveTimeout = 120;
/// Upper bound for one whole request (connect, TLS, headers and body).
/// Seconds the server has to start answering (status line and headers).
static const int BoringHeadDeadline = 600;

/// Seconds for the whole response once it started: the same bound as the paid path. A long
/// generation may legitimately take tens of minutes; a silent peer is caught by the receive timeout.
static const int BoringOverallDeadline = 3600;
/// Longest wait for one address's TCP handshake.
static const int BoringConnectTimeout = 10;
/// Largest decoded body accepted.
static const NSUInteger BoringMaxBodyBytes = 64 * 1024 * 1024;
/// Largest response head (status line plus headers) accepted.
static const NSUInteger BoringMaxHeadBytes = 64 * 1024;
/// Largest chunk-size line accepted.
static const NSUInteger BoringMaxLineBytes = 8 * 1024;

static NSError *BoringError(BoringHTTPErrorCode code, NSString *message, NSString *reason) {
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    info[NSLocalizedDescriptionKey] = reason.length ? [NSString stringWithFormat:@"%@: %@", message, reason] : message;
    if (reason.length) info[BoringHTTPReasonKey] = reason;
    return [NSError errorWithDomain:BoringHTTPErrorDomain code:code userInfo:info];
}

/// Text of the oldest error on this thread's OpenSSL error queue.
static NSString *BoringTLSErrorString(void) {
    uint32_t code = ERR_get_error();
    if (!code) return @"unknown error";
    char buffer[256] = {0};
    ERR_error_string_n(code, buffer, sizeof(buffer));
    return [NSString stringWithFormat:@"%s", buffer];
}

/// Human-readable text for `errno`; a zero errno after a failed read means EOF.
static NSString *BoringSystemErrorString(void) {
    int value = errno;
    return value ? [NSString stringWithFormat:@"%s", strerror(value)] : @"соединение закрыто";
}

static NSError *BoringCancelledError(void) {
    return BoringError(BoringHTTPErrorCodeCancelled, @"Запрос отменён", nil);
}

static NSError *BoringTimeoutError(void) {
    return BoringError(BoringHTTPErrorCodeTimeout, @"Сервер не отвечает", nil);
}

/// Name of a `BoringHTTPErrorCode`, for the log.
static NSString *BoringHTTPCodeName(BoringHTTPErrorCode code) {
    switch (code) {
        case BoringHTTPErrorCodeDNS: return @"DNS";
        case BoringHTTPErrorCodeConnect: return @"Connect";
        case BoringHTTPErrorCodeTLS: return @"TLS";
        case BoringHTTPErrorCodeCertificate: return @"Certificate";
        case BoringHTTPErrorCodeWrite: return @"Write";
        case BoringHTTPErrorCodeTimeout: return @"Timeout";
        case BoringHTTPErrorCodeMalformed: return @"Malformed";
        case BoringHTTPErrorCodeIncomplete: return @"Incomplete";
        case BoringHTTPErrorCodeCancelled: return @"Cancelled";
        case BoringHTTPErrorCodeInternal: return @"Internal";
    }
    return @"Unknown";
}

/// Opens a TCP connection to `host:port`, trying every resolved address for at
/// most `BoringConnectTimeout` seconds. The returned socket is blocking again
/// and bounded by `BoringReceiveTimeout` receive/send timeouts.
static int BoringConnect(NSString *host, UInt16 port, NSError **failure) {
    struct addrinfo hints;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    struct addrinfo *result = NULL;
    int rc = getaddrinfo(host.UTF8String, [NSString stringWithFormat:@"%u", port].UTF8String, &hints, &result);
    if (rc != 0 || !result) {
        if (result) freeaddrinfo(result);
        if (failure) {
            *failure = BoringError(BoringHTTPErrorCodeDNS, @"Не удалось определить адрес сервера",
                                   [NSString stringWithFormat:@"%s", gai_strerror(rc)]);
        }
        return -1;
    }
    int fd = -1;
    for (struct addrinfo *item = result; item; item = item->ai_next) {
        fd = socket(item->ai_family, item->ai_socktype, item->ai_protocol);
        if (fd < 0) continue;
        if (fd >= FD_SETSIZE) { close(fd); fd = -1; errno = EMFILE; continue; }
        // Connect without blocking, then wait for writability so an
        // unreachable address cannot stall the request for minutes.
        int flags = fcntl(fd, F_GETFL, 0);
        if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) != 0) { close(fd); fd = -1; continue; }
        int outcome = connect(fd, item->ai_addr, item->ai_addrlen);
        if (outcome != 0 && errno == EINPROGRESS) {
            fd_set writeSet;
            fd_set errorSet;
            FD_ZERO(&writeSet);
            FD_ZERO(&errorSet);
            FD_SET(fd, &writeSet);
            FD_SET(fd, &errorSet);
            struct timeval wait = { .tv_sec = BoringConnectTimeout, .tv_usec = 0 };
            outcome = select(fd + 1, NULL, &writeSet, &errorSet, &wait);
            if (outcome == 1) {
                int soError = 0;
                socklen_t soLength = sizeof(soError);
                if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &soLength) == 0 && soError == 0) {
                    outcome = 0;
                } else {
                    errno = soError ? soError : EIO;
                    outcome = -1;
                }
            } else {
                errno = (outcome == 0) ? ETIMEDOUT : errno;
                outcome = -1;
            }
        }
        if (outcome == 0) {
            // Connected: restore blocking mode with bounded socket timeouts.
            struct timeval timeout = { .tv_sec = BoringReceiveTimeout, .tv_usec = 0 };
            if (fcntl(fd, F_SETFL, flags) == 0
                && setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout)) == 0
                && setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout)) == 0) {
                break;
            }
            close(fd);
            fd = -1;
            continue;
        }
        close(fd);
        fd = -1;
    }
    freeaddrinfo(result);
    if (fd < 0 && failure) {
        *failure = BoringError(BoringHTTPErrorCodeConnect, @"Не удалось подключиться к серверу",
                               [NSString stringWithFormat:@"%s", strerror(errno)]);
    }
    return fd;
}

#pragma mark - Cancellation

@interface BoringHTTPCancellation ()
/// Registers the request's socket. Returns NO (and shuts the socket down) when
/// cancellation already happened.
- (BOOL)ocm_attachFD:(int)fd;
/// Forgets the socket; call it before the descriptor is closed.
- (void)ocm_detachFD;
@end

@implementation BoringHTTPCancellation {
    os_unfair_lock _lock;
    int _fd;
    BOOL _cancelled;
}

- (instancetype)init {
    if (self = [super init]) {
        _lock = OS_UNFAIR_LOCK_INIT;
        _fd = -1;
    }
    return self;
}

- (BOOL)isCancelled {
    os_unfair_lock_lock(&_lock);
    BOOL value = _cancelled;
    os_unfair_lock_unlock(&_lock);
    return value;
}

- (void)cancel {
    // shutdown runs under the lock: the request only closes the descriptor
    // after ocm_detachFD cleared it, so a late cancel never hits a reused fd.
    os_unfair_lock_lock(&_lock);
    _cancelled = YES;
    if (_fd >= 0) shutdown(_fd, SHUT_RDWR);
    os_unfair_lock_unlock(&_lock);
}

- (BOOL)ocm_attachFD:(int)fd {
    os_unfair_lock_lock(&_lock);
    BOOL attached = !_cancelled;
    if (attached) {
        _fd = fd;
    } else {
        shutdown(fd, SHUT_RDWR);
    }
    os_unfair_lock_unlock(&_lock);
    return attached;
}

- (void)ocm_detachFD {
    os_unfair_lock_lock(&_lock);
    _fd = -1;
    os_unfair_lock_unlock(&_lock);
}

@end

#pragma mark - Certificate verification

/// Shared between the verify callback and the code that runs the handshake.
@interface OCMCertVerifyState : NSObject
@property (nonatomic, copy) NSString *host;
@property (nonatomic) BOOL rejected;
@end

@implementation OCMCertVerifyState
@end

/// Replaces BoringSSL's own verifier with the iOS trust store: the chain the
/// server presented is evaluated for `host` with the SSL server policy.
/// The callback can only run inside SSL_connect; its argument is released by
/// the handshake code, not here.
static int OCMVerifyServerCert(X509_STORE_CTX *storeCtx, void *argument) {
    OCMCertVerifyState *state = (__bridge OCMCertVerifyState *)argument;
    SSL *ssl = X509_STORE_CTX_get_ex_data(storeCtx, SSL_get_ex_data_X509_STORE_CTX_idx());
    STACK_OF(X509) *chain = ssl ? SSL_get_peer_cert_chain(ssl) : NULL;
    if (!chain || sk_X509_num(chain) == 0) return 0;

    NSMutableArray *certificates = [NSMutableArray array];
    for (size_t i = 0; i < sk_X509_num(chain); i++) {
        unsigned char *der = NULL;
        int length = i2d_X509(sk_X509_value(chain, i), &der);
        if (length <= 0 || !der) continue;
        NSData *data = [NSData dataWithBytes:der length:(NSUInteger)length];
        OPENSSL_free(der);
        SecCertificateRef certificate = SecCertificateCreateWithData(NULL, (__bridge CFDataRef)data);
        if (certificate) {
            [certificates addObject:(__bridge id)certificate];
            CFRelease(certificate);
        }
    }
    if (certificates.count == 0) return 0;

    SecPolicyRef policy = SecPolicyCreateSSL(true, (__bridge CFStringRef)state.host);
    SecTrustRef trust = NULL;
    BOOL trusted = NO;
    if (policy && SecTrustCreateWithCertificates((__bridge CFArrayRef)certificates, policy, &trust) == errSecSuccess && trust) {
        trusted = SecTrustEvaluateWithError(trust, NULL);
    }
    if (trust) CFRelease(trust);
    if (policy) CFRelease(policy);
    state.rejected = !trusted;
    return trusted ? 1 : 0;
}

#pragma mark - Response body decoding

typedef enum {
    BoringBodyUntilClose = 0,
    BoringBodyContentLength = 1,
    BoringBodyChunked = 2,
} BoringBodyFraming;

/// Incremental decoder for a response body: fixed Content-Length, chunked
/// transfer encoding, or "read until the peer closes" delimiting.
@interface OCMBodyDecoder : NSObject
@property (nonatomic, readonly) BoringBodyFraming framing;
@property (nonatomic, readonly) NSUInteger received;
/// YES once the framing says the body is complete, so the read loop can stop
/// before the peer closes the connection.
@property (nonatomic, readonly) BOOL complete;
/// YES when the chunked stream broke the grammar or a body exceeded the size cap.
@property (nonatomic, readonly) BOOL malformed;
- (instancetype)initWithFraming:(BoringBodyFraming)framing contentLength:(NSUInteger)contentLength;
- (void)feedBytes:(const uint8_t *)bytes length:(NSUInteger)length emit:(void (^)(NSData *chunk))emit;
@end

@implementation OCMBodyDecoder {
    NSUInteger _contentLength;
    NSUInteger _chunkRemaining;
    NSUInteger _crlfMatched;
    BOOL _readingChunkHeader;
    NSMutableData *_lineBuffer;
}

- (instancetype)initWithFraming:(BoringBodyFraming)framing contentLength:(NSUInteger)contentLength {
    self = [super init];
    if (self) {
        _framing = framing;
        _contentLength = contentLength;
        _readingChunkHeader = YES;
        _lineBuffer = [NSMutableData data];
        // `Content-Length: 0` is a whole body: nothing will ever be fed, so it is done now.
        if (framing == BoringBodyContentLength && contentLength == 0) _complete = YES;
    }
    return self;
}

- (void)feedBytes:(const uint8_t *)bytes length:(NSUInteger)length emit:(void (^)(NSData *chunk))emit {
    while (length > 0 && !_complete && !_malformed) {
        if (_framing != BoringBodyChunked) {
            NSUInteger take = length;
            if (_framing == BoringBodyContentLength) {
                if (_received >= _contentLength) { _complete = YES; break; }
                take = MIN(length, _contentLength - _received);
            }
            if (take > BoringMaxBodyBytes - _received) { _malformed = YES; break; }
            emit([NSData dataWithBytes:bytes length:take]);
            bytes += take;
            length -= take;
            _received += take;
            if (_framing == BoringBodyContentLength && _received == _contentLength) _complete = YES;
            continue;
        }
        if (_readingChunkHeader) {
            // Accumulate the chunk-size line up to its CRLF.
            NSUInteger lineEnd = 0;
            while (lineEnd + 1 < length && !(bytes[lineEnd] == '\r' && bytes[lineEnd + 1] == '\n')) lineEnd++;
            BOOL found = (lineEnd + 1 < length);
            NSUInteger consumed = found ? lineEnd : length;
            if (_lineBuffer.length + consumed > BoringMaxLineBytes) { _malformed = YES; break; }
            [_lineBuffer appendBytes:bytes length:consumed];
            bytes += found ? consumed + 2 : consumed;
            length -= found ? consumed + 2 : consumed;
            if (!found) break;
            NSString *line = [[NSString alloc] initWithData:_lineBuffer encoding:NSASCIIStringEncoding];
            _lineBuffer.length = 0;
            NSString *sizeText = [[line componentsSeparatedByString:@";"] firstObject] ?: @"";
            const char *text = sizeText.UTF8String;
            char *end = NULL;
            unsigned long long size = strtoull(text, &end, 16);
            if (end == text || *end != '\0') { _malformed = YES; break; }
            if (size == 0) { _complete = YES; break; }
            if (size > BoringMaxBodyBytes - _received) { _malformed = YES; break; }
            _chunkRemaining = (NSUInteger)size;
            _readingChunkHeader = NO;
            _crlfMatched = 0;
            continue;
        }
        if (_chunkRemaining > 0) {
            NSUInteger take = MIN(length, _chunkRemaining);
            emit([NSData dataWithBytes:bytes length:take]);
            bytes += take;
            length -= take;
            _received += take;
            _chunkRemaining -= take;
            continue;
        }
        // Chunk data is followed by CRLF.
        if (bytes[0] == (_crlfMatched == 0 ? '\r' : '\n')) {
            _crlfMatched += 1;
            bytes += 1;
            length -= 1;
            if (_crlfMatched == 2) _readingChunkHeader = YES;
        } else {
            _malformed = YES;
        }
    }
}

@end

/// Parses the status line and header fields of `head` (everything before the
/// final CRLFCRLF). Header names come back lower-cased.
static BOOL BoringParseHead(NSData *head, NSInteger *code, NSString **statusText, NSDictionary **headerMap) {
    NSString *text = [[NSString alloc] initWithData:head encoding:NSISOLatin1StringEncoding];
    if (!text) return NO;
    NSArray<NSString *> *lines = [text componentsSeparatedByString:@"\r\n"];
    NSArray<NSString *> *statusParts = [[lines firstObject] componentsSeparatedByString:@" "];
    if (statusParts.count < 2) return NO;
    NSInteger parsed = [statusParts[1] integerValue];
    if (parsed < 100 || parsed > 599) return NO;
    NSMutableDictionary<NSString *, NSString *> *map = [NSMutableDictionary dictionary];
    for (NSString *line in [lines subarrayWithRange:NSMakeRange(1, lines.count - 1)]) {
        NSRange colon = [line rangeOfString:@":"];
        if (colon.location == NSNotFound || colon.location == 0) continue;
        NSString *name = [[line substringToIndex:colon.location] lowercaseString];
        NSString *value = [[line substringFromIndex:colon.location + 1]
                           stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        NSString *existing = map[name];
        map[name] = existing ? [NSString stringWithFormat:@"%@, %@", existing, value] : value;
    }
    if (code) *code = parsed;
    if (statusText) {
        *statusText = statusParts.count > 2
            ? [[statusParts subarrayWithRange:NSMakeRange(2, statusParts.count - 2)] componentsJoinedByString:@" "]
            : @"";
    }
    if (headerMap) *headerMap = [map copy];
    return YES;
}

#pragma mark - Request

/// YES for an IPv4 or IPv6 literal: SNI carries host names only.
static BOOL BoringIsAddress(NSString *host) {
    if (host.length == 0) return NO;
    struct in_addr v4;
    struct in6_addr v6;
    return inet_pton(AF_INET, host.UTF8String, &v4) == 1 ||
           inet_pton(AF_INET6, host.UTF8String, &v6) == 1;
}

NSString *BoringHTTPRequestHead(NSString *host,
                                 NSString *path,
                                 NSDictionary<NSString *, NSString *> *headers,
                                 NSUInteger bodyLength) {
    // The client's own fields in the order Bun's `fetch` sends them for the official client
    // (read off the wire): the caller's headers first, sorted by name among the `x-` ones.
    static NSArray<NSString *> *const order = @[
        @"Authorization", @"Content-Type", @"User-Agent", @"b3", @"traceparent",
        @"x-opencode-client", @"x-opencode-project", @"x-opencode-session",
        @"x-opencode-session-id", @"x-session-affinity", @"x-session-id"
    ];
    NSMutableString *request = [NSMutableString string];
    [request appendFormat:@"POST %@ HTTP/1.1\r\n", path];
    NSMutableSet<NSString *> *sent = [NSMutableSet set];
    NSString *accept = nil;
    for (NSString *key in headers) {
        if ([key caseInsensitiveCompare:@"Accept"] == NSOrderedSame) accept = headers[key];
    }
    for (NSString *key in order) {
        NSString *value = headers[key];
        if (!value) continue;
        [request appendFormat:@"%@: %@\r\n", key, value];
        [sent addObject:key];
    }
    for (NSString *key in headers) {
        if ([sent containsObject:key]) continue;
        if ([key caseInsensitiveCompare:@"Accept"] == NSOrderedSame ||
            [key caseInsensitiveCompare:@"Host"] == NSOrderedSame ||
            [key caseInsensitiveCompare:@"Connection"] == NSOrderedSame ||
            [key caseInsensitiveCompare:@"Content-Length"] == NSOrderedSame) continue;
        [request appendFormat:@"%@: %@\r\n", key, headers[key]];
    }
    // Then what `fetch` adds itself. This transport reads one response and closes, so it says so.
    [request appendString:@"Connection: close\r\n"];
    [request appendFormat:@"Accept: %@\r\n", accept ?: @"*/*"];
    [request appendFormat:@"Host: %@\r\n", host];
    [request appendFormat:@"Content-Length: %lu\r\n\r\n", (unsigned long)bodyLength];
    return request;
}

NSData * _Nullable BoringHTTPPost(NSString *host,
                                  NSString *path,
                                  NSDictionary<NSString *, NSString *> *headers,
                                  NSData *body,
                                  BoringHTTPCancellation * _Nullable cancellation,
                                  void (^ _Nullable onChunk)(NSData *chunk),
                                  NSInteger *status,
                                  NSDictionary * _Nullable * _Nullable responseHeaders,
                                  NSError **error) {
    return BoringHTTPPostToPort(443, host, path, headers, body, cancellation, onChunk,
                                status, responseHeaders, error);
}

NSData * _Nullable BoringHTTPPostToPort(UInt16 port,
                                        NSString *host,
                                        NSString *path,
                                        NSDictionary<NSString *, NSString *> *headers,
                                        NSData *body,
                                        BoringHTTPCancellation * _Nullable cancellation,
                                        void (^ _Nullable onChunk)(NSData *chunk),
                                        NSInteger *status,
                                        NSDictionary * _Nullable * _Nullable responseHeaders,
                                        NSError **error) {
    NSError *failure = nil;
    NSData *result = nil;
    NSInteger code = 0;
    NSString *statusText = nil;
    NSDictionary *headerMap = nil;

    int fd = BoringConnect(host, port, &failure);
    if (fd >= 0 && cancellation && ![cancellation ocm_attachFD:fd]) {
        failure = BoringCancelledError();
    }

    SSL_CTX *ctx = NULL;
    SSL *ssl = NULL;
    // YES once the SSL object's BIO holds the descriptor (BIO_CLOSE):
    // from then on SSL_free closes it and nobody else may.
    BOOL ownsSocket = NO;
    CFTypeRef retainedState = NULL;
    OCMCertVerifyState *verifyState = nil;

    if (!failure) {
        ctx = SSL_CTX_new(TLS_client_method());
        if (!ctx) failure = BoringError(BoringHTTPErrorCodeInternal, @"Не удалось инициализировать TLS", nil);
    }
    if (!failure) {
        // The server certificate is checked against the iOS trust store for
        // `host` instead of BoringSSL's own verifier.
        SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, NULL);
        OCMCertVerifyState *state = [[OCMCertVerifyState alloc] init];
        state.host = host;
        verifyState = state;
        retainedState = CFBridgingRetain(state);
        SSL_CTX_set_cert_verify_callback(ctx, OCMVerifyServerCert, (void *)retainedState);
        // These two extensions, plus BoringSSL's default cipher list and ALPN,
        // reproduce Bun's ClientHello (17 ciphers / 12 extensions).
        SSL_CTX_enable_signed_cert_timestamps(ctx);
        // The signature algorithms of the reference ClientHello (read off the wire). This
        // BoringSSL's default list is two entries shorter: no Ed25519, no P-521.
        SSL_CTX_set1_sigalgs_list(ctx,
            "ecdsa_secp256r1_sha256:rsa_pss_rsae_sha256:rsa_pkcs1_sha256:ecdsa_secp384r1_sha384:"
            "rsa_pss_rsae_sha384:rsa_pkcs1_sha384:rsa_pss_rsae_sha512:rsa_pkcs1_sha512:ed25519:"
            "ecdsa_secp521r1_sha512:rsa_pkcs1_sha1");
        ssl = SSL_new(ctx);
        if (!ssl) failure = BoringError(BoringHTTPErrorCodeInternal, @"Не удалось инициализировать TLS", nil);
    }
    if (!failure) {
        ownsSocket = (SSL_set_fd(ssl, fd) == 1);
        if (!ownsSocket) failure = BoringError(BoringHTTPErrorCodeInternal, @"Не удалось подключить сокет", nil);
    }
    if (!failure) {
        // A server name is a host name, not an address: Bun leaves the extension out for
        // an address, and so does the handshake the free gateway expects.
        if (!BoringIsAddress(host)) SSL_set_tlsext_host_name(ssl, host.UTF8String);
        SSL_set_tlsext_status_type(ssl, TLSEXT_STATUSTYPE_ocsp);
        // Bun's client offers HTTP/1.1 alone. A server that is offered "h2" first selects it,
        // and closes the connection as soon as an HTTP/1.1 request arrives instead of an
        // HTTP/2 preface -- which is what happened to every h2-capable host.
        static const unsigned char alpn[] = { 8, 'h', 't', 't', 'p', '/', '1', '.', '1' };
        SSL_set_alpn_protos(ssl, alpn, sizeof(alpn));

        ERR_clear_error();
        int connected = SSL_connect(ssl);
        if (connected != 1) {
            int savedErrno = errno;
            int sslError = SSL_get_error(ssl, connected);
            if (cancellation.isCancelled) {
                failure = BoringCancelledError();
            } else if (verifyState.rejected) {
                failure = BoringError(BoringHTTPErrorCodeCertificate, @"Не удалось проверить сертификат сервера", nil);
            } else if (sslError == SSL_ERROR_WANT_READ || sslError == SSL_ERROR_WANT_WRITE) {
                // A blocking socket only reports these once SO_RCVTIMEO expired.
                failure = BoringTimeoutError();
            } else if (sslError == SSL_ERROR_SYSCALL) {
                errno = savedErrno;
                failure = BoringError(BoringHTTPErrorCodeConnect, @"Соединение разорвано", BoringSystemErrorString());
            } else {
                failure = BoringError(BoringHTTPErrorCodeTLS, @"Ошибка защищённого соединения", BoringTLSErrorString());
            }
        }
    }
    // The callback can only run inside SSL_connect: the retained reference is
    // released exactly once, here.
    if (retainedState) {
        CFRelease(retainedState);
        retainedState = NULL;
    }

    if (!failure) {
        NSData *head = [BoringHTTPRequestHead(host, path, headers, body.length) dataUsingEncoding:NSUTF8StringEncoding];

        ERR_clear_error();
        for (NSData *part in @[head, body]) {
            const uint8_t *p = part.bytes;
            NSUInteger remaining = part.length;
            while (remaining > 0 && !failure) {
                int written = SSL_write(ssl, p, (int)MIN(remaining, (NSUInteger)INT_MAX));
                if (written > 0) {
                    p += written;
                    remaining -= (NSUInteger)written;
                    continue;
                }
                int savedErrno = errno;
                int sslError = SSL_get_error(ssl, written);
                if (cancellation.isCancelled) {
                    failure = BoringCancelledError();
                } else if (sslError == SSL_ERROR_WANT_READ || sslError == SSL_ERROR_WANT_WRITE) {
                    failure = BoringTimeoutError();
                } else if (sslError == SSL_ERROR_SYSCALL) {
                    errno = savedErrno;
                    failure = BoringError(BoringHTTPErrorCodeWrite, @"Не удалось отправить запрос", BoringSystemErrorString());
                } else {
                    failure = BoringError(BoringHTTPErrorCodeWrite, @"Не удалось отправить запрос", BoringTLSErrorString());
                }
            }
            if (failure) break;
        }
    }

    OCMBodyDecoder *decoder = nil;
    BOOL headerParsed = NO;
    if (!failure) {
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:BoringHeadDeadline];
        NSData *separator = [@"\r\n\r\n" dataUsingEncoding:NSASCIIStringEncoding];
        NSMutableData *raw = [NSMutableData data];      // response head until it is parsed
        NSMutableData *decoded = [NSMutableData data];  // de-chunked body assembled so far
        NSError *readFailure = nil;  // soft: the peer may simply have closed without close_notify
        // Body bytes are handed over as they arrive, but only for a successful response.
        __block BOOL deliverChunks = NO;
        void (^emit)(NSData *) = ^(NSData *chunk) {
            [decoded appendData:chunk];
            if (deliverChunks && onChunk) onChunk(chunk);
        };
        uint8_t buffer[16 * 1024];

        for (;;) {
            if (cancellation.isCancelled) { failure = BoringCancelledError(); break; }
            if ([deadline timeIntervalSinceNow] <= 0) {
                failure = BoringError(BoringHTTPErrorCodeTimeout, @"Сервер долго не отвечает",
                                       headerParsed ? @"ответ не закончился за час" : @"сервер не начал отвечать за 10 минут");
                break;
            }
            int got = SSL_read(ssl, buffer, sizeof(buffer));
            if (got <= 0) {
                int savedErrno = errno;
                int sslError = SSL_get_error(ssl, got);
                if (sslError == SSL_ERROR_WANT_READ || sslError == SSL_ERROR_WANT_WRITE) {
                    // A blocking socket only reports these once SO_RCVTIMEO expired.
                    failure = BoringTimeoutError();
                } else if (sslError == SSL_ERROR_SYSCALL) {
                    errno = savedErrno;
                    readFailure = BoringError(BoringHTTPErrorCodeConnect, @"Соединение разорвано", BoringSystemErrorString());
                } else if (sslError != SSL_ERROR_ZERO_RETURN) {
                    // Includes a peer that closes without close_notify; whether the
                    // body is complete is decided by the decoder below.
                    readFailure = BoringError(BoringHTTPErrorCodeTLS, @"Ошибка TLS при чтении ответа", BoringTLSErrorString());
                }
                break;
            }
            const uint8_t *bytes = buffer;
            NSUInteger length = (NSUInteger)got;
            if (!headerParsed) {
                [raw appendBytes:bytes length:length];
                NSRange headerEnd = [raw rangeOfData:separator options:0 range:NSMakeRange(0, raw.length)];
                if (headerEnd.location == NSNotFound) {
                    if (raw.length > BoringMaxHeadBytes) {
                        failure = BoringError(BoringHTTPErrorCodeMalformed, @"Некорректный ответ сервера", @"заголовки не найдены");
                        break;
                    }
                    continue;
                }
                NSData *headData = [raw subdataWithRange:NSMakeRange(0, headerEnd.location)];
                if (!BoringParseHead(headData, &code, &statusText, &headerMap)) {
                    NSString *headText = [[NSString alloc] initWithData:headData encoding:NSISOLatin1StringEncoding];
                    NSString *firstLine = [[headText componentsSeparatedByString:@"\r\n"] firstObject];
                    failure = BoringError(BoringHTTPErrorCodeMalformed, @"Некорректный ответ сервера",
                                          firstLine.length ? firstLine : @"нет строки статуса");
                    break;
                }
                headerParsed = YES;
                // The response has started: from here on it gets the full bound of the paid path.
                deadline = [NSDate dateWithTimeIntervalSinceNow:BoringOverallDeadline];
                deliverChunks = (code >= 200 && code < 300);
                NSString *transferEncoding = headerMap[@"transfer-encoding"];
                BOOL chunked = transferEncoding && [transferEncoding.lowercaseString containsString:@"chunked"];
                NSUInteger contentLength = NSUIntegerMax;
                NSString *lengthText = headerMap[@"content-length"];
                if (lengthText) {
                    long long declared = lengthText.longLongValue;
                    if (declared >= 0) contentLength = (NSUInteger)declared;
                }
                BoringBodyFraming framing = chunked ? BoringBodyChunked
                    : (contentLength != NSUIntegerMax ? BoringBodyContentLength : BoringBodyUntilClose);
                decoder = [[OCMBodyDecoder alloc] initWithFraming:framing contentLength:contentLength];
                bytes = (const uint8_t *)raw.bytes + NSMaxRange(headerEnd);
                length = raw.length - NSMaxRange(headerEnd);
            }
            [decoder feedBytes:bytes length:length emit:emit];
            raw.length = 0;  // only after `bytes` (which may point into raw) was consumed
            if (decoder.malformed) {
                failure = BoringError(BoringHTTPErrorCodeMalformed, @"Некорректный ответ сервера",
                                      decoder.framing == BoringBodyChunked ? @"нарушено chunked-кодирование" : @"ответ слишком велик");
                break;
            }
            if (decoder.complete) break;
        }

        if (!failure) {
            if (cancellation.isCancelled && !decoder.complete) {
                failure = BoringCancelledError();
            } else if (!headerParsed) {
                failure = readFailure ?: BoringError(BoringHTTPErrorCodeMalformed, @"Некорректный ответ сервера", @"пустой ответ");
            } else if (!decoder.complete && decoder.framing != BoringBodyUntilClose) {
                // Content-Length not reached or the chunked stream was cut off.
                NSString *cut = [NSString stringWithFormat:@"HTTP %ld: получено %lu байт, а соединение закрылось",
                                 (long)code, (unsigned long)decoder.received];
                NSString *reason = readFailure.userInfo[BoringHTTPReasonKey];
                failure = BoringError(BoringHTTPErrorCodeIncomplete, @"Неполный ответ сервера",
                                      reason ? [cut stringByAppendingFormat:@" (%@)", reason] : cut);
            } else {
                result = [NSData dataWithData:decoded];
            }
        }
    }

    // Teardown. Detach the socket from the cancellation object before it is
    // closed so a late -cancel cannot hit a reused descriptor.
    [cancellation ocm_detachFD];
    if (ssl) SSL_free(ssl);  // closes the descriptor once ownsSocket is set
    if (!ownsSocket && fd >= 0) close(fd);
    if (ctx) SSL_CTX_free(ctx);

    if (failure) {
        OCMLog(@"zen", [NSString stringWithFormat:@"POST %@%@ failed: %@ (%ld): %@",
                        host, path, BoringHTTPCodeName((BoringHTTPErrorCode)failure.code),
                        (long)failure.code, failure.localizedDescription]);
        if (error) *error = failure;
        return nil;
    }
    if (status) *status = code;
    if (responseHeaders) *responseHeaders = headerMap;
    return result ?: [NSData data];
}
