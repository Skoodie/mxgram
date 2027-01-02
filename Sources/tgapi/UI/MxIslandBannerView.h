#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MxIslandBannerKind) {
    MxIslandBannerKindStartup,
    MxIslandBannerKindDelete,
    MxIslandBannerKindEdit,
};

/// Main-thread-only renderer. The coordinator owns identity, placement and removal.
/// Keep this view and its host unclipped; only capsuleContentView clips its content.
@interface MxIslandBannerView : UIView
- (instancetype)initWithKind:(MxIslandBannerKind)kind NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithFrame:(CGRect)frame NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
@property(nonatomic, readonly) MxIslandBannerKind kind;
@property(nonatomic) BOOL showsContour;
@property(nonatomic, copy) NSString *titleText;
@property(nonatomic, copy) NSString *bodyText;
@property(nonatomic, strong, nullable) UIImage *thumbnail;
@property(nonatomic, readonly) UILabel *titleLabel;
@property(nonatomic, readonly) UILabel *bodyLabel;
@property(nonatomic, readonly) UIView *capsuleContentView;
@property(nonatomic, copy, nullable) void (^tapHandler)(void);
@property(nonatomic, copy, nullable) void (^dismissHandler)(void);
@property(nonatomic, copy) NSString *dismissAccessibilityLabel;
@property(nonatomic, readonly) CFTimeInterval timelineStart;
@property(nonatomic, readonly) NSTimeInterval timelineDuration;

/// Use the same CACurrentMediaTime() t0 for the coordinator's deadline.
/// duration <= 0 draws once in 1.05 s and holds until explicitly dismissed.
/// Startup uses a 1.05 s draw and a final fade ending at the supplied deadline.
- (void)startTimelineAtTime:(CFTimeInterval)t0 duration:(NSTimeInterval)duration;
- (void)cancelAnimations;
@end

NS_ASSUME_NONNULL_END
