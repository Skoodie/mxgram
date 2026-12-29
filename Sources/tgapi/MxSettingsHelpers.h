#import <CoreLocation/CoreLocation.h>
#import <Foundation/Foundation.h>

#ifdef __cplusplus
extern "C" {
#endif

// Unified coordinate validation for LocationHook.xm, LocationSelector.m, and Mx.m.
BOOL mxIsValidCoordinate(double lat, double lon);
BOOL mxReadSavedFakeCoordinate(NSUserDefaults *defaults, double *outLat, double *outLon);
BOOL mxSaveFakeCoordinate(NSUserDefaults *defaults, double lat, double lon);
BOOL mxIsFakeLocationEffectivelyEnabled(NSUserDefaults *defaults);
// Turns FAKE_LOCATION_ENABLED_KEY off if it is enabled without a valid saved coordinate.
// Returns YES if defaults were modified.
BOOL mxSyncFakeLocationFlagWithSavedCoordinate(NSUserDefaults *defaults);

// Explicit allowlist for settings export/import and reset.
NSArray<NSString *> *mxExportableSettingKeys(void);
NSArray<NSString *> *mxResettableSettingKeys(void);
NSDictionary<NSString *, id> *mxExportSettingsDictionary(NSUserDefaults *defaults);
NSUInteger mxImportSettingsDictionary(NSDictionary *dict,
                                      NSUserDefaults *defaults,
                                      NSUInteger *outRejectedCount,
                                      BOOL *outFakeLocationBlockedMissingCoords);
// Resets only Mx user settings (keeps logs, edit history, profile history,
// migration flags, language, internal state, and non-Mx keys untouched).
void mxResetUserSettings(NSUserDefaults *defaults);

#ifdef __cplusplus
}
#endif
