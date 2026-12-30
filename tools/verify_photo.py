"""Read and check a SpatialPhotos v1 export locally, without extracting any photos."""
from __future__ import annotations

import argparse
import json
import math
from pathlib import Path
import re
import stat
import struct
import zipfile
import zlib

ORIGINAL = re.compile(r'original\.(jpg|png|bmp|gif|webp|heic|heif|avif|tif|dng|img)')
FIXED = {
    'format': 'spatialphoto', 'version': 1, 'processed': 'photo.jpg',
    'depth': 'depth.bin', 'depthWidth': 518, 'depthHeight': 518,
    'depthEncoding': 'uint8-row-major-near-white', 'background': 'background.jpg',
    'preview': 'preview.mp4', 'durationMs': 4000, 'fps': 24,
}


def require(valid: bool, field: str) -> None:
    if not valid:
        raise ValueError('Invalid ' + field)


def fields(pairs: list[tuple]) -> dict:
    obj = dict(pairs)
    require(len(obj) == len(pairs), 'duplicate JSON key')
    return obj


def check_manifest(meta: dict) -> set[str]:
    require(isinstance(meta, dict), 'manifest type')
    for key, value in FIXED.items():
        require(type(meta.get(key)) is type(value) and meta[key] == value, key)
    require(isinstance(meta['original'], str) and bool(ORIGINAL.fullmatch(meta['original'])), 'original')
    require(type(meta['originalPreserved']) is bool, 'originalPreserved')
    require(meta['fit'] in ('cover', 'contain'), 'fit')
    require(meta['depthModel'] in ('DA2-Small', 'DA3-Base'), 'depthModel')
    require(meta['upscaleModel'] in ('', 'RealESRGAN-x2plus', 'RealESRGAN-x4plus-anime-6B'), 'upscaleModel')
    for field in ('width', 'height', 'backgroundWidth', 'backgroundHeight'):
        require(type(meta[field]) is int and 1 <= meta[field] <= 32768, field)
    for field in ('positionX', 'positionY', 'parallax', 'horizontalTravel', 'verticalRatio', 'focalPlane', 'overscan'):
        value = meta[field]
        lower = -1 if field.startswith('position') else 0
        require(type(value) in (int, float) and lower <= value <= (2 if field == 'parallax' else 1) and math.isfinite(value), field)
    names = {'manifest.json', meta['original'], 'photo.jpg', 'depth.bin', 'background.jpg', 'preview.mp4'}
    repair = (meta['repair'], meta['repairEncoding'], meta['repairModel'])
    if repair != ('', '', ''):
        require(meta['depthModel'] == 'DA3-Base' and
                repair == ('repair.bin', 'SPR1-RGBA8', 'LaMa-Dilated'), 'repair metadata')
        names.add('repair.bin')
    return names


def verify(path: Path) -> dict:
    with zipfile.ZipFile(path) as archive:
        members = archive.infolist()
        names = set(archive.namelist())
        require(6 <= len(names) <= 7 and len(names) == len(members), 'member count or duplicate name')
        for item in members:
            require(item.filename == item.orig_filename and not stat.S_ISLNK(item.external_attr >> 16),
                    'symbolic link or filename')
            require(item.compress_type in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED) and not item.flag_bits & 1,
                    'compression or encryption')
            require(item.file_size > 0, 'empty member')
        require(archive.getinfo('manifest.json').file_size <= 65536, 'manifest size')
        meta = json.loads(archive.read('manifest.json').decode('utf-8'), object_pairs_hook=fields)
        require(check_manifest(meta) == names, 'archive paths')
        require(archive.getinfo('depth.bin').file_size == 518 * 518, 'depth size')
        if 'repair.bin' in names:
            require(archive.getinfo('repair.bin').file_size == 8 + 384 * 384 * 4, 'repair size')
            with archive.open('repair.bin') as stream:
                magic, reserved, size = struct.unpack('<4sxBH', stream.read(8))
                require((magic, reserved, size) == (b'SPR\x01', 0, 384), 'repair header')
        for name in ('background.jpg', 'photo.jpg'):
            with archive.open(name) as stream:
                require(stream.read(3) == b'\xff\xd8\xff', name + ' JPEG signature')
        with archive.open('preview.mp4') as stream:
            require(stream.read(8)[4:] == b'ftyp', 'MP4 signature')
        require(archive.testzip() is None, 'CRC')
        return meta


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('file', type=Path, help='a .spatialphoto export')
    args = parser.parse_args()
    try:
        meta = verify(args.file)
    except (KeyError, ValueError, OSError, RuntimeError, struct.error, zipfile.BadZipFile, zlib.error) as exc:
        print(f'Verification failed: {exc}')
        return 1
    print(f"SpatialPhotos v1: {meta['width']} x {meta['height']}, {meta['depthModel']}, "
          f"repair {'present' if meta['repair'] else 'absent'}, structure and CRC verified")
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
