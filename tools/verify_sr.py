"""Compare the converted x2 graph to a separate Torch evaluation of the same odd-sized test pattern."""
import argparse
from pathlib import Path
import torch
import torch.nn.functional as F
import numpy as np
from convert_sr import RealESRGAN


def reference(params: dict) -> np.ndarray:
    y, x = np.mgrid[:27, :45]
    rgb = np.stack((132 + (x * 2 + y * 3) % 88, (x * 5 + y * 11) % 139, 9 + (x + 3*y) % 15), -1)
    padded = np.pad(rgb, ((32, 33), (32, 33), (0, 0)), mode="reflect")
    inputs = torch.from_numpy(padded).permute(2, 0, 1).unsqueeze(0).float() / 255.

    def conv(z, key, activate=False):
        out = F.conv2d(z, params[key+".weight"], params[key+".bias"], padding=1)
        return F.leaky_relu(out, .2) if activate else out

    feat = first = conv(F.pixel_unshuffle(inputs, 2), 'conv_first')
    for block in range(23):
        base = feat
        for rdb in range(1, 4):
            pieces = [feat]
            for layer in range(1, 6):
                key = f'body.{block}.rdb{rdb}.conv{layer}'
                pieces.append(conv(torch.cat(pieces, dim=1), key, layer != 5))
            feat = feat + .2 * pieces[-1]
        feat = base + .2 * feat
    feat = first + conv(feat, 'conv_body')
    for i in [1, 2]:
        feat = conv(F.interpolate(feat, scale_factor=2, mode="nearest"), f'conv_up{i}', True)
    rgb = conv(conv(feat, 'conv_hr', True), 'conv_last')[0, :, 64:118, 64:154]
    return (rgb.clamp(0, 1).permute(1, 2, 0).numpy() * 255).round()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('checkpoint', type=Path)
    parser.add_argument('test_output', type=Path)
    args = parser.parse_args()
    torch.set_num_threads(4)
    with torch.no_grad():
        expected = reference(RealESRGAN(args.checkpoint).net)
    actual = np.fromfile(args.test_output, dtype=np.uint8).reshape(54, 90, 4)[:, :, :3]
    diff = np.abs(expected - actual)
    print(f"mean absolute error {diff.mean():.4f}/255, p99 {np.percentile(diff, 99):.2f}/255")
    if diff.mean() > 1.8 or np.percentile(diff, 99) > 8:
        raise SystemExit("unexpected output discrepancy")
