"""Regression tests for Stage 0 audit fixes (MX-03, MX-04, MX-09, MX-11, MX-14, MX-24)."""
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / "Sources" / "tgapi"


class TestAuditStage0Fixes(unittest.TestCase):
    def test_buffer_empty_data_safe(self):
        buf = (ROOT / "api_sources" / "Buffer.swift").read_text(encoding="utf-8")
        self.assertNotIn("stringBuffer.appendBytes(bytes.baseAddress!, length: UInt(bytes.count))", buf)
        self.assertNotIn("self.appendBytes(bytes.baseAddress!, length: UInt(bytes.count))", buf)
        self.assertNotIn("buffer.appendBytes((self.buffer.data?.advanced(by: Int(self.offset)))!", buf)
        self.assertIn("if let base = bytes.baseAddress, bytes.count > 0", buf)
        self.assertIn("guard let base = self.buffer.data else", buf)

    def test_read_encrypted_history_fid_layer_236(self):
        consts = (ROOT / "Constants.h").read_text(encoding="utf-8")
        self.assertIn("#define kMessagesReadEncryptedHistory 2135648522", consts)
        self.assertNotIn("2135648666", consts)

    def test_decompress_gzip_bounded_and_checks_stream_end(self):
        logger = (ROOT / "Logger" / "Logger.m").read_text(encoding="utf-8")
        self.assertIn("kMaxDecompressedBytes = 64 * 1024 * 1024", logger)
        self.assertIn("if (ret == Z_STREAM_END)", logger)
        self.assertIn("strm.avail_in == prevIn", logger)
        self.assertIn("ok && result.length > 0", logger)

    def test_neutralize_payload_has_depth_limit_and_hooks_guards(self):
        hooks = (ROOT / "Hooks.xm").read_text(encoding="utf-8")
        self.assertIn("depth > 4", hooks)
        self.assertIn("depth + 1", hooks)
        self.assertIn("kShowPeerInfo", hooks)
        self.assertIn("if (payload.length < 4)", hooks)
        self.assertIn("request.responseParser ? request.responseParser(request.fakeData) : nil", hooks)

    def test_photo_size_spec_whitelist_and_prefix_check(self):
        swift = (ROOT / "TLParser.swift").read_text(encoding="utf-8")
        self.assertIn("isSafePhotoSizeSpec", swift)
        self.assertIn("standardizedFileURL.path.hasPrefix(basePath)", swift)

    def test_layer_236_tl_flag_masks_and_ttl_indicator(self):
        swift = (ROOT / "TLParser.swift").read_text(encoding="utf-8")
        # Channel: only bit 27 cleared, not broadcast (bit 5) or flags2.16
        self.assertIn("newFlags &= ~(1 << 27)", swift)
        self.assertNotIn("let mask: Int32 = ~( (1 << 16) | (1 << 27) | (1 << 5) )", swift)
        # Message: only bit 26 cleared, not post (bit 14) or flags2
        self.assertIn("newFlags &= ~(1 << 26)", swift)
        self.assertNotIn("let mask: Int32 = ~( (1 << 14) | (1 << 26) )", swift)
        # Full chat left untouched
        self.assertNotIn("let mask: Int32 = ~( (1 << 10) | (1 << 27) | (1 << 16) | (1 << 26) )", swift)
        # TTL media: only bit 2 cleared
        self.assertNotIn("data.flags & ~(1 << 2) & ~(1 << 3) & ~(1 << 5)", swift)
        self.assertNotIn("data.flags & ~(1 << 2) & ~(1 << 3)", swift)
        # TTL indicator: safe prefix removal and early guard
        self.assertIn("guard shouldApply else { return (message, entities) }", swift)
        self.assertNotIn("newMessageText.removeFirst(3)", swift)
        self.assertIn("newMessageText.removeFirst(oldPrefix.count)", swift)
        self.assertIn("mediaChanged", swift)

    def test_user_full_private_chat_noforwards_cleared(self):
        swift = (ROOT / "TLParser.swift").read_text(encoding="utf-8")
        self.assertIn("noforwards_my_enabled = flags2.23", swift)
        self.assertIn("let mask: Int32 = (1 << 23) | (1 << 24)", swift)
        self.assertIn("full.flags2 &= ~mask", swift)


if __name__ == "__main__":
    unittest.main()
