#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Opt in only for compact Mx screens. The main settings navigation stays large.
@interface MxContentSheetNavigationController : UINavigationController
@end

#ifdef __cplusplus
extern "C" {
#endif
void MxInvalidateContentSheet(UIViewController *controller);
void MxPresentChoiceSheet(UIViewController *presenter, NSString *title,
                         NSArray<NSString *> *choices, NSInteger selectedIndex,
                         void (^selection)(NSInteger index), UIView *sourceView,
                         CGRect sourceRect);
#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
