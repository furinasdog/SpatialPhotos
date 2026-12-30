"""Small generated fixtures for both v1 variants. No photographs are needed."""
from __future__ import annotations

import json
from pathlib import Path
import tempfile
import unittest
import warnings
import zipfile

from tools.verify_photo import verify

ROOT = Path(__file__).resolve().parents[1]


class ArchiveTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.file = Path(folder.name) / 'sample.spatialphoto'
        example = (ROOT / 'docs/FORMAT.md').read_text(encoding='utf-8').split('```json', 1)[1]
        self.meta = json.loads(example.split('```', 1)[0])
        self.fields = {
            'photo.jpg': b'\xff\xd8\xff\xdb',
            'original.jpg': b'\xff\xd8\xff\xe1',
            'background.jpg': b'\xff\xd8\xff\xe0',
            'depth.bin': bytes(518 * 518),
            'repair.bin': b'SPR\x01\x90\x00\x80\x01' + bytes(384 * 384 * 4),
            'preview.mp4': b'\x00\x00\x00\x18ftyp',
        }

    def write(self, compression=zipfile.ZIP_DEFLATED):
        with zipfile.ZipFile(self.file, 'w', compression, compresslevel=0) as archive:
            archive.writestr('manifest.json', json.dumps(self.meta))
            for name, data in self.fields.items():
                archive.writestr(name, data)

    def test_both_compression_methods_and_optional_repair(self):
        self.write()
        self.assertEqual(verify(self.file), self.meta)
        del self.fields['repair.bin']
        self.meta.update(repair='', repairEncoding='', repairModel='', depthModel='DA2-Small')
        self.write(zipfile.ZIP_STORED)
        self.assertEqual(verify(self.file), self.meta)

    def test_extended_parallax(self):
        self.meta['parallax'] = 2
        self.write()
        self.assertEqual(verify(self.file), self.meta)

    def test_malformed_data(self):
        for name, value in [('version', 2), ('version', True), ('positionY', 1.5), ('width', -2),
                            ('original', '../original.jpg'), ('parallax', 2.01), ('parallax', float('nan'))]:
            with self.subTest(name=name, value=value):
                previous = self.meta[name]
                self.meta[name] = value
                self.write()
                with self.assertRaises(ValueError):
                    verify(self.file)
                self.meta[name] = previous
        for name in ['depth.bin', 'repair.bin', 'preview.mp4', 'background.jpg']:
            with self.subTest(name=name):
                previous = self.fields[name]
                self.fields[name] = previous[1:] if name == 'depth.bin' else bytes(len(previous))
                self.write()
                with self.assertRaises(ValueError):
                    verify(self.file)
                self.fields[name] = previous

    def test_duplicate_and_extra_members(self):
        for name in ['photo.jpg', '../photo.jpg']:
            with self.subTest(name=name):
                self.write()
                with warnings.catch_warnings(), zipfile.ZipFile(self.file, 'a') as archive:
                    warnings.simplefilter('ignore', UserWarning)
                    archive.writestr(name, b'placeholder')
                with self.assertRaises(ValueError):
                    verify(self.file)

    def test_crc_covers_original(self):
        self.write(zipfile.ZIP_STORED)
        blob = self.file.read_bytes()
        changed = blob.replace(self.fields['original.jpg'], b'data', 1)
        self.assertNotEqual(blob, changed)
        self.file.write_bytes(changed)
        with self.assertRaisesRegex(ValueError, 'CRC'):
            verify(self.file)


if __name__ == '__main__':
    unittest.main()
