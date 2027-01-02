#import <Foundation/Foundation.h>

// Display version and package/feed version deliberately use separate scales.
#ifndef MX_BUILD_VERSION
#define MX_BUILD_VERSION "1.2.0"
#endif
#ifndef MX_RELEASE_VERSION
#define MX_RELEASE_VERSION ""
#endif
#ifndef MX_BUILD_COMMIT
#define MX_BUILD_COMMIT "unknown"
#endif

NS_ASSUME_NONNULL_BEGIN
#ifdef __cplusplus
extern "C" {
#endif
NSString *MxBuildDisplayVersion(void);
NSString * _Nullable MxBuildReleaseVersion(void);
NSString *MxBuildCommit(void);
#ifdef __cplusplus
}
#endif
NS_ASSUME_NONNULL_END
