"""Convert the pinned RealESRGAN_x2plus EMA weights into a tiled ncnn RRDBNet."""
from __future__ import annotations

import argparse
import hashlib
from pathlib import Path
import struct
import torch

CHECKSUM = '49fafd45f8fd7aa8d31ab2a22d14d91b536c34494a5cfe31eb5d89c2fa266abb'


class RealESRGAN:
    def __init__(self, model: Path):
        with model.open('rb') as f:
            if hashlib.file_digest(f, 'sha256').hexdigest() != CHECKSUM:
                raise ValueError('Unexpected RealESRGAN_x2plus checkpoint')
        self.net = torch.load(model, map_location='cpu', weights_only=True)['params_ema']
        self.lines: list[str] = []
        self.weights = bytearray()
        self.count = 0

    def op(self, kind: str, inputs: list[str], args: str = '', outputs: int = 1, name: str = '') -> list[str]:
        labels = [name or f'b{j + self.count}' for j in range(outputs)]
        self.count += outputs
        self.lines.append(' '.join([kind, f'o{len(self.lines)}', str(len(inputs)), str(outputs),
                                    *inputs, *labels, args]).strip())
        return labels

    def conv(self, x: str, key: str, leaky: bool = False, final: bool = False) -> str:
        w = self.net.pop(key + '.weight').numpy()
        b = self.net.pop(key + '.bias').numpy()
        assert w.shape[-2:] == (3, 3) and w.size % 2 == 0
        self.weights.extend(struct.pack('<I', 0x01306B47))
        self.weights.extend(w.astype('<f2').tobytes())
        self.weights.extend(b.astype('<f4').tobytes())
        args = f'0={len(b)} 1=3 4=1 5=1 6={w.size}'
        if leaky:
            args += ' 9=2 -23310=1,0.2'
        return self.op('Convolution', [x], args, name='output' if final else '')[0]

    def residual(self, x: str, skip: str) -> str:
        return self.op('Eltwise', [x, skip], '0=1 -23301=2,0.2,1.0')[0]

    def rdb(self, x: str, key: str) -> str:
        branches = self.op('Split', [x], outputs=6)
        skip = branches.pop()
        sources = [branches]
        for i in range(1, 6):
            fields = [blob.pop() for blob in sources]
            data = fields[0] if i == 1 else self.op('Concat', fields)[0]
            result = self.conv(data, key + f'.conv{i}', i < 5)
            if i < 5:
                sources.append(self.op('Split', [result], outputs=5-i) if i < 4 else [result])
        return self.residual(result, skip)

    def export(self, out: Path) -> None:
        # The caller supplies the same (RGB, dy, dx) pixel unshuffle as PyTorch.
        x = self.op('Input', [], name='data')[0]
        x, base = self.op('Split', [self.conv(x, 'conv_first')], outputs=2)
        for i in range(23):
            x, skip = self.op('Split', [x], outputs=2)
            for j in (1, 2, 3):
                x = self.rdb(x, f'body.{i}.rdb{j}')
            x = self.residual(x, skip)
        x = self.op('BinaryOp', [base, self.conv(x, 'conv_body')])[0]
        for i in (1, 2):
            x = self.op('Interp', [x], '0=1 1=2.0 2=2.0')[0]
            x = self.conv(x, f'conv_up{i}', leaky=True)
        self.conv(self.conv(x, 'conv_hr', leaky=True), 'conv_last', final=True)
        if self.net:
            raise ValueError('Unconverted tensors remain')
        out.mkdir(parents=True, exist_ok=True)
        header = ['7767517', f'{len(self.lines)} {self.count}']
        (out / 'real.param').write_bytes(('\n'.join(header + self.lines) + '\n').encode('ascii'))
        (out / 'real.bin').write_bytes(self.weights)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('checkpoint', type=Path)
    parser.add_argument('output', type=Path)
    opt = parser.parse_args()
    RealESRGAN(opt.checkpoint).export(opt.output)
