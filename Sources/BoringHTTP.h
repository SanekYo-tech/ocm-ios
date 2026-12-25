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

/// Minimal HTTP/1.1 client using BoringSSL with the exact ClientHello
/// shape used by Bun/OpenCode. This is only used for free-tier requests.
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

NS_ASSUME_NONNULL_END
