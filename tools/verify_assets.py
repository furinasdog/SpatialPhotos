"""Verify the offline project resources or the packaged HarmonyOS application."""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
from zipfile import BadZipFile, ZipFile

ROOT = Path(__file__).resolve().parents[1]
MAIN = 'entry/src/main/'
RAW = 'resources/rawfile/'
PERMISSIONS = {'ohos.permission.GYROSCOPE', 'ohos.permission.VIBRATE'}


def read_hashes() -> dict[str, str]:
    expected = {}
    lines = (ROOT / 'assets.sha256').read_text(encoding='ascii').splitlines()
    lines += (ROOT / 'classifier.sha256').read_text(encoding='ascii').splitlines()
    for line in lines:
        digest, name = line.split('  ', 1)
        if name in expected or not name.startswith(MAIN) or len(digest) != 64:
            raise ValueError(f'Invalid entry in assets.sha256: {name}')
        expected[name] = digest
    if len(expected) != 37:
        raise ValueError('Expected 35 offline pack assets and two bundled classifier files')
    return expected


def verify_project(expected: dict[str, str]) -> None:
    failed = []
    for name, digest in expected.items():
        target = (ROOT / name).resolve()
        if not target.is_relative_to(ROOT) or not target.is_file():
            failed.append('missing  ' + name)
            continue
        with target.open('rb') as stream:
            if hashlib.file_digest(stream, 'sha256').hexdigest() != digest:
                failed.append('changed  ' + name)
    if failed:
        raise ValueError('\n'.join(failed) + '\nRestore the offline asset pack linked in README.md.')
    print(f'Verified {len(expected)} assets')


def verify_hap(path: Path, expected: dict[str, str]) -> None:
    """Inspect build output without extracting it or requiring a signing key."""
    files = {name.removeprefix(MAIN): digest for name, digest in expected.items()
             if name.startswith(MAIN + RAW)}
    if len(files) != 33:
        raise ValueError('Expected 33 models, graphs and sample files')
    for license_file in (ROOT / MAIN / RAW / 'licenses').glob('*.txt'):
        files[RAW + 'licenses/' + license_file.name] = hashlib.sha256(license_file.read_bytes()).hexdigest()
    if len(files) != 41:
        raise ValueError('Expected eight license files')
    with ZipFile(path) as hap:
        if len(hap.namelist()) != len(set(hap.namelist())):
            raise ValueError('Duplicate HAP entry')
        if hap.getinfo('module.json').file_size > 1024 * 1024:
            raise ValueError('Unexpected module.json size')
        package = json.loads(hap.read('module.json'))
        module = package['module']
        permissions = {item['name'] for item in module.get('requestPermissions', [])}
        if permissions != PERMISSIONS:
            raise ValueError(f'Unexpected permission set: {sorted(permissions)}')
        orientation = [a.get('orientation') for a in module['abilities'] if a['name'] == 'EntryAbility']
        if orientation != ['portrait']:
            raise ValueError('Expected one portrait EntryAbility')
        for name, digest in files.items():
            with hap.open(name) as stream:
                if hashlib.file_digest(stream, 'sha256').hexdigest() != digest:
                    raise ValueError(f'Changed HAP entry: {name}')
        for abi in ('arm64-v8a', 'x86_64'):
            with hap.open(f'libs/{abi}/libspatial.so') as lib:
                if lib.read(4) != b'\x7fELF':
                    raise ValueError(f'Invalid native library for {abi}')
        print(f"Verified {package['app']['bundleName']}: {len(files)} resources, "
              "two native libraries, portrait layout and offline permissions")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--hap', type=Path, help='verify a built .hap instead of the source tree')
    args = parser.parse_args()
    try:
        expected = read_hashes()
        if args.hap:
            verify_hap(args.hap, expected)
        else:
            verify_project(expected)
    except (BadZipFile, OSError, KeyError, TypeError, ValueError) as error:
        print(f'Verification failed: {error}')
        return 1
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
