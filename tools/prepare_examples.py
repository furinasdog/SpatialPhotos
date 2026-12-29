"""Regenerate thumbnails and CPU depth maps from the three bundled sample JPEGs."""
from __future__ import annotations

import argparse
from pathlib import Path
import subprocess
import tempfile

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
RAW = ROOT / 'entry/src/main/resources/rawfile'


def prepare(source: Path, host: Path, output: Path, scratch: Path) -> None:
    output.mkdir(exist_ok=True, parents=True)
    for key in ('ray', 'bay', 'city'):
        original = source / f'{key}.jpg'
        with Image.open(original) as photo:
            if photo.format != 'JPEG':
                raise ValueError(f'{original.name} must be JPEG')
            thumb = photo.convert('RGB')
            thumb.thumbnail((360, 360), Image.Resampling.LANCZOS)
            thumb.save(output / f'{key}-thumb.jpg', quality=90, optimize=True)
            photo.thumbnail((1280, 1280), Image.Resampling.LANCZOS)
            w, h = photo.size
            pixels = scratch / f'{key}.rgba'
            pixels.write_bytes(photo.convert('RGBA').tobytes())
        subprocess.run([str(host), str(RAW / 'model/depth.param'), str(RAW / 'model/depth.bin'),
                        str(pixels), str(w), str(h), str(scratch / key)], check=True)
        depth = (scratch / f'{key}.depth').read_bytes()
        if len(depth) != 518 * 518 or max(depth) - min(depth) < 128:
            raise ValueError(f'Invalid sample depth for {key}')
        if (output / original.name).resolve() != original.resolve():
            (output / original.name).write_bytes(original.read_bytes())
        (output / f'{key}.depth').write_bytes(depth)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('host', type=Path, help='Compiled depth_test executable')
    parser.add_argument('output', type=Path, help='Directory for the regenerated set')
    parser.add_argument('--examples', type=Path, default=RAW / 'examples')
    parser.add_argument('--work', type=Path, help='Keep intermediate test frames in this directory')
    args = parser.parse_args()
    if args.work:
        args.work.mkdir(exist_ok=True, parents=True)
        prepare(args.examples, args.host.resolve(), args.output, args.work)
    else:
        with tempfile.TemporaryDirectory() as tmp:
            prepare(args.examples, args.host.resolve(), args.output, Path(tmp))
