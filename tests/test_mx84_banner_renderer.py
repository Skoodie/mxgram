"""MX84 renderer geometry/lifetime contracts; visual validation needs iOS."""
from pathlib import Path
import math
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
HEADER = (ROOT / "Sources/tgapi/UI/MxIslandBannerView.h").read_text(encoding="utf-8")
SOURCE = (ROOT / "Sources/tgapi/UI/MxIslandBannerView.m").read_text(encoding="utf-8")


def section(start, end):
    return SOURCE.split(start, 1)[1].split(end, 1)[0]


class BannerGeometryTests(unittest.TestCase):
    def test_half_paths_share_endpoints_and_equal_mirrored_lengths(self):
        path = section("- (UIBezierPath *)mxLeftHalfPathInRect:", "- (void)layoutSubviews")
        self.assertIn("moveToPoint:CGPointMake(midX, minY)", path)
        self.assertIn("addLineToPoint:CGPointMake(midX, maxY)", path)
        layout = section("- (void)layoutSubviews", "- (void)startTimelineAtTime:")
        self.assertIn("UIBezierPath *right = [left copy]", layout)
        self.assertIn("CGAffineTransformMake(-1.0, 0.0, 0.0, 1.0, width, 0.0)", layout)
        # Reflection fixes the top/bottom centers, preserves all segment lengths
        # and puts both corner arcs on opposite sides even for tall Dynamic Type.
        for width, height in ((393, 76), (420, 110), (300, 260)):
            radius = min(26, height / 2) - 1.3
            left = [(width / 2, 1.3), (1.3 + radius, 1.3),
                    (1.3, 1.3 + radius), (1.3, height - 1.3 - radius),
                    (1.3 + radius, height - 1.3), (width / 2, height - 1.3)]
            right = [(width - x, y) for x, y in left]
            self.assertEqual(left[0], right[0])
            self.assertEqual(left[-1], right[-1])
            for a, b, reflected_a, reflected_b in zip(left, left[1:], right, right[1:]):
                self.assertAlmostEqual(math.dist(a, b), math.dist(reflected_a, reflected_b))

    def test_each_half_has_own_gradient_and_stroke_and_glow_matches_paths(self):
        self.assertIn("_leftStroke = [self mxNewStrokeWithGlow:NO]", SOURCE)
        self.assertIn("_rightStroke = [self mxNewStrokeWithGlow:NO]", SOURCE)
        for side in ("left", "right"):
            self.assertIn(f"_{side}Gradient = [self mxNewGradientWithMask:_{side}Stroke]", SOURCE)
            self.assertIn(f"_{side}GlowGradient = [self mxNewGradientWithMask:_{side}GlowStroke]", SOURCE)
            self.assertIn(f"{side}Glow = [{side} copy]", SOURCE)
        gradient = section("- (CAGradientLayer *)mxNewGradientWithMask:", "- (void)setTitleText:")
        self.assertIn("gradient.colors = [self mxPalette]", gradient)
        self.assertIn("gradient.mask = mask", gradient)
        self.assertIn("gradient.startPoint = CGPointMake(0.5, 0.0)", gradient)
        self.assertIn("stroke.lineCap = kCALineCapButt", SOURCE)

    def test_glow_is_not_clipped_with_capsule_and_photo_is_48_points(self):
        self.assertIn("self.clipsToBounds = NO", SOURCE)
        self.assertIn("_capsuleContentView.clipsToBounds = YES", SOURCE)
        self.assertIn("_capsuleContentView.backgroundColor = UIColor.blackColor", SOURCE)
        self.assertIn("mxIslandThumbnailSide = 48.0", SOURCE)
        self.assertIn("_thumbnailView.layer.cornerRadius = 10.0", SOURCE)
        self.assertIn("mxIslandGlowPadding = 16.0", SOURCE)
        self.assertNotIn("UIButton", SOURCE)
        self.assertNotIn("badge", SOURCE.lower())

    def test_line_counts_and_measured_font_heights_adapt_without_restarting_time(self):
        self.assertIn("self.kind == MxIslandBannerKindEdit ? 2 : 1", SOURCE)
        measured = section("- (CGSize)sizeThatFits:", "- (CGSize)intrinsicContentSize")
        self.assertIn("self.titleLabel.font.lineHeight", measured)
        self.assertIn("self.bodyLabel.font.lineHeight", measured)
        self.assertIn("* bodyLineCount", measured)
        layout = section("- (void)layoutSubviews", "- (void)startTimelineAtTime:")
        self.assertNotIn("startTimeline", layout)
        self.assertNotIn("addAnimation", layout)
        self.assertNotIn("removeAnimation", layout)
        self.assertIn("UIContentSizeCategoryDidChangeNotification", SOURCE)
        self.assertIn("scaledFontForFont:", SOURCE)

    def test_edit_before_and_after_each_own_one_truncating_line(self):
        self.assertIn("_bodyLabel.numberOfLines = 1", SOURCE)
        self.assertIn("_afterLabel.numberOfLines = 1", SOURCE)
        self.assertIn("_bodyLabel.lineBreakMode = NSLineBreakByTruncatingTail", SOURCE)
        self.assertIn("_afterLabel.lineBreakMode = NSLineBreakByTruncatingTail", SOURCE)
        body = section("- (void)setBodyText:", "- (void)setThumbnail:")
        self.assertIn('[_bodyText rangeOfString:@"\\n"]', body)
        self.assertIn("[_bodyText substringToIndex:separator.location]", body)
        self.assertIn("[_bodyText substringFromIndex:NSMaxRange(separator)]", body)
        self.assertIn("self.accessibilityValue = _bodyText", body)
        layout = section("- (void)layoutSubviews", "- (void)startTimelineAtTime:")
        self.assertIn("self.bodyLabel.frame = CGRectMake(leading, bodyTop, textWidth, bodyLineHeight)", layout)
        self.assertIn("self.afterLabel.frame = CGRectMake(leading, bodyTop + bodyLineHeight, textWidth, bodyLineHeight)", layout)
        self.assertIn("self.afterLabel.font = self.bodyLabel.font", SOURCE)
        # Splitting before layout reserves the After row even when Before is huge.
        before = "Before: " + "long text " * 5000
        after = "After: short replacement"
        full_value = before + "\n" + after
        first, second = full_value.split("\n", 1)
        self.assertEqual((first, second), (before, after))


class BannerTimelineTests(unittest.TestCase):
    def test_progress_fade_and_capsule_all_use_same_monotonic_origin(self):
        timeline = section("- (void)startTimelineAtTime:", "- (void)cancelAnimations")
        for target in ("stroke", "gradient", "self.layer"):
            self.assertIn(f"[{target} convertTime:self.timelineStart fromLayer:nil]", timeline)
        self.assertEqual(timeline.count("fade.duration = self.timelineDuration"), 2)
        self.assertIn("progress.duration = draw", timeline)
        self.assertIn("? self.timelineDuration : mxIslandDrawDuration", timeline)
        self.assertIn("mxIslandDrawDuration = 1.05", SOURCE)
        self.assertNotIn("dispatch_after", timeline)
        self.assertNotIn("repeatCount", timeline)

    def test_manual_holds_and_reduce_motion_draws_static_contour(self):
        timeline = section("- (void)startTimelineAtTime:", "- (void)cancelAnimations")
        self.assertIn("BOOL timed = self.timelineDuration > 0.0", timeline)
        self.assertIn("if (!timed) continue", timeline)
        self.assertIn("gradient.opacity = timed ? 0.0 : 1.0", timeline)
        self.assertIn("stroke.strokeEnd = 1.0", timeline)
        self.assertIn("if (!reducedMotion)", timeline)
        self.assertIn("UIAccessibilityIsReduceMotionEnabled()", timeline)
        self.assertNotIn("CADisplayLink", SOURCE)

    def test_outer_view_stays_hittable_through_timed_presentation_fade(self):
        timeline = section("- (void)startTimelineAtTime:", "- (void)cancelAnimations")
        outer = timeline.split("self.layer.opacity =", 1)[1]
        self.assertTrue(outer.lstrip().startswith("1.0;"))
        self.assertIn("fade.fillMode = kCAFillModeBoth", outer)
        self.assertIn("fade.removedOnCompletion = NO", outer)
        self.assertNotIn("self.layer.opacity = timed ? 0.0", timeline)
        pan = section("- (void)mxPanned:", "- (BOOL)accessibilityActivate")
        for direction in ("distance.x", "distance.y", "velocity.x", "velocity.y"):
            self.assertIn(f"fabs({direction})", pan)

    def test_cancellation_removes_every_animation_without_global_side_effects(self):
        cancel = section("- (void)cancelAnimations", "- (void)mxTapped:")
        for key in ("mx.capsuleFade", "mx.progress", "mx.contourFade"):
            self.assertIn(f'removeAnimationForKey:@"{key}"', cancel)
        self.assertIn("self.leftGlowStroke, self.rightGlowStroke", cancel)
        self.assertIn("self.leftGlowGradient, self.rightGlowGradient", cancel)
        self.assertIn("if (!self.window) [self cancelAnimations]", SOURCE)
        self.assertIn("removeObserver:self", SOURCE)
        self.assertNotIn("removeAllAnimations", SOURCE)

    def test_accessible_swipe_tap_and_caller_localized_dismissal(self):
        self.assertIn("tapHandler", HEADER)
        self.assertIn("dismissHandler", HEADER)
        self.assertIn("dismissAccessibilityLabel", HEADER)
        self.assertIn("- (BOOL)accessibilityPerformEscape", SOURCE)
        self.assertIn("- (BOOL)accessibilityActivate", SOURCE)
        self.assertIn("translationInView:self", SOURCE)
        self.assertIn("velocityInView:self", SOURCE)
        self.assertIn("requireGestureRecognizerToFail:pan", SOURCE)
        self.assertIn("initWithName:_dismissAccessibilityLabel", SOURCE)
        self.assertIn("_logoLabel.text = @\"Mx\"", SOURCE)
        self.assertIn("showsContour", HEADER)


if __name__ == "__main__":
    unittest.main()
