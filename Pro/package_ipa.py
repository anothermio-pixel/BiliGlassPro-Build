"""Package the audited, local Bilibili sample with a locally built UI dylib."""

import argparse
import copy
import hashlib
import json
import os
import plistlib
import shutil
import struct
import tempfile
import zipfile
from pathlib import Path, PurePosixPath


APP = 'Payload/bili-universal.app/'
EXECUTABLE = 'bili-universal'
PLUGIN = 'BiliGlassPro.dylib'
INSTALL_NAME = '@rpath/' + PLUGIN
LOAD_PATH = '@executable_path/Frameworks/' + PLUGIN
MAIN_HASH = '859263f682f254baa5d3d1c15484caf272f5d23bfec5fc7fe5213302777888b6'
KNTR_HASH = 'fbadb2544ceaf873bf766c44cadc243ce395cba291b2a51cf0af972dd79e91c9'
HOST = ('tv.danmaku.bilianime', '9.22.0', '92200100', EXECUTABLE)
MAX_MAIN_SIZE = 512 * 1024 * 1024
LC_LOAD_DYLIB = 0x0c
LC_ID_DYLIB = 0x0d
LC_CODE_SIGNATURE = 0x1d


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def parse_macho(data, filetype):
    require(len(data) >= 32, 'Mach-O header truncated')
    magic, cpu, _, kind, count, size, _, _ = struct.unpack_from('<8I', data)
    require((magic, cpu, kind) == (0xfeedfacf, 0x0100000c, filetype), 'Expected a thin arm64 Mach-O of the requested type')
    require(count <= 4096 and size <= len(data) - 32, 'Invalid load command table')
    commands, boundaries = [], []
    offset = 32
    for _ in range(count):
        require(offset + 8 <= 32 + size, 'Load command header exceeds table')
        command, length = struct.unpack_from('<II', data, offset)
        require(length >= 8 and length % 8 == 0 and offset + length <= 32 + size, 'Invalid load command size')
        raw = bytes(data[offset:offset + length])
        commands.append((command, raw))
        if command == 0x19:
            require(length >= 72, 'Short LC_SEGMENT_64')
            fileoff, filesize = struct.unpack_from('<QQ', raw, 40)
            sections, = struct.unpack_from('<I', raw, 64)
            require(sections <= (length - 72) // 80, 'Invalid section table')
            if fileoff and filesize:
                boundaries.append(fileoff)
            for i in range(sections):
                loc, = struct.unpack_from('<I', raw, 72 + i * 80 + 48)
                if loc:
                    boundaries.append(loc)
        elif command == 0x2c:
            require(length >= 24, 'Short encryption metadata')
            cryptoff, _, cryptid = struct.unpack_from('<III', raw, 8)
            require(cryptid == 0, 'Expected already decrypted input')
            if cryptoff:
                boundaries.append(cryptoff)
        offset += length
    require(offset == 32 + size, 'Load commands do not fill table')
    return commands, size, min(boundaries, default=len(data))


def dylib_name(raw):
    require(len(raw) >= 24, 'Short dylib command')
    offset, = struct.unpack_from('<I', raw, 8)
    require(24 <= offset < len(raw) and b'\0' in raw[offset:], 'Missing dylib path')
    return raw[offset:].split(b'\0', 1)[0].decode('utf-8')


def load_command(path):
    name = path.encode('utf-8') + b'\0'
    size = (24 + len(name) + 7) & ~7
    return struct.pack('<6I', LC_LOAD_DYLIB, size, 24, 0, 0, 0) + name.ljust(size - 24, b'\0')


def rewrite_macho(data, filetype, dependency=None):
    commands, previous_size, first_data = parse_macho(data, filetype)
    kept = []
    for cmd, raw in commands:
        if cmd == LC_CODE_SIGNATURE:
            require(len(raw) == 16, 'Unexpected code signature load command size')
            sigoff, sigsize = struct.unpack_from('<II', raw, 8)
            require(sigoff >= first_data and sigoff + sigsize <= len(data), 'Invalid code signature range')
            # Keep offsets stable. Removing this command discards the old signature.
            continue
        if dependency and cmd in (0x0c, 0x80000018, 0x8000001f, 0x80000023, 0x20):
            require(dylib_name(raw).rsplit('/', 1)[-1] != PLUGIN, 'The plugin already has a load command')
        kept.append(raw)
    if dependency:
        kept.append(load_command(dependency))
    table = b''.join(kept)
    end = 32 + max(previous_size, len(table))
    require(end <= first_data <= len(data), 'No room for the load command before the first section')
    require(not any(data[32 + previous_size:end]), 'Nonzero bytes in Mach-O header padding')
    data[32:end] = table.ljust(end - 32, b'\0')
    struct.pack_into('<II', data, 16, len(kept), len(table))


def read_plist(blob):
    prefs = plistlib.loads(blob)
    keys = ('CFBundleIdentifier', 'CFBundleShortVersionString', 'CFBundleVersion', 'CFBundleExecutable')
    require(tuple(str(prefs.get(key)) for key in keys) == HOST, 'IPA bundle or version does not match the audit')
    return prefs


def patched_plist(blob, compatibility):
    prefs = read_plist(blob)
    require(prefs.get('UIDesignRequiresCompatibility') is True, 'Expected an untouched audited Info.plist')
    prefs['UIDesignRequiresCompatibility'] = compatibility
    return plistlib.dumps(prefs, fmt=plistlib.FMT_BINARY, sort_keys=False)


def validate_archive(names):
    seen = set()
    for name in names:
        path = PurePosixPath(name)
        require(name not in seen and not path.is_absolute() and '..' not in path.parts
                and '\\' not in name and ':' not in name, 'Unexpected or duplicate archive path')
        seen.add(name)


def validate_plugin(data):
    commands, _, _ = parse_macho(data, 6)
    ids = [dylib_name(raw) for cmd, raw in commands if cmd == LC_ID_DYLIB]
    platforms = [struct.unpack_from('<I', raw, 8)[0] for cmd, raw in commands if cmd == 0x32]
    require(ids == [INSTALL_NAME] and platforms == [2], 'Plugin must use the expected install name and iPhoneOS SDK')


def package(source, plugin, outputs):
    normalized = [p.resolve() for p in outputs.values()]
    require(len(set(normalized)) == len(normalized), 'Choose distinct output paths')
    for out in normalized:
        require(out not in (source.resolve(), plugin.resolve()) and not out.exists(), 'Output would overwrite a file')
        out.parent.mkdir(parents=True, exist_ok=True)

    plugin_data = bytearray(plugin.read_bytes())
    validate_plugin(plugin_data)
    rewrite_macho(plugin_data, 6)
    with zipfile.ZipFile(source) as archive:
        validate_archive(archive.namelist())
        plist = archive.read(APP + 'Info.plist')
        read_plist(plist)
        image = archive.getinfo(APP + EXECUTABLE)
        require(0 < image.file_size <= MAX_MAIN_SIZE, 'Unexpected main binary size')
        main = bytearray(image.file_size)
        with archive.open(image) as stream:
            require(stream.readinto(main) == len(main), 'Main binary was truncated')
        require(hashlib.sha256(main).hexdigest() == MAIN_HASH, 'Main image does not match the audited hash')
        with archive.open(APP + 'Frameworks/Kntr.framework/Kntr') as stream:
            require(hashlib.file_digest(stream, 'sha256').hexdigest() == KNTR_HASH, 'Kntr image does not match the audit')
        require(APP + 'Frameworks/' + PLUGIN not in archive.namelist(), 'IPA already contains the plugin')
        rewrite_macho(main, 2, LOAD_PATH)
        commands, _, _ = parse_macho(main, 2)
        require(sum(cmd == LC_LOAD_DYLIB and dylib_name(raw) == LOAD_PATH for cmd, raw in commands) == 1,
                'Plugin load command validation failed')

        for compatibility, output in outputs.items():
            with tempfile.TemporaryDirectory(prefix='biliglass-pro-', dir=output.parent) as work:
                staged = Path(work) / output.name
                with zipfile.ZipFile(staged, 'w', compression=zipfile.ZIP_DEFLATED, compresslevel=3) as packed:
                    for entry in archive.infolist():
                        name = entry.filename
                        output_entry = copy.copy(entry)
                        if name.startswith(APP + '_CodeSignature/') or name in (APP + '_CodeSignature', APP + 'embedded.mobileprovision'):
                            continue
                        if name == APP + 'Info.plist':
                            packed.writestr(output_entry, patched_plist(plist, compatibility))
                        elif name == APP + EXECUTABLE:
                            packed.writestr(output_entry, main)
                        elif entry.is_dir():
                            packed.writestr(output_entry, b'')
                        else:
                            with archive.open(entry) as src, packed.open(output_entry, 'w') as dst:
                                shutil.copyfileobj(src, dst, 1024 * 1024)

                    library = zipfile.ZipInfo(APP + 'Frameworks/' + PLUGIN)
                    library.create_system = 3
                    library.external_attr = 0o100755 << 16
                    library.compress_type = zipfile.ZIP_DEFLATED
                    packed.writestr(library, plugin_data)

                with zipfile.ZipFile(staged) as packed:
                    require(packed.testzip() is None, 'Archive CRC check failed')
                    info = read_plist(packed.read(APP + 'Info.plist'))
                    require(info['UIDesignRequiresCompatibility'] is compatibility, 'Info.plist readback failed')
                    require(packed.read(APP + 'Frameworks/' + PLUGIN) == plugin_data, 'Plugin readback failed')
                if os.name == 'nt':
                    staged.rename(output)
                else:
                    os.link(staged, output)
            print(json.dumps({'ipa': str(output.resolve()), 'sha256': digest(output),
                              'UIDesignRequiresCompatibility': compatibility, 'signed': False}, ensure_ascii=True), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('original_ipa', type=Path)
    parser.add_argument('plugin_dylib', type=Path)
    parser.add_argument('--output', type=Path, default=Path('bilibili_9.22.0_BiliGlassPro.ipa'))
    parser.add_argument('--compatibility-output', type=Path, help='Also produce an IPA with compatibility mode enabled')
    args = parser.parse_args()
    outputs = {False: args.output}
    if args.compatibility_output:
        outputs[True] = args.compatibility_output
    try:
        package(args.original_ipa, args.plugin_dylib, outputs)
    except (OSError, ValueError, KeyError, struct.error, zipfile.BadZipFile, plistlib.InvalidFileException) as error:
        parser.exit(1, f'Packaging failed: {error}\n')


if __name__ == '__main__':
    main()
