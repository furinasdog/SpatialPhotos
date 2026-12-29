"""Compare a native --probe run against the DA3 Base FP32 single-view equations.

Runs the original, unpermuted Q/K rotations, two separate LayerScale multipliers
and the full floating point depth head on the exact same normalized input. This
is an offline conversion check, not a dependency of the phone application.
"""
from pathlib import Path
import argparse
import numpy as np
import torch
import torch.nn.functional as F
from convert_da3 import weights, ENC, HEAD


@torch.no_grad()
def check(checkpoint: Path, path: Path, device: str) -> None:
    state = weights(checkpoint)
    torch.set_num_threads(4)
    torch.backends.cuda.matmul.allow_tf32 = False
    torch.backends.cudnn.allow_tf32 = False

    def load(name):
        return np.fromfile(str(path) + '-' + name + '.f32', dtype='<f4')

    def diff(key, tensor):
        actual = load(key)
        expected = tensor.detach().contiguous().cpu().numpy().ravel()
        delta = np.abs(expected - actual)
        corr = np.corrcoef(expected, actual)[0, 1]
        print(f'{key:12s}  MAE={delta.mean():.7f}  max={delta.max():.6f}  correlation={corr:.8f}', flush=True)
        if not np.isfinite(actual).all():
            raise ValueError(key + ' contains non-finite output')
        if key == 'log_depth' and (corr < .998 or delta.mean() > .02):
            raise ValueError('Converted depth deviates from FP32 reference')

    def w(name):
        if name not in state:
            return None
        return torch.as_tensor(state[name].copy(), device=device)

    def norm(x, key, eps=1e-5):
        return F.layer_norm(x, (x.shape[-1],), w(key + '.weight'), w(key + '.bias'), eps)

    def conv(x, key, pad=0, stride=1, transposed=False):
        f = F.conv_transpose2d if transposed else F.conv2d
        return f(x, w(key + '.weight'), w(key + '.bias'), padding=pad, stride=stride)

    def linear(x, key):
        return F.linear(x, w(key + '.weight'), w(key + '.bias'))

    def pos(n):
        span = (n - 1) / (n * 2 ** .5)
        return torch.linspace(-span, span, n, device=device)

    def uv(x):
        c, h, width = x.shape[1:]
        y, u = torch.meshgrid(pos(h), pos(width), indexing='ij')
        omega = 100 ** (-torch.arange(c // 4, device=device) / (c // 4))
        a, b = u[..., None] * omega, y[..., None] * omega
        pe = torch.cat([a.sin(), a.cos(), b.sin(), b.cos()], -1)
        return x + .1 * pe.permute(2, 0, 1)

    def rotate(q, local):
        grid = torch.arange(1, 38, device=device)
        pos = torch.cartesian_prod(grid, grid)
        if not local:
            pos = torch.ones_like(pos)
        angles = F.pad(pos, (0, 0, 1, 0))[:, :, None].float() * (100 ** (-torch.arange(16, device=device) / 16))
        angles = torch.cat((angles, angles), dim=-1)
        parts = q.unflatten(-1, (2, 32))
        a, b = torch.chunk(parts, 2, dim=-1)
        return (parts * angles.cos() + torch.cat([-b, a], -1) * angles.sin()).flatten(-2)

    x = torch.as_tensor(load('input'), device=device).reshape(1, 3, 518, 518)
    x = conv(x, ENC + 'patch_embed.proj', stride=14).flatten(2).transpose(1, 2)
    x = torch.cat([w(ENC + 'cls_token'), x], 1) + w(ENC + 'pos_embed')
    features = []
    for i in range(12):
        key = ENC + f'blocks.{i}.'
        if i == 4:
            x[:, :1] = w(ENC + 'camera_token')[:, :1]
        a = norm(x, key + 'norm1', 1e-6)
        qkv = linear(a, key + 'attn.qkv').reshape(1, 1370, 3, 12, 64)
        q, k, v = qkv.permute(2, 0, 3, 1, 4).unbind(0)
        if i >= 4:
            q = rotate(norm(q, key + 'attn.q_norm'), i % 2 == 0)
            k = rotate(norm(k, key + 'attn.k_norm'), i % 2 == 0)
        a = F.scaled_dot_product_attention(q, k, v).transpose(1, 2).reshape(1, 1370, 768)
        x = x + w(key + 'ls1.gamma') * linear(a, key + 'attn.proj')
        a = F.gelu(linear(norm(x, key + 'norm2', 1e-6), key + 'mlp.fc1'))
        x = x + w(key + 'ls2.gamma') * linear(a, key + 'mlp.fc2')
        if i % 2 == 0:
            local = x
        else:
            if i < 11:
                diff('pair' + str(i // 2), x)
            if i < 4:
                continue
            a = torch.cat([local, norm(x, ENC + 'norm')], -1)[:, 1:]
            a = norm(a, HEAD + 'norm').transpose(1, 2).reshape(1, 1536, 37, 37)
            idx = len(features)
            a = uv(conv(a, HEAD + f'projects.{idx}'))
            diff('features' + str(idx), a)
            if idx < 2:
                a = conv(a, HEAD + f'resize_layers.{idx}', stride=4 >> idx, transposed=True)
            if idx == 3:
                a = conv(a, HEAD + 'resize_layers.3', stride=2, pad=1)
            a = conv(a, HEAD + f'scratch.layer{idx + 1}_rn', pad=1)
            features.append(a)

    def unit(z, key):
        h = conv(F.relu(z), key + '.conv1', pad=1)
        return z + conv(F.relu(h), key + '.conv2', pad=1)

    def resize(z, size):
        return F.interpolate(z, size=(size, size), mode='bilinear', align_corners=True)

    for i in reversed(range(4)):
        key = HEAD + f'scratch.refinenet{i + 1}.'
        x = features[i] if i == 3 else x + unit(features[i], key + 'resConfUnit1')
        x = unit(x, key + 'resConfUnit2')
        x = conv(resize(x, 37 * (8 >> i)), key + 'out_conv')
    x = uv(resize(conv(x, HEAD + 'scratch.output_conv1', pad=1), 518))
    x = F.relu(conv(x, HEAD + 'scratch.output_conv2.0', pad=1))
    x = conv(x, HEAD + 'scratch.output_conv2.2')
    diff('log_depth', x[0, 0])


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('checkpoint', type=Path)
    parser.add_argument('prefix', type=Path)
    parser.add_argument('--device', default='cpu')
    args = parser.parse_args()
    check(args.checkpoint, args.prefix, args.device)
