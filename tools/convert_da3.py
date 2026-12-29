"""Export DA3 Base's single-image depth branch to bounded-size ncnn stages.

Only the pinned, data-only safetensors snapshot is accepted. The camera encoders,
ray/pose estimators and auxiliary heads do not contribute to unconditioned depth.
No upstream Python package, custom pickle loader or network access is needed.
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import struct
import numpy as np

DIGEST = 'e01067dc1659613083d9145a9a2547ccdbe6ccbbf83c4fe7b3e8a4e2bdae78b5'
ENC = 'model.backbone.pretrained.'
HEAD = 'model.head.'
PATCHES = 37
TOKENS = PATCHES ** 2 + 1
# ncnn's half-rotation acts across the whole head, DA3 uses separate y and x
# half-rotations. Swap the middle quarters of *both* Q and K to preserve q @ k.T.
ORDER = np.arange(64).reshape(4, 16)[[0, 2, 1, 3]].flatten()
HEADS = (np.arange(12)[:, None] * 64 + ORDER[None, :]).flatten()


def weights(path: Path) -> dict[str, np.ndarray]:
    with path.open('rb') as stream:
        if hashlib.file_digest(stream, 'sha256').hexdigest() != DIGEST:
            raise ValueError('Expected the unmodified DA3-BASE checkpoint')
        stream.seek(0)
        n, = struct.unpack('<Q', stream.read(8))
        meta = json.loads(stream.read(n))
    data = np.memmap(path, dtype='u1', mode='r')
    result = {}
    for k, v in meta.items():
        if k == '__metadata__':
            continue
        a, b = v['data_offsets']
        if v['dtype'] != 'F32' or b < a or b - a != np.prod(v['shape']) * 4:
            raise ValueError('Invalid tensor ' + k)
        result[k] = data[n + 8 + a:n + 8 + b].view('<f4').reshape(v['shape'])
    return result


def rotary(local: bool) -> tuple[np.ndarray, np.ndarray]:
    yy, xx = np.mgrid[1:PATCHES + 1, 1:PATCHES + 1]
    pos = np.stack((yy.ravel(), xx.ravel()), axis=1)
    if not local:
        pos.fill(1)
    pos = np.pad(pos.astype('float32'), ((1, 0), (0, 0)))
    inv = 100. ** (-np.arange(16, dtype='float32') / 16)
    angles = (pos[:, :, None] * inv).reshape(TOKENS, 32)
    return np.cos(angles), np.sin(angles)


class Graph:
    def __init__(self, checkpoint: dict[str, np.ndarray]) -> None:
        self.w = checkpoint
        self.ops: list[str] = []
        self.count = 0
        self.binary = bytearray()

    def op(self, kind: str, *inputs: str, args: str = '', outputs: int = 1,
           name: str = '', second: str = '') -> str | list[str]:
        names = [name or f't{self.count + j}' for j in range(outputs)]
        if second:
            names[1] = second
        self.count += outputs
        self.ops.append(' '.join([kind, f'l{len(self.ops)}', str(len(inputs)), str(outputs),
                                  *inputs, *names, args]).strip())
        return names[0] if outputs == 1 else names

    def write(self, dest: Path, name: str) -> tuple[str, int, int]:
        param = '7767517\n' + f'{len(self.ops)} {self.count}\n' + '\n'.join(self.ops) + '\n'
        raw = param.encode('ascii')
        (dest / f'{name}.param').write_bytes(raw)
        (dest / f'{name}.bin').write_bytes(self.binary)
        print(f'{name:12} {len(raw):6} {len(self.binary):9} {hashlib.sha256(self.binary).hexdigest()}')
        return name, len(raw), len(self.binary)

    def raw(self, data: np.ndarray) -> None:
        self.binary.extend(np.asarray(data, dtype='<f4').tobytes())

    def fp16(self, data: np.ndarray) -> None:
        if data.size % 2 or not np.isfinite(data).all() or np.max(np.abs(data)) >= 65504:
            raise ValueError('Unrepresentable or misaligned weight')
        self.binary.extend(struct.pack('<I', 0x01306B47))
        self.binary.extend(data.astype('<f2').tobytes())

    def constant(self, values: np.ndarray) -> str:
        self.raw(values)
        return self.op('MemoryData', args=f'0={values.shape[1]} 1={values.shape[0]}')

    def norm(self, src: str, key: str, *, eps: str = '1e-5', order=None) -> str:
        gamma, beta = self.w[key + '.weight'], self.w[key + '.bias']
        self.raw(gamma if order is None else gamma[order])
        self.raw(beta if order is None else beta[order])
        return self.op('LayerNorm', src, args=f'0={gamma.size} 1={eps}')

    def linear(self, src: str, key: str, *, part: int | None = None, order=None, scale=None) -> str:
        weight, bias = self.w[key + '.weight'], self.w[key + '.bias']
        if part is not None:
            weight = np.split(weight, 3)[part]
            bias = np.split(bias, 3)[part]
        if order is not None:
            weight, bias = weight[order], bias[order]
        if scale is not None:
            weight, bias = weight * scale[:, None], bias * scale
        self.fp16(weight)
        self.raw(bias)
        return self.op('InnerProduct', src, args=f'0={len(bias)} 1=1 2={weight.size}')

    def conv(self, src: str, key: str, *, stride: int = 1, pad: int = 0, trans: bool = False,
             relu: bool = False, last: bool = False) -> str:
        weight, bias = self.w[key + '.weight'], self.w.get(key + '.bias')
        if trans:
            weight = weight.transpose(1, 0, 2, 3)
        if last:
            weight, bias = weight[:1], bias[:1]
        self.fp16(weight)
        if bias is not None:
            self.raw(bias)
        args = (f'0={weight.shape[0]} 1={weight.shape[-1]} 3={stride} 4={pad} '
                f'5={int(bias is not None)} 6={weight.size} 9={int(relu)}')
        return self.op('Deconvolution' if trans else 'Convolution', src, args=args,
                       name='log_depth' if last else '')

    def patches(self, src: str) -> str:
        return self.op('Crop', src, args=f'-23309=1,1 -23310=1,{TOKENS} -23311=1,0')

    def attention(self, src: str, block: str, layer: int) -> str:
        # Tokens (1370 x 768) -> heads (12 x 1370 x 64).
        use_rope = layer >= 4
        inputs = self.op('Split', src, outputs=3)
        if use_rope:
            cos, sin = rotary(layer % 2 == 0)
            cs = self.op('Split', self.constant(cos), outputs=2)
            sn = self.op('Split', self.constant(sin), outputs=2)
        qkv = []
        for k, channel in enumerate(inputs):
            rotate = use_rope and k < 2
            x = self.linear(channel, block + 'attn.qkv', part=k, order=HEADS if rotate else None)
            x = self.op('Reshape', x, args=f'0=64 1=12 2={TOKENS}')
            x = self.op('Permute', x, args='0=2')
            if rotate:
                x = self.norm(x, block + ('attn.q_norm' if k == 0 else 'attn.k_norm'), order=ORDER)
                x = self.op('RotaryEmbed', x, cs[k], sn[k], args='0=0')
            qkv.append(x)
        x = self.op('SDPA', *qkv)
        x = self.op('Permute', x, args='0=2')
        x = self.op('Reshape', x, args=f'0=768 1={TOKENS}')
        return self.linear(x, block + 'attn.proj', scale=self.w[block + 'ls1.gamma'])

    def transformer(self, src: str, layer: int, output: str = '') -> str:
        name = ENC + f'blocks.{layer}.'
        residual, x = self.op('Split', src, outputs=2)
        x = self.norm(x, name + 'norm1', eps='1e-6')
        x = self.op('BinaryOp', residual, self.attention(x, name, layer))
        residual, x = self.op('Split', x, outputs=2)
        x = self.norm(x, name + 'norm2', eps='1e-6')
        x = self.linear(x, name + 'mlp.fc1')
        x = self.op('GELU', x, args='0=0')
        x = self.linear(x, name + 'mlp.fc2', scale=self.w[name + 'ls2.gamma'])
        return self.op('BinaryOp', residual, x, name=output)

    def encoder_pair(self, pair: int) -> None:
        x = self.op('Input', name='input')
        if pair == 0:
            x = self.conv(x, ENC + 'patch_embed.proj', stride=14)
            x = self.op('Reshape', x, args='0=-1 1=768')
            x = self.op('Permute', x, args='0=1')
            x = self.op('Concat', self.constant(self.w[ENC + 'cls_token'][0]), x)
            x = self.op('BinaryOp', x, self.constant(self.w[ENC + 'pos_embed'][0]))
        elif pair == 2:
            x = self.op('Concat', self.constant(self.w[ENC + 'camera_token'][0, :1]), self.patches(x))
        x = self.transformer(x, pair * 2)
        if pair < 2:
            self.transformer(x, pair * 2 + 1, output='next')
            return
        local, x = self.op('Split', x, outputs=2)
        x = self.transformer(x, pair * 2 + 1)
        if pair < 5:
            x, _ = self.op('Split', x, outputs=2, second='next')
        global_tokens = self.norm(x, ENC + 'norm')
        x = self.op('Concat', self.patches(local), self.patches(global_tokens), args='0=1')
        x = self.norm(x, HEAD + 'norm')
        x = self.op('Permute', x, args='0=1')
        x = self.op('Reshape', x, args='0=37 1=37 2=1536')
        x = self.conv(x, HEAD + f'projects.{pair-2}')
        self.op('SpatialPosition', x, name='features')

    def residual_unit(self, x: str, key: str) -> str:
        skip, x = self.op('Split', x, outputs=2)
        x = self.op('ReLU', x)
        x = self.conv(x, key + '.conv1', pad=1, relu=True)
        x = self.conv(x, key + '.conv2', pad=1)
        return self.op('BinaryOp', x, skip)

    def interpolate(self, x: str, size: int) -> str:
        return self.op('Interp', x, args=f'0=2 3={size} 4={size} 6=1')

    def decoder(self) -> None:
        scratch = HEAD + 'scratch.'
        out = ''
        for i in range(3, -1, -1):
            x = self.op('Input', name=f'features{i}')
            key = HEAD + f'resize_layers.{i}'
            if i in (0, 1):
                x = self.conv(x, key, stride=4 >> i, trans=True)
            elif i == 3:
                x = self.conv(x, key, stride=2, pad=1)
            x = self.conv(x, scratch + f'layer{i+1}_rn', pad=1)
            block = scratch + f'refinenet{i+1}.'
            if i < 3:
                x = self.residual_unit(x, block + 'resConfUnit1')
                x = self.op('BinaryOp', out, x)
            x = self.residual_unit(x, block + 'resConfUnit2')
            x = self.interpolate(x, PATCHES * (8 >> i))
            out = self.conv(x, block + 'out_conv')
        x = self.conv(out, scratch + 'output_conv1', pad=1)
        x = self.interpolate(x, 518)
        x = self.op('SpatialPosition', x)
        x = self.conv(x, scratch + 'output_conv2.0', pad=1, relu=True)
        self.conv(x, scratch + 'output_conv2.2', last=True)


def convert(checkpoint: Path, dest: Path) -> None:
    state = weights(checkpoint)
    dest.mkdir(exist_ok=True, parents=True)
    for i in range(6):
        g = Graph(state)
        g.encoder_pair(i)
        g.write(dest, f'encoder{i}')
    g = Graph(state)
    g.decoder()
    g.write(dest, 'decoder')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('checkpoint', type=Path)
    parser.add_argument('output', type=Path)
    opts = parser.parse_args()
    convert(opts.checkpoint, opts.output)
