#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
#ifdef __cplusplus
extern "C" {
#endif
// Explicit user action only. Presents one cancellable check, never polling.
void MxPresentUpdateChecker(UIViewController *presenter);
#ifdef __cplusplus
}
#endif
NS_ASSUME_NONNULL_END
