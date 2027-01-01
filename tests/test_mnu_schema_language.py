"""Focused source regressions for menu banner backup and first-run language.

These checks exercise schema/reset inventory and production-path invariants.
They do not execute Foundation/UIKit or replace the native iOS validation.
"""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
HELPERS = (ROOT / 'Sources/tgapi/MxSettingsHelpers.m').read_text(encoding='utf-8')
LOCALIZATION = (ROOT / 'Sources/tgapi/UI/MxLocalization.m').read_text(encoding='utf-8')
SELECTOR = (ROOT / 'Sources/tgapi/UI/LanguageSelector.m').read_text(encoding='utf-8')
HEADER = (ROOT / 'Sources/tgapi/UI/Headers.h').read_text(encoding='utf-8')


def body(source, start, end):
    return source.split(start, 1)[1].split(end, 1)[0]


class MenuSchemaLanguageTests(unittest.TestCase):
    def test_mnu06_banner_settings_share_export_import_reset_inventory(self):
        schema = body(HELPERS, 'schema = @{', '};')
        for key, kind in [('MxDeleteBannerStyle', 'MxSettingTypeBannerStyle'),
                          ('MxDeleteBannerDuration', 'MxSettingTypeBannerDuration')]:
            self.assertIn(f'@"{key}": @({kind})', schema)
        export_keys = body(HELPERS, 'NSArray<NSString *> *mxExportableSettingKeys(void)', '\n}')
        self.assertIn('[mxSettingsSchema() allKeys]', export_keys)
        reset_keys = body(HELPERS, 'NSArray<NSString *> *mxResettableSettingKeys(void)', '\n}')
        self.assertIn('for (NSString *key in mxExportableSettingKeys())', reset_keys)
        self.assertIn('[arr addObject:key]', reset_keys)
        reset = body(HELPERS, 'void mxResetUserSettings(', '\n}')
        self.assertIn('[defaults removeObjectForKey:key]', reset)

    def test_mnu06_style_validates_enum_on_both_paths(self):
        exporter, importer = HELPERS.split('NSUInteger mxImportSettingsDictionary', 1)
        style_export = body(exporter, 'case MxSettingTypeBannerStyle:', 'case MxSettingTypeBannerDuration:')
        style_import = body(importer, 'case MxSettingTypeBannerStyle:', 'case MxSettingTypeBannerDuration:')
        self.assertIn('mxValidateExactInt64(raw, 0, 1, &style)', style_export)
        self.assertIn('mxValidateExactInt64(rawVal, 0, 1, &style)', style_import)
        self.assertIn('rejected++', style_import)
        self.assertLess(style_import.index('mxValidateExactInt64'), style_import.index('setInteger:'))
        integer_validator = body(HELPERS, 'static BOOL mxValidateExactInt64(', 'BOOL mxIsValidCoordinate(')
        self.assertIn('!mxIsNonBoolNumber(obj)', integer_validator)
        self.assertIn('floor(d) != d', integer_validator)

    def test_mnu06_duration_rejects_nonfinite_boolean_and_out_of_range(self):
        validator = body(HELPERS, 'static BOOL mxValidateBannerDuration(', 'BOOL mxIsValidCoordinate(')
        self.assertIn('mxValidateExactDouble(obj, &duration)', validator)
        self.assertIn('duration != 0.0 && (duration < 1.0 || duration > 30.0)', validator)
        numeric = body(HELPERS, 'static BOOL mxValidateExactDouble(', 'static BOOL mxValidateExactInt64(')
        self.assertIn('!mxIsNonBoolNumber(obj)', numeric)
        self.assertIn('!isfinite(val)', numeric)
        for marker in ('mxValidateBannerDuration(raw, &duration)',
                       'mxValidateBannerDuration(rawVal, &duration)'):
            self.assertIn(marker, HELPERS)
        importer = HELPERS.split('NSUInteger mxImportSettingsDictionary', 1)[1]
        duration_import = body(importer, 'case MxSettingTypeBannerDuration:', 'case MxSettingTypeNonNegativeInt64:')
        self.assertIn('rejected++', duration_import)
        self.assertLess(duration_import.index('mxValidateBannerDuration'), duration_import.index('setDouble:'))

    def test_mnu11_localization_and_selector_use_same_effective_language(self):
        self.assertIn('NSString *MxEffectiveLanguageCode(void);', HEADER)
        self.assertIn('NSString *lang = MxEffectiveLanguageCode();', LOCALIZATION)
        self.assertIn('self.initialLanguageCode = MxEffectiveLanguageCode();', SELECTOR)
        self.assertIn('self.selectedLanguageCode = self.initialLanguageCode;', SELECTOR)
        self.assertNotIn('stringForKey:@"MxLanguage"] ?: @"en"', SELECTOR)

    def test_mnu11_saved_language_precedes_device_without_persisting_guess(self):
        resolver = body(LOCALIZATION, 'NSString *MxEffectiveLanguageCode(void)', '- (void)loadDefault')
        self.assertIn('[saved isEqualToString:@"en"] || [saved isEqualToString:@"ru"]', resolver)
        self.assertIn('[NSLocale preferredLanguages].firstObject', resolver)
        self.assertIn('hasPrefix:@"ru"] ? @"ru" : @"en"', resolver)
        self.assertLess(resolver.index('return saved'), resolver.index('preferredLanguages'))
        self.assertNotIn('setObject:', resolver)
        self.assertNotIn('setBool:', resolver)
        loader = body(LOCALIZATION, '- (void)loadDefault', '+ (NSString *)localizedStringForKey:')
        self.assertNotIn('setObject:', loader)
        apply = body(SELECTOR, '- (void)applyTapped', '\n@end')
        self.assertIn('setObject:strongSelf.selectedLanguageCode forKey:@"MxLanguage"', apply)


if __name__ == '__main__':
    unittest.main()
