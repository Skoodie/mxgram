#import "MxBuildInfo.h"
#import "MxUpdateVersion.h"

NSString *MxBuildDisplayVersion(void) { return @MX_BUILD_VERSION; }

NSString *MxBuildReleaseVersion(void) {
    // Only explicit package metadata is comparable with repo.json. The host
    // CFBundleVersion and the tweak's display version are different scales.
    return MxReleaseVersionIsValid(MX_RELEASE_VERSION) ? @MX_RELEASE_VERSION : nil;
}

NSString *MxBuildCommit(void) { return @MX_BUILD_COMMIT; }
