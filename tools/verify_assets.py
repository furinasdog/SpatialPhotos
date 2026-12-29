"""Verify the installed offline package using only Python's standard library."""
from __future__ import annotations

import hashlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def main() -> int:
    failed = []
    count = 0
    for entry in (ROOT / 'assets.sha256').read_text(encoding='ascii').splitlines():
        expected, name = entry.split('  ', 1)
        count += 1
        target = (ROOT / name).resolve()
        if not target.is_relative_to(ROOT) or not target.is_file():
            failed.append('missing  ' + name)
            continue
        with target.open('rb') as stream:
            digest = hashlib.file_digest(stream, 'sha256').hexdigest()
        if digest != expected:
            failed.append('changed  ' + name)
    if failed:
        print(*failed, sep='\n')
        print('Restore missing or modified files from the offline asset pack linked in README.md.')
        return 1
    print(f'Verified {count} assets')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
