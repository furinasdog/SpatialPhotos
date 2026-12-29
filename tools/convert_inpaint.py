"""Convert the pinned LaMa-Dilated ONNX export to a dynamic-size ncnn graph with FP16 weights.

The caller normalizes RGB to [0,1], zeros out the hole, appends a binary mask as
channel 4 and composites the output only into hidden regions. No model code runs here.
"""
from __future__ import annotations

import argparse
import hashlib
from pathlib import Path
import struct

import numpy as np
import onnx


FILES = {
    'model.onnx': 'd31db0318a4f9f6f3cccdcf0a3df7e17ddb36a3f8a774c97c8e7e0d544bf0d0c',
    'model.data': 'fa5d17199c6322b13c63f00e80941870acc345d2d591895f939bcb17d8bddfe7',
}


class Converter:
    def __init__(self, path: Path):
        for name, expected in FILES.items():
            with (path / name).open('rb') as f:
                if hashlib.file_digest(f, 'sha256').hexdigest() != expected:
                    raise ValueError('Unexpected input hash for ' + name)
        graph = onnx.load(path / 'model.onnx').graph
        self.nodes = graph.node
        self.data = {v.name: onnx.numpy_helper.to_array(v) for v in graph.initializer}
        self.lines: list[str] = []
        self.blob_count = 0
        self.weights = bytearray()

    def emit(self, kind: str, inputs: list[str], args: str = '', count: int = 1, name: str = '') -> list[str]:
        outputs = [name or f't{n + self.blob_count}' for n in range(count)]
        self.blob_count += count
        self.lines.append(' '.join([kind, f'op{len(self.lines)}', str(len(inputs)), str(count),
                                    *inputs, *outputs, args]).strip())
        return outputs

    def reflect(self, src: str, pad: int) -> str:
        return self.emit('Padding', [src], f'0={pad} 1={pad} 2={pad} 3={pad} 4=2')[0]

    def conv(self, src: str, index: int, scale=None, offset=None, activation=0) -> str:
        node = self.nodes[index]
        transposed = node.op_type == 'ConvTranspose'
        if node.op_type not in ('Conv', 'ConvTranspose'):
            raise ValueError('Unexpected operator')
        w, b = [self.data[x].copy() for x in node.input[1:]]
        if transposed:
            w = w.transpose(1, 0, 2, 3).copy()
        if scale is not None:
            w *= scale[:, None, None, None]
            b *= scale
            if offset is not None:
                b += offset
        props = {a.name: onnx.helper.get_attribute_value(a) for a in node.attribute}
        args = [w.shape[0], w.shape[-1], props['dilations'][0], props['strides'][0], props['pads'][0],
                1, w.size]
        options = ' '.join(f'{i}={v}' for i, v in enumerate(args)) + f' 9={activation}'
        if transposed:
            options += ' 18=1 19=1'
        self.weights.extend(struct.pack('<I', 0x01306B47))
        self.weights.extend(w.astype('<f2').tobytes())
        self.weights.extend(b.astype('<f4').tobytes())
        return self.emit('Deconvolution' if transposed else 'Convolution', [src], options)[0]

    def dilated(self, src: str, start: int) -> str:
        # Each branch takes a different contiguous quarter of the channels.
        parts = self.emit('Slice', [src], '-23300=4,128,128,128,128 1=0', count=4)
        norm = self.nodes[start + 15]
        if norm.op_type != 'BatchNormalization':
            raise ValueError('Unexpected residual block')
        gamma, beta, mean, var = [self.data[k] for k in norm.input[1:]]
        scale = gamma / np.sqrt(var + np.float32(1e-5))
        offset = beta - scale * mean
        # Distribute BN scale over the sum of convolutions and add the shift only once.
        terms = [self.conv(self.reflect(part, 1 << i), start + 5 + i * 2, scale,
                           offset if i == 0 else None) for i, part in enumerate(parts)]
        return self.emit('Eltwise', terms, '0=1')[0]

    def convert(self, out: Path):
        x = self.emit('Input', [], name='masked')[0]
        x = self.reflect(x, 3)
        for i in [4, 6, 8, 10]:
            x = self.conv(x, i, activation=1)
        for start in range(12, 318, 34):
            skip, branch = self.emit('Split', [x], count=2)
            y = self.dilated(branch, start)
            y = self.emit('ReLU', [y])[0]
            y = self.dilated(y, start + 17)
            x = self.emit('Eltwise', [skip, y], '0=1')[0]
        for i in [318, 320, 322]:
            x = self.conv(x, i, activation=1)
        x = self.conv(self.reflect(x, 3), 325)
        self.emit('Sigmoid', [x], name='filled')
        header = ['7767517', f'{len(self.lines)} {self.blob_count}']
        out.mkdir(parents=True, exist_ok=True)
        (out / 'repair.param').write_bytes(('\n'.join(header + self.lines) + '\n').encode('ascii'))
        (out / 'repair.bin').write_bytes(self.weights)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('output', type=Path)
    options = parser.parse_args()
    Converter(options.source).convert(options.output)
