#!/usr/bin/env python3
"""Inspect an existing LiquidGlass 27 .deb package."""
from pathlib import Path, PurePosixPath
import argparse, hashlib, io, json, platform, plistlib, struct, subprocess, tarfile, tempfile


def digest(raw):
    return hashlib.sha256(raw).hexdigest()


def require(ok, message):
    if not ok:
        raise ValueError(message)


def macho(raw, arch, expected_filetype=6):
    require(len(raw) >= 32, 'Truncated Mach-O')
    magic, cpu, subtype, filetype, count, size, flags, reserved = struct.unpack_from('<8I', raw)
    require(magic == 0xfeedfacf and cpu == 0x100000c and filetype == expected_filetype,
            f'Unexpected Mach-O header (filetype={filetype}, expected={expected_filetype})')
    require(subtype == {'rootless': 0, 'roothide': 0x80000002}[arch], 'Wrong genuine CPU subtype')
    require(32 + size <= len(raw), 'Load commands exceed file')
    pos = 32
    dependencies = []
    signature = False
    for _ in range(count):
        require(pos + 8 <= 32 + size, 'Truncated load command')
        cmd, cmdsize = struct.unpack_from('<II', raw, pos)
        require(cmdsize >= 8 and pos + cmdsize <= 32 + size, 'Invalid load command size')
        if cmd in (0xc, 0x80000018, 0x8000001f, 0x80000023):
            require(cmdsize >= 24, 'Short dylib command')
            offset = struct.unpack_from('<I', raw, pos + 8)[0]
            require(24 <= offset < cmdsize, 'Invalid dylib name offset')
            dependencies.append(raw[pos + offset:pos + cmdsize].split(b'\0')[0].decode())
        if cmd == 0x1d:
            require(cmdsize >= 16, 'Short signature command')
            off, length = struct.unpack_from('<II', raw, pos + 8)
            require(length > 0 and off + length <= len(raw), 'Invalid signature region')
            require(raw[off:off + 4] == b'\xfa\xde\x0c\xc0', 'Missing embedded signature superblob')
            signature = True
        pos += cmdsize
    require(pos == 32 + size, 'Load command size mismatch')
    require(signature, 'Missing LC_CODE_SIGNATURE')
    root = '@loader_path/.jbroot/usr/lib/libroothide.dylib'
    require((root in dependencies) == (arch == 'roothide'), 'RootHide dependency isolation failed')
    return {
        'cpuType': hex(cpu),
        'cpuSubtype': hex(subtype),
        'fileType': {6: 'MH_DYLIB', 8: 'MH_BUNDLE'}.get(filetype, str(filetype)),
        'embeddedSignature': True,
        'dependencies': dependencies,
    }


def ar_members(raw):
    require(raw.startswith(b'!<arch>\n'), 'Not Debian ar')
    pos = 8
    members = {}
    while pos < len(raw):
        require(pos + 60 <= len(raw), 'Truncated ar')
        header = raw[pos:pos + 60]
        require(header[58:60] == b'`\n', 'Bad ar header')
        name = header[:16].decode().strip().rstrip('/')
        length = int(header[48:58])
        require(name not in members and length >= 0, 'Duplicate or invalid ar member')
        pos += 60
        require(pos + length <= len(raw), 'Truncated ar content')
        members[name] = raw[pos:pos + length]
        pos += length + (length % 2)
    require(pos == len(raw), 'Invalid ar padding')
    return members


def unpack(raw):
    files = {}
    modes = {}
    with tarfile.open(fileobj=io.BytesIO(raw), mode='r:gz') as archive:
        for member in archive.getmembers():
            path = PurePosixPath(member.name)
            require(not path.is_absolute() and '..' not in path.parts, 'Unsafe archive path')
            require(member.uid == 0 and member.gid == 0, 'Non-root package ownership')
            require(member.isfile() or member.isdir(), 'Unexpected link/special member')
            if not member.isfile():
                continue
            key = str(path)
            require(key not in files, 'Duplicate archive path')
            files[key] = archive.extractfile(member).read()
            modes[key] = member.mode
    return files, modes


def verify(deb, scheme):
    raw = deb.read_bytes()
    members = ar_members(raw)
    require(set(members) == {'debian-binary', 'control.tar.gz', 'data.tar.gz'}, 'Unexpected deb members')
    require(members['debian-binary'] == b'2.0\n', 'Not Debian 2.0')
    controls, _ = unpack(members['control.tar.gz'])
    files, modes = unpack(members['data.tar.gz'])
    require(set(controls) == {'control', 'md5sums'}, 'Unexpected maintainer scripts or metadata')
    control = dict(line.split(': ', 1) for line in controls['control'].decode().splitlines() if line)
    require(control.get('Architecture') == ('iphoneos-arm64' if scheme == 'rootless' else 'iphoneos-arm64e'), 'Wrong architecture')
    require(control.get('Name') == 'LiquidGlass 27' and control.get('Package') == 'com.ning.liquidglass27', 'Wrong package identity')
    require(control.get('Author') == 'Ning' and control.get('Maintainer') == 'Ning', 'Wrong authorship')
    conflicts = {c.strip() for c in control.get('Conflicts', '').split(',') if c.strip()}
    for old_pkg in ('com.ning.liquidnotification', 'com.ning.notificationplatterglass',
                    'com.ning.glassfolder', 'com.ning.glassswitchdock'):
        require(old_pkg in conflicts, f'Missing Conflicts entry for {old_pkg}')
    require('Icon' not in control, 'Package control must not include Icon')
    require('preferenceloader' in control.get('Depends', ''), 'Missing preferenceloader dependency')
    require(int(control.get('Installed-Size', '0')) > 0, 'Missing Installed-Size')
    require(('roothide (>= 0.0.1)' in control['Depends']) == (scheme == 'roothide'), 'Wrong runtime dependency')

    prefix = 'var/jb/' if scheme == 'rootless' else ''
    base = prefix + 'Library/MobileSubstrate/DynamicLibraries/'
    pb = prefix + 'Library/PreferenceBundles/LiquidGlass27Prefs.bundle/'
    pl = prefix + 'Library/PreferenceLoader/Preferences/'
    docs = prefix + 'usr/share/doc/com.ning.liquidglass27/'
    expected = {base + n + e for n in ('LiquidGlass27', 'LiquidGlass27Backboard') for e in ('.dylib', '.plist')}
    expected |= {pb + n for n in (
        'LiquidGlass27Prefs', 'Info.plist', 'Root.plist',
        'Notification.plist', 'Folder.plist', 'Dock.plist',
        '_CodeSignature/CodeResources'
    )}
    expected.add(pl + 'LiquidGlass27.plist')
    expected |= {docs + n for n in ('NOTICE', 'Theseus-LICENSE', 'Theseus-NOTICE')}
    if scheme == 'roothide':
        expected.add(docs + 'RootHide-LICENSE')
    require(set(files) == expected, f'Unexpected/missing package payload paths: {set(files) ^ expected}')
    require(not any(name.lower().endswith('.png') for name in files), 'No PNG icons allowed in package')

    md5 = {line.split('  ', 1)[1]: line.split('  ', 1)[0] for line in controls['md5sums'].decode().splitlines()}
    require(set(md5) == set(files), 'Incomplete md5sums')
    require(all(hashlib.md5(data).hexdigest() == md5[name] for name, data in files.items()), 'Payload md5 mismatch')

    root_plist = plistlib.loads(files[pb + 'Root.plist'])
    groups = [it for it in root_plist.get('items', []) if it.get('cell') == 'PSGroupCell']
    switches = [it for it in root_plist.get('items', []) if it.get('cell') == 'PSSwitchCell']
    links = [it for it in root_plist.get('items', []) if it.get('cell') == 'PSLinkCell']
    require(len(groups) == 3, f'Expected 3 home cards, got {len(groups)}')
    require(len(switches) == 3, f'Expected 3 module switches, got {len(switches)}')
    require(len(links) == 3, f'Expected 3 detail links, got {len(links)}')
    for fname, expected_cnt in [('Notification.plist', 27), ('Folder.plist', 8), ('Dock.plist', 7)]:
        sub_plist = plistlib.loads(files[pb + fname])
        sub_sliders = [it for it in sub_plist.get('items', []) if it.get('cell') == 'PSSliderCell']
        require(len(sub_sliders) == expected_cnt, f'Expected {expected_cnt} sliders in {fname}, got {len(sub_sliders)}')
        for idx, s in enumerate(sub_sliders, 1):
            require(s.get('cellClass') == 'LGSliderCell', f'{fname} slider {idx} missing LGSliderCell')
            require(str(s.get('label', '')).startswith(f'{idx}. '), f'{fname} slider {idx} missing numbered title')
    require(platform.system() == 'Darwin', 'Native codesign verification requires macOS')

    bins = []
    with tempfile.TemporaryDirectory() as temp:
        for name, bundle in [('LiquidGlass27', 'com.apple.springboard'),
                             ('LiquidGlass27Backboard', 'com.apple.backboardd')]:
            path = base + name + '.dylib'
            require(modes[path] & 0o111, 'Dylib not executable')
            info = macho(files[path], scheme, expected_filetype=6)
            require(plistlib.loads(files[base + name + '.plist']) == {'Filter': {'Bundles': [bundle]}}, 'Wrong injection filter')
            target = Path(temp) / (name + '.dylib')
            target.write_bytes(files[path])
            result = subprocess.run(['codesign', '--verify', '--strict', '--verbose=4', str(target)], capture_output=True, text=True)
            require(result.returncode == 0, 'codesign strict verification failed: ' + result.stderr)
            info.update({'path': path, 'sha256': digest(files[path]), 'codesignStrictPassed': True})
            bins.append(info)

        prefs_bin_path = pb + 'LiquidGlass27Prefs'
        require(modes[prefs_bin_path] & 0o111, 'Prefs bundle binary not executable')
        require(b'_OBJC_IVAR_$_PSListController._specifiers' not in files[prefs_bin_path],
                'Prefs binary must not link PSListController._specifiers ivar')
        prefs_info = macho(files[prefs_bin_path], scheme, expected_filetype=8)
        bundle_dir = Path(temp) / 'LiquidGlass27Prefs.bundle'
        (bundle_dir / '_CodeSignature').mkdir(parents=True)
        for rel in ('LiquidGlass27Prefs', 'Info.plist', 'Root.plist',
                    'Notification.plist', 'Folder.plist', 'Dock.plist',
                    '_CodeSignature/CodeResources'):
            dst = bundle_dir / rel
            dst.write_bytes(files[pb + rel])
            if rel == 'LiquidGlass27Prefs':
                dst.chmod(0o755)
        result = subprocess.run(['codesign', '--verify', '--strict', '--verbose=4', str(bundle_dir)], capture_output=True, text=True)
        require(result.returncode == 0, 'Prefs bundle codesign strict verification failed: ' + result.stderr)
        prefs_info.update({'path': prefs_bin_path, 'sha256': digest(files[prefs_bin_path]), 'codesignStrictPassed': True})
        bins.append(prefs_info)

    report = {
        'scheme': scheme,
        'deb': deb.name,
        'bytes': len(raw),
        'sha256': digest(raw),
        'control': control,
        'binaries': bins,
        'files': {name: digest(data) for name, data in sorted(files.items())},
        'passed': True,
    }
    output = deb.with_name(deb.stem + '-verification.json')
    output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')
    print(json.dumps(report, ensure_ascii=False, indent=2))
    return report


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--scheme', choices=['rootless', 'roothide'], required=True)
    p.add_argument('--deb', type=Path, required=True)
    a = p.parse_args()
    verify(a.deb, a.scheme)


if __name__ == '__main__':
    main()
