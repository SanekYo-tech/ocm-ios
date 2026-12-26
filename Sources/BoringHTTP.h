#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Error codes reported in the `BoringHTTPErrorDomain`.
typedef NS_ENUM(NSInteger, BoringHTTPErrorCode) {
    BoringHTTPErrorCodeDNS = 1,
    BoringHTTPErrorCodeConnect = 2,
    BoringHTTPErrorCodeTLS = 3,
    BoringHTTPErrorCodeCertificate = 4,
    BoringHTTPErrorCodeWrite = 5,
    BoringHTTPErrorCodeTimeout = 6,
    BoringHTTPErrorCodeMalformed = 7,
    BoringHTTPErrorCodeIncomplete = 8,
    BoringHTTPErrorCodeCancelled = 9,
    BoringHTTPErrorCodeInternal = 10,
};

/// Domain of the errors produced by `BoringHTTPPost`. `NSLocalizedDescriptionKey`
/// holds a Russian message; `BoringHTTPReasonKey` carries the underlying reason, if any.
extern NSString *const BoringHTTPErrorDomain;
extern NSString *const BoringHTTPReasonKey;

/// Cooperative cancellation for a blocking request: `-cancel` shuts the request's
/// socket down so a pending read or write returns at once.
@interface BoringHTTPCancellation : NSObject
@property (nonatomic, readonly, getter=isCancelled) BOOL cancelled;
- (void)cancel;
@end

/// Minimal HTTP/1.1 client using BoringSSL with the ClientHello of the official client's
/// runtime (Bun): the default cipher list and groups, OCSP and SCT, ALPN `http/1.1` alone.
///
/// On failure returns nil and fills `error`. `responseHeaders`, when given,
/// receives the response headers with lower-cased names. `onChunk`, when given,
/// is called on the request thread with de-chunked body bytes as they arrive
/// (for 2xx responses, once the status line and headers were parsed).
NSData * _Nullable BoringHTTPPost(NSString *host,
                                  NSString *path,
                                  NSDictionary<NSString *, NSString *> *headers,
                                  NSData *body,
                                  BoringHTTPCancellation * _Nullable cancellation,
                                  void (^ _Nullable onChunk)(NSData *chunk),
                                  NSInteger *status,
                                  NSDictionary * _Nullable * _Nullable responseHeaders,
                                  NSError **error);

/// The same request to `host:port`; `BoringHTTPPost` is this with port 443.
NSData * _Nullable BoringHTTPPostToPort(UInt16 port,
                                        NSString *host,
                                        NSString *path,
                                        NSDictionary<NSString *, NSString *> *headers,
                                        NSData *body,
                                        BoringHTTPCancellation * _Nullable cancellation,
                                        void (^ _Nullable onChunk)(NSData *chunk),
                                        NSInteger *status,
                                        NSDictionary * _Nullable * _Nullable responseHeaders,
                                        NSError **error);

/// The request head `BoringHTTPPost` sends for `headers`: the request line, the client's
/// own fields in the order Bun's `fetch` sends them, then `Connection`, `Accept`, `Host`
/// and `Content-Length`.
NSString *BoringHTTPRequestHead(NSString *host,
                                 NSString *path,
                                 NSDictionary<NSString *, NSString *> *headers,
                                 NSUInteger bodyLength);

NS_ASSUME_NONNULL_END
