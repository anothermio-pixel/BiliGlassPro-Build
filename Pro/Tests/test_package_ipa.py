import hashlib
import plistlib
import struct
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

import package_ipa as pack


def fake_image(filetype, offset=512):
    # A tiny synthetic load-command area, section marker and stale signature.
    segment = bytearray(152)
    struct.pack_into('<II16sQQQQiiII', segment, 0, 0x19, 152, b'__TEXT', 0, 1024, 0, 1024, 0, 0, 1, 0)
    struct.pack_into('<I', segment, 72 + 48, offset)
    commands = bytes(segment) + struct.pack('<4I', pack.LC_CODE_SIGNATURE, 16, 960, 64)
    if filetype == 6:
        index = pack.load_command(pack.INSTALL_NAME)
        commands += struct.pack('<I', pack.LC_ID_DYLIB) + index[4:]
        commands += struct.pack('<6I', 0x32, 24, 2, 0x001a0000, 0x001a0000, 0)
    count = 4 if filetype == 6 else 2
    header = struct.pack('<8I', 0xfeedfacf, 0x0100000c, 0, filetype, count, len(commands), 0, 0)
    data = bytearray((header + commands).ljust(1024, b'\0'))
    data[offset:offset + 4] = b'TEST'
    return data


def original_plist():
    keys = ('CFBundleIdentifier', 'CFBundleShortVersionString', 'CFBundleVersion', 'CFBundleExecutable')
    return plistlib.dumps({**dict(zip(keys, pack.HOST)), 'UIDesignRequiresCompatibility': True, 'Other': 'keep'})


class PackagingTests(unittest.TestCase):
    def test_add_load_and_remove_stale_signature(self):
        data = fake_image(2)
        pack.rewrite_macho(data, 2, pack.LOAD_PATH)
        commands, _, boundary = pack.parse_macho(data, 2)
        self.assertEqual([cmd for cmd, _ in commands], [0x19, pack.LC_LOAD_DYLIB])
        self.assertEqual(pack.dylib_name(commands[1][1]), pack.LOAD_PATH)
        self.assertEqual(data[boundary:boundary + 4], b'TEST')
        with self.assertRaisesRegex(ValueError, 'already'):
            pack.rewrite_macho(data, 2, pack.LOAD_PATH)

    def test_refuse_insufficient_load_command_space(self):
        with self.assertRaisesRegex(ValueError, 'No room'):
            pack.rewrite_macho(fake_image(2, 204), 2, pack.LOAD_PATH)

    def test_plist_retains_identity_and_unrelated_fields(self):
        for value in (True, False):
            blob = plistlib.loads(pack.patched_plist(original_plist(), value))
            self.assertIs(blob['UIDesignRequiresCompatibility'], value)
            self.assertEqual(blob['Other'], 'keep')
        with self.assertRaisesRegex(ValueError, 'version'):
            pack.patched_plist(plistlib.dumps({'CFBundleVersion': 'other'}), False)

    def test_archive_rejects_path_aliases(self):
        for names in (['../bad'], ['/absolute'], ['x', 'x'], ['X:\\bar']):
            with self.subTest(names=names), self.assertRaises(ValueError):
                pack.validate_archive(names)

    def test_simulator_dylib_is_rejected(self):
        image = fake_image(6)
        commands, size, _ = pack.parse_macho(image, 6)
        self.assertEqual(commands[-1][0], 0x32)
        struct.pack_into('<I', image, 32 + size - 24 + 8, 7)
        with self.assertRaisesRegex(ValueError, 'iPhoneOS'):
            pack.validate_plugin(image)

    def test_packages_both_variants_and_preserves_original(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root/'source.ipa'
            lib = root/pack.PLUGIN
            lib.write_bytes(fake_image(6))
            image = fake_image(2)
            knit = b'framework-fixture'
            with zipfile.ZipFile(source, 'w') as z:
                z.writestr(pack.APP + 'Info.plist', original_plist())
                z.writestr(pack.APP + pack.EXECUTABLE, image)
                z.writestr(pack.APP + 'Frameworks/Kntr.framework/Kntr', knit)
                z.writestr(pack.APP + '_CodeSignature/CodeResources', b'stale')
                z.writestr(pack.APP + 'asset.txt', b'keep')
            before = pack.digest(source)
            outputs = {False: root/'glass.ipa', True: root/'control.ipa'}
            with patch.object(pack, 'MAIN_HASH', hashlib.sha256(image).hexdigest()), \
                    patch.object(pack, 'KNTR_HASH', hashlib.sha256(knit).hexdigest()):
                pack.package(source, lib, outputs)
            self.assertEqual(pack.digest(source), before)
            for flag, output in outputs.items():
                with zipfile.ZipFile(output) as z:
                    self.assertIs(plistlib.loads(z.read(pack.APP + 'Info.plist'))['UIDesignRequiresCompatibility'], flag)
                    self.assertNotIn(pack.APP + '_CodeSignature/CodeResources', z.namelist())
                    self.assertEqual(z.read(pack.APP + 'asset.txt'), b'keep')
                    self.assertEqual(z.read(pack.APP + 'Frameworks/Kntr.framework/Kntr'), knit)
                    commands, _, _ = pack.parse_macho(z.read(pack.APP + pack.EXECUTABLE), 2)
                    self.assertEqual([pack.dylib_name(raw) for cmd, raw in commands if cmd == pack.LC_LOAD_DYLIB], [pack.LOAD_PATH])


if __name__ == '__main__':
    unittest.main()
