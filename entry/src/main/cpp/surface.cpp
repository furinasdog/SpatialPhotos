#include "surface.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <stdexcept>

namespace spatial {
namespace {

struct Vertex {
    float x, y, shift;
};

float atY(const Vertex& a, const Vertex& b, float y)
{
    return a.x + (b.x - a.x) * ((y - a.y) / (b.y - a.y));
}

// One affine disparity function per triangle. Shared edges are always evaluated top-to-bottom.
// Half-open spans prevent sub-pixel cracks and keep opposing movement directions symmetric.
void triangle(Vertex a, Vertex b, Vertex c, const Plane& plane, float dx, float dy, float iz,
              std::vector<uint8_t>& pixels)
{
    if (a.y > b.y) std::swap(a, b);
    if (a.y > c.y) std::swap(a, c);
    if (b.y > c.y) std::swap(b, c);
    const int w = plane.width, h = plane.height;
    const int y0 = std::max(0, int(std::ceil(a.y - 0.5f)));
    const int y1 = std::min(h, int(std::ceil(c.y - 0.5f)));
    if (y1 <= y0) return;
    const float det = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
    if (std::abs(det) < 1e-10f) return;
    const float zx = ((b.shift - a.shift) * (c.y - a.y) - (b.y - a.y) * (c.shift - a.shift)) / det;
    const float zy = ((b.x - a.x) * (c.shift - a.shift) - (b.shift - a.shift) * (c.x - a.x)) / det;
    for (int y = y0; y < y1; ++y) {
        const float py = y + 0.5f;
        const float p = atY(a, c, py);
        const float q = py < b.y ? atY(a, b, py) : atY(b, c, py);
        const int first = std::max(0, int(std::ceil(std::min(p, q) - 0.5f)));
        const int last = std::min(w, int(std::ceil(std::max(p, q) - 0.5f)));
        const float z0 = a.shift + (py - a.y) * zy + (0.5f - a.x) * zx;
        const float v0 = (py - h * 0.5f) * iz + (h - 1) * 0.5f;
        for (int x = first; x < last; ++x) {
            const float z = z0 + x * zx;
            const float u = std::clamp((x - (w - 1) * 0.5f) * iz + (w - 1) * 0.5f - z * dx, 0.0f, float(w - 1));
            const float v = std::clamp(v0 - z * dy, 0.0f, float(h - 1));
            const int ix = int(u), iy = int(v), fx = int((u - ix) * 256), fy = int((v - iy) * 256);
            const auto* tl = &plane.pixels[(iy * w + ix) * 4];
            const auto* tr = ix + 1 < w ? tl + 4 : tl;
            const int row = iy + 1 < h ? w * 4 : 0;
            auto* dst = &pixels[(y * w + x) * 4];
            for (int ch = 0; ch < 3; ++ch) {
                const int top = tl[ch] * (256 - fx) + tr[ch] * fx;
                const int bottom = tl[row + ch] * (256 - fx) + tr[row + ch] * fx;
                dst[ch] = uint8_t((top * (256 - fy) + bottom * fy + 32768) >> 16);
            }
            dst[3] = 255;
        }
    }
}

}  // namespace

bool hasSolidBackdrop(const Image& image)
{
    // A large, almost constant color at the perimeter is typical of line art, catalog
    // images and portraits on paper. A real background must have color support well
    // inside the frame too. This rejects letterboxing and small clipped highlights.
    constexpr int n = 80;
    std::array<int, 4096> bins{};
    const auto sample = [&](int x, int y) {
        const int u = (x * 2 + 1) * image.width / (2 * n);
        const int v = (y * 2 + 1) * image.height / (2 * n);
        return &image.rgba[(u + v * image.width) * 4];
    };
    const auto key = [](const uint8_t* p) { return ((p[0] >> 4) << 8) | ((p[1] >> 4) << 4) | (p[2] >> 4); };
    const auto rim = [&](int x, int y) { return x < 4 || x >= n - 4 || y < 4 || y >= n - 4; };
    int total = 0;
    for (int y = 0; y < n; ++y) {
        for (int x = 0; x < n; ++x) {
            if (!rim(x, y)) continue;
            ++bins[key(sample(x, y))];
            ++total;
        }
    }
    const auto top = std::max_element(bins.begin(), bins.end());
    if (*top < total * 0.32f) return false;
    const int tag = int(top - bins.begin());
    std::array<int, 3> color{};
    for (int y = 0; y < n; ++y) {
        for (int x = 0; x < n; ++x) {
            if (!rim(x, y)) continue;
            const auto* p = sample(x, y);
            if (key(p) == tag) for (int c = 0; c < 3; ++c) color[c] += p[c];
        }
    }
    for (int& v : color) v = (v + *top / 2) / *top;
    int border = 0, center = 0;
    for (int y = 0; y < n; ++y) {
        for (int x = 0; x < n; ++x) {
            const auto* p = sample(x, y);
            int d = 0;
            for (int c = 0; c < 3; ++c) d += (color[c] - p[c]) * (color[c] - p[c]);
            if (d <= 48) {
                if (rim(x, y)) ++border;
                else ++center;
            }
        }
    }
    return border >= total * 0.36f && center >= (n * n - total) * 0.125f;
}

std::vector<float> surface(const Depth& depth)
{
    if (depth.size() < kDepthBytes) throw std::invalid_argument("DEPTH_SIZE");
    // Low-pass the *depth*, never the RGB image. A single continuous projection
    // preserves crosses, ink contours and thin strands even at maximum tilt.
    std::vector<float> z(kVertices), tmp(kVertices);
    std::array<int, kVertices> counts{};
    for (int y = 0; y < kDepthSize; ++y) {
        const int j = ((y * 2 + 1) * kGrid + kDepthSize) / (kDepthSize * 2);
        for (int x = 0; x < kDepthSize; ++x) {
            const int i = ((x * 2 + 1) * kGrid + kDepthSize) / (kDepthSize * 2);
            const int at = j * kGridSide + i;
            z[at] += depth[y * kDepthSize + x];
            ++counts[at];
        }
    }
    for (int i = 0; i < kVertices; ++i) z[i] /= 255.0f * counts[i];
    // Four box convolutions approximate a Gaussian. The maximum local slope is
    // bounded, so triangles cannot turn inside-out even under diagonal motion.
    constexpr int radius = 2;
    for (int pass = 0; pass < 4; ++pass) {
        for (int dir : { 1, kGridSide }) {
            for (int j = 0; j < kGridSide; ++j) {
                for (int i = 0; i < kGridSide; ++i) {
                    const int x = dir == 1 ? i : j;
                    const int row = j * kGridSide + i - x * dir;
                    float sum = 0;
                    for (int k = -radius; k <= radius; ++k)
                        sum += z[row + std::clamp(x + k, 0, kGrid) * dir];
                    tmp[row + x * dir] = sum / (2 * radius + 1);
                }
            }
            z.swap(tmp);
        }
    }
    for (float& v : z) v = (v - 0.40f) * 0.044f;
    return z;
}

void drawSurface(const Plane& p, int w, int h, float sx, float sy, float zoom, std::vector<uint8_t>& out)
{
    if (p.mesh.size() != kVertices || p.width != w || p.height != h) throw std::invalid_argument("GRID_SIZE");
    if (zoom == 1 && sx == 0 && sy == 0) {
        out = p.pixels;
        return;
    }
    std::array<Vertex, kVertices> grid{};
    for (int j = 0; j <= kGrid; ++j) {
        for (int i = 0; i <= kGrid; ++i) {
            const int at = j * kGridSide + i;
            const float shift = p.mesh[at];
            const float x = w * (float(i) / kGrid - 0.5f) + sx * shift;
            const float y = h * (float(j) / kGrid - 0.5f) + sy * shift;
            grid[at] = {w * 0.5f + zoom * x, h * 0.5f + zoom * y, shift};
        }
    }
    for (int j = 0; j < kGrid; ++j) {
        for (int i = 0; i < kGrid; ++i) {
            const auto* v = &grid[j * kGridSide + i];
            triangle(v[0], v[kGridSide], v[kGridSide + 1], p, sx, sy, 1 / zoom, out);
            triangle(v[0], v[kGridSide + 1], v[1], p, sx, sy, 1 / zoom, out);
        }
    }
}

}  // namespace spatial
