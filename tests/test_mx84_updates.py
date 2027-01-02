"""MX84 update-feed fixtures and source contracts; native comparator when cc exists.

No network, app state, signing, or installed software is touched. Native outputs
are confined to a TemporaryDirectory. UIKit/NSURLSession still need an iOS run.
"""
from pathlib import Path
import json
import re
import shutil
import subprocess
import tempfile
import unittest
from urllib.parse import unquote, urlsplit

ROOT = Path(__file__).resolve().parents[1]
UI = ROOT / "Sources/tgapi/UI"
SOURCE = (UI / "MxUpdateChecker.m").read_text(encoding="utf-8")
VERSIONS = json.loads((ROOT / "tests/fixtures/mx84_update_versions.json").read_text(encoding="utf-8"))
FEEDS = json.loads((ROOT / "tests/fixtures/mx84_update_feeds.json").read_text(encoding="utf-8"))


def valid_version(value):
    return (isinstance(value, str) and len(value) <= 96
            and re.fullmatch(r"[0-9]{1,18}(?:\.[0-9]{1,18}){0,7}", value) is not None)


def reference_order(left, right):
    if not valid_version(left) or not valid_version(right):
        return None
    a, b = [int(part) for part in left.split(".")], [int(part) for part in right.split(".")]
    a += [0] * (8 - len(a))
    b += [0] * (8 - len(b))
    return (a > b) - (a < b)


def fixture_download_allowed(value):
    if not isinstance(value, str) or len(value) > 2048:
        return False
    parts = urlsplit(value)
    path = unquote(parts.path).split("/")
    return (parts.scheme == "https" and parts.hostname == "github.com"
            and not any((parts.username, parts.password, parts.port, parts.query, parts.fragment))
            and "%2f" not in parts.path.lower() and "%5c" not in parts.path.lower()
            and "\\" not in unquote(parts.path)
            and len(path) == 7 and path[1:5] == ["Skoodie", "mxgram", "releases", "download"]
            and re.fullmatch(r"[A-Za-z0-9._-]{1,128}", path[5]) is not None
            and path[5] not in (".", "..") and path[6].lower().endswith(".ipa"))


class UpdateFixtureTests(unittest.TestCase):
    def test_version_vectors_cover_numeric_order_and_unknown_formats(self):
        for case in VERSIONS:
            with self.subTest(case=case):
                self.assertEqual(reference_order(case["installed"], case["available"]), case["order"])
        self.assertTrue(any(case["order"] == -1 for case in VERSIONS))
        self.assertTrue(any(case["order"] == 1 for case in VERSIONS))
        self.assertTrue(any(case["order"] == 0 for case in VERSIONS))
        self.assertTrue(any(case["order"] is None for case in VERSIONS))

    def test_feed_fixtures_cover_missing_fields_and_unsafe_links(self):
        for case in FEEDS:
            with self.subTest(case=case["name"]):
                feed = case["feed"]
                apps = feed.get("apps") if isinstance(feed, dict) else None
                app = apps[0] if isinstance(apps, list) and apps else None
                valid = (isinstance(app, dict) and app.get("bundleIdentifier") == "app.swiftgram.ios"
                         and valid_version(app.get("version")))
                self.assertEqual(valid, case["valid"])
                self.assertEqual(bool(valid and fixture_download_allowed(app.get("downloadURL"))),
                                 case["download"])

    def test_production_c_comparator_with_fixture_vectors(self):
        compiler = next((shutil.which(name) for name in ("cc", "clang", "gcc") if shutil.which(name)), None)
        if not compiler:
            self.skipTest("No C compiler; production comparator needs native/macOS validation")

        def literal(value):
            if value is None:
                return "NULL"
            return '"' + "".join("\\%03o" % byte for byte in value.encode("utf-8")) + '"'

        checks = []
        for index, case in enumerate(VERSIONS, start=1):
            left, right = literal(case["installed"]), literal(case["available"])
            valid, order = case["order"] is not None, case["order"] or 0
            checks.append(f"order = 42; valid = MxCompareReleaseVersions({left}, {right}, &order); "
                          f"if (valid != {int(valid)} || (valid && order != {order})) return {index};")
        program = '#include "MxUpdateVersion.h"\nint main(void) { int order, valid;\n'
        program += "\n".join(checks) + "\nreturn 0; }\n"
        with tempfile.TemporaryDirectory(prefix="mx84-version-") as directory:
            temp = Path(directory)
            source = temp / "versions.c"
            output = temp / "versions.exe"
            source.write_text(program, encoding="utf-8")
            subprocess.run([compiler, "-std=c99", "-Wall", "-Werror", "-I", str(UI), str(source),
                            "-o", str(output)], check=True, capture_output=True, text=True, timeout=30)
            result = subprocess.run([str(output)], capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, "Native comparator failed vector " + str(result.returncode))


class UpdateSourceContractTests(unittest.TestCase):
    def test_main_menu_and_search_share_explicit_update_route(self):
        main = (UI / "Mx.m").read_text(encoding="utf-8")
        menu = (UI / "MxMenu.inc").read_text(encoding="utf-8")
        self.assertIn("MXSafeMode, MXUpdates", menu)  # Existing route values remain stable.
        self.assertEqual(menu.count("@(MXUpdates)"), 1)
        route = main.split("case MXUpdates:", 1)[1].split("default:", 1)[0]
        self.assertIn("[self.view endEditing:YES]", route)
        self.assertIn("MxPresentUpdateChecker(self)", route)
        self.assertIn("return;", route)
        catalog = main.split("- (NSArray<NSDictionary *> *)allSearchableEntries", 1)[1].split(
            "- (void)rebuildSearchResults", 1)[0]
        self.assertIn('@"action": @"checkUpdates"', catalog)
        self.assertIn('TGLoc(@"MX_UPDATES_TITLE")', catalog)
        self.assertIn('isEqualToString:@"checkUpdates"', main)
        self.assertIn("openMenuRoute:MXUpdates", main)
        self.assertEqual(main.count("MxPresentUpdateChecker(self)"), 1)
        self.assertIn("if (route == MXAll) [self fetchAnnouncement]", main)

    def test_new_strings_exist_in_bundled_and_embedded_ru_en(self):
        main = (UI / "Mx.m").read_text(encoding="utf-8")
        menu = (UI / "MxMenu.inc").read_text(encoding="utf-8")
        keys = set(re.findall(r'@"(MX_UPDATES_[A-Z_]+)"', SOURCE + main + menu))
        self.assertEqual(len(keys), 19)
        embedded = (UI / "EmbeddedLangs.h").read_text(encoding="utf-8")
        for language in ("en", "ru"):
            strings = (ROOT / f"Mx.bundle/{language}.lproj/Localizable.strings").read_text(encoding="utf-8")
            branch = embedded.split(f'if ([code isEqualToString:@"{language}"])', 1)[1].split("};", 1)[0]
            for key in keys:
                with self.subTest(language=language, key=key):
                    values = re.findall(rf'"{key}"\s*=\s*"([^"\n]+)";', strings)
                    self.assertEqual(len(values), 1)
                    self.assertIn(f'@"{key}": @"{values[0]}"', branch)

    def test_footer_and_diagnostics_share_build_metadata(self):
        main = (UI / "Mx.m").read_text(encoding="utf-8")
        self.assertIn('#import "MxBuildInfo.h"', main)
        self.assertNotIn('kMxTweakVersion = @"1.2.0"', main)
        self.assertGreaterEqual(main.count("MxBuildDisplayVersion()"), 3)
        footer = main.split("- (void)setupFooterView", 1)[1].split("- (void)", 1)[0]
        self.assertIn("MxBuildDisplayVersion()", footer)

    def test_only_explicit_presentation_or_retry_starts_request(self):
        self.assertEqual(SOURCE.count("dataTaskWithRequest:"), 1)
        self.assertIn("if (self.task || !self.view.window) return", SOURCE)
        load = SOURCE.split("- (void)viewDidLoad", 1)[1].split("- (void)viewDidDisappear", 1)[0]
        self.assertNotIn("mxBeginCheck]", load)
        self.assertNotIn("dataTaskWithRequest:", load)
        self.assertNotIn("NSTimer", SOURCE)
        self.assertNotIn("%ctor", SOURCE)
        self.assertIn("action:@selector(mxBeginCheck)", SOURCE)
        self.assertIn("completion:^{ [checker mxBeginCheck]; }", SOURCE)
        self.assertIn("MxActiveUpdateController", SOURCE)

    def test_feed_request_is_fixed_bounded_and_ephemeral(self):
        self.assertIn('https://raw.githubusercontent.com/Skoodie/mxgram/main/repo.json', SOURCE)
        self.assertIn("256 * 1024", SOURCE)
        self.assertIn("configuration.timeoutIntervalForRequest = 8", SOURCE)
        self.assertIn("configuration.timeoutIntervalForResource = 12", SOURCE)
        self.assertIn("configuration.waitsForConnectivity = NO", SOURCE)
        self.assertIn("NSURLSessionConfiguration.ephemeralSessionConfiguration", SOURCE)
        self.assertIn("configuration.URLCache = nil", SOURCE)
        self.assertIn("configuration.HTTPCookieStorage = nil", SOURCE)
        self.assertIn("data.length > MxUpdateFeedByteLimit - self.receivedData.length", SOURCE)
        response = SOURCE.split("didReceiveResponse:", 1)[1].split("didReceiveData:", 1)[0]
        self.assertIn("statusCode] == 200", response)
        self.assertIn("response.expectedContentLength <=", response)
        self.assertIn("isEqualToString:MxUpdateFeedURL", response)
        self.assertIn("if (dataTask != self.task)", response)
        self.assertLess(response.index("if (dataTask != self.task)"), response.index("self.requestRejected = YES"))
        redirect = SOURCE.split("willPerformHTTPRedirection:", 1)[1].split("didReceiveResponse:", 1)[0]
        self.assertIn("completionHandler(nil)", redirect)
        self.assertNotIn("didReceiveChallenge", SOURCE)  # use platform certificate/hostname trust

    def test_feed_validates_types_bundle_and_numeric_version(self):
        parse = SOURCE.split("static NSDictionary *MxUpdateParseFeed", 1)[1].split("@interface", 1)[0]
        for token in ("NSJSONSerialization", "NSDictionary.class", "NSArray.class", "[apps count] == 0",
                      'app[@"bundleIdentifier"]', 'isEqual:@"app.swiftgram.ios"',
                      "MxReleaseVersionIsValid(versionBytes)", "!versionBytes",
                      "strlen(versionBytes) != version.length"):
            self.assertIn(token, parse)

    def test_cancel_and_generation_reject_late_screen_callbacks(self):
        self.assertIn("[super viewDidDisappear:animated];\n    [self mxCancel]", SOURCE)
        cancel = SOURCE.split("- (void)mxCancel {", 1)[1].split("- (void)mxClose", 1)[0]
        self.assertIn("self.generation++", cancel)
        self.assertIn("[self.task cancel]", cancel)
        self.assertIn("[self.session invalidateAndCancel]", cancel)
        self.assertIn("generation != strongSelf.generation", SOURCE)
        self.assertIn("!strongSelf.view.window", SOURCE)
        self.assertIn("delegateQueue:NSOperationQueue.mainQueue", SOURCE)
        self.assertIn("dispatch_get_global_queue(QOS_CLASS_UTILITY", SOURCE)
        self.assertIn("dispatch_get_main_queue()", SOURCE)

    def test_unknown_release_metadata_never_uses_host_or_tweak_scale(self):
        build_header = (UI / "MxBuildInfo.h").read_text(encoding="utf-8")
        build = (UI / "MxBuildInfo.m").read_text(encoding="utf-8")
        self.assertIn('#define MX_RELEASE_VERSION ""', build_header)
        self.assertIn("MxReleaseVersionIsValid(MX_RELEASE_VERSION) ? @MX_RELEASE_VERSION : nil", build)
        self.assertNotIn('@"CFBundleVersion"', SOURCE + build)
        self.assertNotIn('@"CFBundleShortVersionString"', SOURCE + build)
        self.assertIn("MxBuildReleaseVersion()", SOURCE)
        self.assertIn("MX_UPDATES_UNKNOWN", SOURCE)
        self.assertIn("order == 0", SOURCE)
        self.assertIn("MX_UPDATES_OLDER", SOURCE)
        self.assertIn("BOOL offerRelease = !comparable || order < 0", SOURCE)
        self.assertIn("self.downloadButton.hidden = !offerRelease", SOURCE)

    def test_release_links_only_open_on_separate_button_actions(self):
        self.assertEqual(SOURCE.count("openURL:url"), 2)
        release = SOURCE.split("- (void)mxOpenRelease {", 1)[1].split("@end", 1)[0]
        self.assertEqual(release.count("openURL:url"), 2)
        self.assertIn("MxUpdateDownloadURL([self.feed", release)
        validator = SOURCE.split("static NSURL *MxUpdateDownloadURL", 1)[1].split("static NSDictionary", 1)[0]
        for token in ('@"https"', '@"github.com"', '@"Skoodie"', '@"mxgram"', '@"download"',
                      '@"ipa"', "parts.user", "parts.password", "parts.port", "parts.query", "parts.fragment",
                      '@"%2f"', '@"%5c"'):
            self.assertIn(token, validator)
        self.assertIn("MX_UPDATES_ALL_RELEASES", SOURCE)

    def test_result_has_error_retry_notes_and_release_date(self):
        for key in ("MX_UPDATES_ERROR", "MX_UPDATES_TIMEOUT", "MX_UPDATES_INVALID_FEED", "MX_UPDATES_RETRY",
                    "MX_UPDATES_RELEASE_DATE", "MX_UPDATES_NO_NOTES", "MX_UPDATES_AVAILABLE",
                    "MX_UPDATES_LATEST", "MX_UPDATES_UNKNOWN", "MX_UPDATES_OLDER"):
            self.assertIn(key, SOURCE)
        self.assertIn("NSISO8601DateFormatter", SOURCE)
        self.assertIn("self.detailsLabel.numberOfLines = 0", SOURCE)
        self.assertIn("adjustsFontForContentSizeCategory = YES", SOURCE)
        self.assertIn("mxProtectMenuController(navigation)", SOURCE)
        self.assertIn("[[MxContentSheetNavigationController alloc] initWithRootViewController:checker]", SOURCE)

    def test_public_helpers_have_objcxx_c_linkage(self):
        for name in ("MxBuildInfo.h", "MxUpdateChecker.h"):
            header = (UI / name).read_text(encoding="utf-8")
            self.assertIn("#ifdef __cplusplus", header)
            self.assertIn('extern "C" {', header)


if __name__ == "__main__":
    unittest.main()
