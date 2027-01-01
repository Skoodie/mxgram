"""MX81 follow-up: owner-path models and optional, offline IPA byte checks.

No test invokes Swift, reads a device database, or certifies a runtime ABI bridge.
Set MX81_IPA_PATH to the supplied local IPA to verify the new static observations.
"""
import hashlib
import json
import os
from pathlib import Path
import re
import struct
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[1]
FIXTURE = ROOT / 'tests/fixtures/mx81_nse_boundary.json'
UINT64_MAX = (1 << 64) - 1


def owner_from_media_path_model(path, container_root, mapping):
    """Candidate lexical contract ONLY; does not fetch/validate a live MediaBox."""
    if not all(isinstance(value, str) and value.startswith('/') and
               len(value) <= 4096 and '\0' not in value
               for value in (path, container_root)):
        return None
    parts, base = path.split('/')[1:], container_root.split('/')[1:]
    if any(part in ('', '.', '..') for part in parts + base):
        return None
    if parts[:len(base)] != base:
        return None
    suffix = parts[len(base):]
    if len(suffix) != 4 or suffix[0] != 'telegram-data' or suffix[2:] != ['postbox', 'media']:
        return None
    match = re.fullmatch(r'account-([1-9][0-9]{0,19})', suffix[1], flags=re.ASCII)
    if not match:
        return None
    unsigned = int(match.group(1))
    if unsigned > UINT64_MAX:
        return None
    record = unsigned if unsigned < (1 << 63) else unsigned - (1 << 64)
    user = mapping.get(str(record))
    # Booleans/fractions/strings are not identity evidence in this stricter model.
    if type(user) is not int or not 0 < user < (1 << 63):
        return None
    return record, user


def macho_arm64_layout(blob):
    """Small offline reader, deliberately limited to this thin arm64 Mach-O."""
    if len(blob) < 32:
        raise ValueError('truncated header')
    magic, cpu, _, _, commands, command_bytes, _, _ = struct.unpack_from('<8I', blob)
    if magic != 0xFEEDFACF or cpu != 0x0100000C:
        raise ValueError('not thin little-endian arm64')
    end = 32 + command_bytes
    if end > len(blob) or commands > command_bytes // 8:
        raise ValueError('invalid load-command bounds')
    cursor, uuid, segments = 32, None, []
    for _ in range(commands):
        if cursor + 8 > end:
            raise ValueError('truncated command')
        command, size = struct.unpack_from('<II', blob, cursor)
        if size < 8 or size % 4 or cursor + size > end:
            raise ValueError('invalid command size')
        if command == 0x1B:
            if size < 24:
                raise ValueError('truncated UUID')
            uuid = blob[cursor + 8:cursor + 24].hex()
        elif command == 0x19:
            if size < 72:
                raise ValueError('truncated segment')
            address, virtual_size, offset, file_size = struct.unpack_from('<4Q', blob, cursor + 24)
            if offset + file_size > len(blob):
                raise ValueError('segment outside file')
            segments.append((address, virtual_size, offset, file_size))
        elif command == 0x2C:
            if size < 24 or struct.unpack_from('<I', blob, cursor + 16)[0] != 0:
                raise ValueError('encrypted or truncated image; do not inspect')
        cursor += size
    if cursor != end or uuid is None or not segments:
        raise ValueError('incomplete image layout')
    return uuid, segments


def observed_bytes(blob, segments, address, size):
    if size <= 0:
        raise ValueError('empty observation')
    for base, virtual_size, offset, file_size in segments:
        delta = address - base
        if 0 <= delta and delta + size <= min(virtual_size, file_size):
            return blob[offset + delta:offset + delta + size]
    raise ValueError('observation outside file-backed segment')


class MX81OwnerBoundaryTests(unittest.TestCase):
    container = '/fixture/group'

    def path(self, number):
        return f'{self.container}/telegram-data/account-{number}/postbox/media'

    def test_positive_and_signed_bit_pattern_mapping(self):
        for record in (1, 47, (1 << 63) - 1, -(1 << 63), -9, -1):
            unsigned = record % (1 << 64)
            with self.subTest(record=record):
                self.assertEqual(owner_from_media_path_model(self.path(unsigned), self.container,
                                                            {str(record): 100}), (record, 100))

    def test_negative_record_does_not_use_unsigned_mapping_key(self):
        self.assertIsNone(owner_from_media_path_model(self.path(UINT64_MAX), self.container,
                                                     {str(UINT64_MAX): 100}))
        self.assertEqual(owner_from_media_path_model(self.path(UINT64_MAX), self.container,
                                                    {'-1': 200}), (-1, 200))

    def test_missing_owner_does_not_borrow_active_account(self):
        for mapping in ({}, {'active': 100}, {'last': 100}, {'8': 100},
                        {'7': 0}, {'7': -1}, {'7': True}, {'7': '100'}, {'7': 1.5}):
            with self.subTest(mapping=mapping):
                self.assertIsNone(owner_from_media_path_model(self.path(7), self.container, mapping))

    def test_noncanonical_or_out_of_range_record_is_rejected(self):
        for token in ('0', '00', '07', '-7', '+7', '7x', '7.0', ' 7', '٧',
                      str(1 << 64), '9' * 80):
            with self.subTest(token=token):
                self.assertIsNone(owner_from_media_path_model(self.path(token), self.container,
                                                             {'7': 100, '-1': 100}))

    def test_wrong_container_shape_and_traversal_are_rejected(self):
        correct = self.path(7)
        invalid = (correct.replace('/group/', '/group-other/'),
                   correct.replace('/postbox/media', '/media'), correct + '/extra',
                   correct.replace('/telegram-data/', '/account-8/telegram-data/'),
                   correct.replace('/postbox/', '/postbox/../postbox/'),
                   correct.replace('/postbox/', '/postbox/./'),
                   correct.replace('/postbox/', '//postbox/'),
                   correct.replace('/postbox/', '/Postbox/'), correct + '\0',
                   correct.removeprefix('/'))
        for path in invalid:
            with self.subTest(path=path):
                self.assertIsNone(owner_from_media_path_model(path, self.container, {'7': 100}))

    def test_existing_mapping_is_synced_to_app_group(self):
        source = (ROOT / 'Sources/tgapi/SideloadAppGroupFix.xm').read_text(encoding='utf-8')
        sync = source[source.index('void mxSyncSettingsToSharedGroup(void)'):]
        self.assertIn('id accMap = [std objectForKey:@"MxAccountMappingTable"]', sync)
        self.assertIn('[shared setObject:accMap forKey:@"MxAccountMappingTable"]', sync)
        self.assertIn('[shared removeObjectForKey:@"MxAccountMappingTable"]', sync)
        self.assertIn('mxSharedAppGroupDefaults()', sync)

    def test_no_followup_enables_a_runtime_bridge(self):
        source = (ROOT / 'Sources/tgapi/NSENotificationCache.xm').read_text(encoding='utf-8')
        guard = source[source.index('static NSString *mxNSEPreDeleteDisabledReason('):
                       source.index('static void mxNSERecordDiagEx(')]
        self.assertIn('reason = @"abi_owner_unverified"', guard)
        for forbidden in ('swiftcall', 'swift_context', 'unsafeBitCast', '%hookf',
                          'MSHookFunction', 'getMessage(', 'basePathSSvg', 'MessageC4textSSvg'):
            self.assertNotIn(forbidden, source)

    def test_fixture_is_observation_only_and_contains_new_targets(self):
        fixture = json.loads(FIXTURE.read_text(encoding='utf-8'))
        self.assertIn('not a runtime guard', fixture['scope'])
        labels = {entry['label'] for image in fixture['images'] for entry in image['slices']}
        self.assertTrue({'message_text_getter', 'mediabox_basePath_getter',
                         'accountRecordIdPathName', 'getter_to_nsstring_existing_caller'} <= labels)
        for image in fixture['images']:
            for entry in image['slices']:
                self.assertTrue(bytes.fromhex(entry['expected_hex']))


class MX81OfflineIPAObservations(unittest.TestCase):
    @unittest.skipUnless(os.environ.get('MX81_IPA_PATH'), 'Set MX81_IPA_PATH for offline supplied-IPA checks')
    def test_new_owner_and_text_observations_match_supplied_ipa(self):
        fixture = json.loads(FIXTURE.read_text(encoding='utf-8'))
        with zipfile.ZipFile(os.environ['MX81_IPA_PATH']) as ipa:
            for image in fixture['images']:
                with self.subTest(image=image['ipa_path']):
                    info = ipa.getinfo(image['ipa_path'])
                    self.assertLessEqual(info.file_size, 32 * 1024 * 1024)
                    blob = ipa.read(info)
                    uuid, segments = macho_arm64_layout(blob)
                    self.assertEqual(hashlib.sha256(blob).hexdigest(), image['sha256'])
                    self.assertEqual(uuid, image['uuid'])
                    for entry in image['slices']:
                        expected = bytes.fromhex(entry['expected_hex'])
                        with self.subTest(observation=entry['label']):
                            self.assertEqual(observed_bytes(blob, segments, int(entry['va'], 16),
                                                            len(expected)), expected)

    def test_offline_reader_rejects_truncated_and_non_macho_data(self):
        for blob in (b'', b'not executable' * 8,
                     struct.pack('<8I', 0xFEEDFACF, 0x0100000C, 0, 2, 1, 100, 0, 0)):
            with self.subTest(length=len(blob)):
                with self.assertRaises(ValueError):
                    macho_arm64_layout(blob)


class MX81CompileOnlySwiftCallingConvention(unittest.TestCase):
    @unittest.skipUnless(os.environ.get('MX81_ZIG_EXE'), 'Set MX81_ZIG_EXE for optional arm64 Clang lowering check')
    def test_freestanding_swiftcall_lowering(self):
        # This cross-compiles synthetic callbacks. No Apple/Swift code is linked
        # or executed; successful lowering does not certify the production ABI.
        import subprocess
        import tempfile
        compiler = os.environ['MX81_ZIG_EXE']
        source = ROOT / 'tests/fixtures/mx81_swiftcall_probe.c'
        with tempfile.TemporaryDirectory(prefix='mx81-swiftcall-') as directory:
            work = Path(directory)
            env = dict(os.environ, ZIG_GLOBAL_CACHE_DIR=str(work / 'global-cache'),
                       ZIG_LOCAL_CACHE_DIR=str(work / 'local-cache'))
            common = [compiler, 'cc', '-target', 'aarch64-ios.14.0',
                      '-ffreestanding', '-fno-stack-protector', '-O2', '-g0', '-Wall', '-Wextra', '-Werror',
                      '-S', str(source)]
            assembly, llvm = work / 'probe.s', work / 'probe.ll'
            subprocess.run(common + ['-o', str(assembly)], env=env, cwd=work,
                           check=True, capture_output=True, text=True, timeout=60)
            subprocess.run(common + ['-emit-llvm', '-o', str(llvm)], env=env, cwd=work,
                           check=True, capture_output=True, text=True, timeout=60)
            ir, asm = llvm.read_text(encoding='utf-8'), assembly.read_text(encoding='utf-8')
            self.assertRegex(ir, r'call swiftcc ptr .*\(i32 .*i64 .*i64 .*ptr .*swiftself')
            self.assertRegex(ir, r'call swiftcc \{ i64, i64 \} .*\(ptr .*swiftself')
            self.assertRegex(ir, r'define swiftcc void @candidate_replacement\(')
            candidate = re.search(r'define swiftcc void @candidate_replacement\(([^\n]*)\)[^{]*\{(.*?)^}',
                                  ir, flags=re.DOTALL | re.MULTILINE)
            self.assertIsNotNone(candidate)
            incoming = re.findall(r'%[A-Za-z0-9_.]+', candidate.group(1))
            self.assertEqual(len(incoming), 6)
            forwarded = re.search(r'call swiftcc void [^(]+\(([^\n]*)\)', candidate.group(2))
            self.assertIsNotNone(forwarded)
            self.assertEqual(re.findall(r'%[A-Za-z0-9_.]+', forwarded.group(1)), incoming)
            self.assertNotIn('sret(', ir)
            self.assertRegex(ir, r'call swiftcc ptr .*\(i64 .*i64 ')
            self.assertRegex(asm, r'\.build_version\s+ios, 14, 0')
            read = asm[asm.index('_probe_read:'):asm.index('_probe_getter:')]
            self.assertRegex(read, r'mov\s+x20, x1')
            self.assertRegex(read, r'blr\s+x[0-9]+')
            self.assertRegex(read, r'ldp\s+x20, x19')
            replacement = asm[asm.index('_candidate_replacement:'):]
            self.assertLess(replacement.index('_observer'), replacement.index('_orig_delete'))
            for register in range(6):
                self.assertRegex(replacement, rf'mov\s+x{register}, x[0-9]+')

if __name__ == '__main__':
    unittest.main()
