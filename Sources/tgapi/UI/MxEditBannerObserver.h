#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Main-thread-owned bridge from the parser's ID-only edit wake-up notification.
/// Ownership comes exclusively from explicit account-scoped persisted rows.
@interface MxEditBannerObserver : NSObject
- (instancetype)initWithHandler:(void (^)(NSDictionary *info))handler NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
/// Suppress existing journal rows after foreground, account or setting changes.
- (void)resetBaseline;
- (void)invalidate;
@end

NS_ASSUME_NONNULL_END
