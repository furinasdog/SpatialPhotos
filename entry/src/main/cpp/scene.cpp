#include "scene.h"
#include "superres.h"
#include "surface.h"
#include "repair.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <stdexcept>

namespace spatial {
namespace {

using Pixel = std::array<uint8_t, 4>;
constexpr int kUnit = 256;
constexpr float kTau = 6.28318530718f;

const uint8_t* pixelAt(const Image& image, int x, int y)
{
    return &image.rgba[(y * image.width + x) * 4];
}

void storeColor(uint8_t* dst, const uint8_t* src, int alpha)
{
    for (int c = 0; c < 3; ++c) {
        dst[c] = static_cast<uint8_t>((int(src[c]) * alpha + 127) / 255);
    }
    dst[3] = static_cast<uint8_t>(alpha);
}

struct Range {
    int lo = 255;
    int hi = 0;
};

// A small atlas marks just the tiles where an occluding contour is likely. Keeping it in
// model space makes the refinement independent of the output image's aspect and resolution.
constexpr int kTile = 8;
constexpr int kSide = (kDepthSize + kTile - 1) / kTile;
using Edges = std::vector<Range>;

Edges edgeAtlas(const Depth& depth)
{
    Edges atlas(kSide * kSide);
    for (int by = 0; by < kSide; ++by) {
        for (int bx = 0; bx < kSide; ++bx) {
            Range& r = atlas[by * kSide + bx];
            for (int y = std::max(0, (by - 1) * kTile); y < std::min(kDepthSize, (by + 2) * kTile); ++y) {
                for (int x = std::max(0, (bx - 1) * kTile); x < std::min(kDepthSize, (bx + 2) * kTile); ++x) {
                    const int z = depth[y * kDepthSize + x];
                    r.lo = std::min(r.lo, z);
                    r.hi = std::max(r.hi, z);
                }
            }
        }
    }
    return atlas;
}

// On opposite sides of an occlusion the mean of the depths describes empty space. Vote
// for a surface using the photo's original color, then estimate depth within that surface.
float refine(const Image& image, const Depth& depth, int x, int y, int cx, int cy, Range r,
             const std::array<int, kDepthSize>& xs, const std::array<int, kDepthSize>& ys)
{
    const auto* center = pixelAt(image, x, y);
    const int mid = (r.lo + r.hi) / 2;
    cx &= ~1;
    cy &= ~1;
    float sum[2]{}, weights[2]{};
    for (int j = std::max(cy - 10, 0); j <= std::min(kDepthSize - 1, cy + 10); j += 2) {
        for (int i = std::max(cx - 10, 0); i <= std::min(kDepthSize - 1, cx + 10); i += 2) {
            const auto* sample = pixelAt(image, xs[i], ys[j]);
            const int dr = center[0] - sample[0], dg = center[1] - sample[1], db = center[2] - sample[2];
            const int d2 = dr * dr + dg * dg + db * db;
            const int z = depth[j * kDepthSize + i];
            const int k = z > mid;
            const float affinity = 1.0f / (900.0f + d2);
            const float proximity = 1.0f / (24.0f + (cx - i) * (cx - i) + (cy - j) * (cy - j));
            const float weight = proximity * affinity * affinity * (25 + std::abs(z - mid));
            sum[k] += z * weight;
            weights[k] += weight;
        }
    }
    const int side = weights[1] * 1.15f > weights[0];
    return sum[side] / weights[side];
}

// Thin strands can be narrower than a depth texel. Bound changes along a connected
// run of similar colors while preserving genuine jumps across the photo's edges.
void connectContours(const Image& image, std::vector<uint16_t>& field)
{
    const int w = image.width, h = image.height;
    const int falloff = std::clamp(8400 / std::min(w, h), 5, 48);
    const int radius = std::max(2, (std::min(w, h) + 64) / 128);
    for (int d : { 1, -1 }) {
        for (int y = d > 0 ? 1 : h - 2; y >= 0 && y < h; y += d) {
            for (int x = d > 0 ? 1 : w - 2; x > 0 && x < w - 1; x += d) {
                const int i = y * w + x;
                const int row = i - d * w;
                int z = field[i];
                const auto* p = &image.rgba[i * 4];
                // Only bridge narrow structures with unlike colors on both sides. This stops
                // a gradual gradient in sky or water from pulling the background forward.
                if (std::max({field[row - 1], field[row], field[row + 1], field[i - d]}) <= z + falloff) continue;
                const auto distinct = [&](int delta) {
                    const auto* a = &image.rgba[(i - delta) * 4];
                    const auto* b = &image.rgba[(i + delta) * 4];
                    return (p[0] - a[0]) * (p[0] - b[0]) + (p[1] - a[1]) * (p[1] - b[1]) +
                           (p[2] - a[2]) * (p[2] - b[2]) > 2600;
                };
                if (!(x >= radius && x + radius < w && distinct(radius)) &&
                    !(y >= radius && y + radius < h && distinct(radius * w))) continue;
                for (int j : { row - 1, row, row + 1, i - d }) {
                    if (field[j] <= z + falloff) continue;
                    const auto* q = &image.rgba[j * 4];
                    const int dr = p[0] - q[0], dg = p[1] - q[1], db = p[2] - q[2];
                    const int diff = dr * dr + dg * dg + db * db;
                    if (diff > 1660) continue;
                    z = std::max(z, field[j] - falloff - (diff >> 4));
                }
                field[i] = static_cast<uint16_t>(z);
            }
        }
    }
}

// Erode both sides of a high-disparity contour to form reliable seeds, then propagate
// only through similar colors. A cost cap preserves isolated fine objects that have no core.
void snapEdges(const Image& image, std::vector<uint16_t>& field)
{
    const int w = image.width, h = image.height, jump = 4 * kUnit;
    const int radius = std::clamp(std::min(w, h) / 64, 3, 30);
    std::vector<uint8_t> distance(w * h, uint8_t(radius));
    for (int i = 0; i < w * h; ++i) {
        if (i % w != 0 && std::abs(int(field[i]) - field[i - 1]) > jump) {
            distance[i] = distance[i - 1] = 0;
        }
        if (i >= w && std::abs(int(field[i]) - field[i - w]) > jump) {
            distance[i] = distance[i - w] = 0;
        }
    }
    for (int i = 0; i < w * h; ++i) {
        int d = distance[i];
        if (i >= w) d = std::min(d, distance[i - w] + 1);
        if (i % w != 0) d = std::min(d, distance[i - 1] + 1);
        distance[i] = uint8_t(d);
    }
    struct Candidate { uint16_t cost, z; };
    std::vector<Candidate> best(w * h);
    for (int i = w * h - 1; i >= 0; --i) {
        int d = distance[i];
        if (i + w < w * h) d = std::min(d, distance[i + w] + 1);
        if (i % w + 1 < w) d = std::min(d, distance[i + 1] + 1);
        distance[i] = uint8_t(d);
        best[i] = {uint16_t(d >= radius ? 0 : 1250 + (radius - d) * 44), field[i]};
    }
    for (int dir : {1, -1, 1, -1}) {
        for (int i = dir > 0 ? 0 : w * h - 1; i >= 0 && i < w * h; i += dir) {
            if (distance[i] == radius) continue;
            const auto* p = &image.rgba[i * 4];
            const auto visit = [&](int j, int step) {
                if (best[j].cost + step >= best[i].cost) return;
                const auto* q = &image.rgba[j * 4];
                const int dr = p[0] - q[0], dg = p[1] - q[1], db = p[2] - q[2];
                const int cost = best[j].cost + step + ((dr * dr + dg * dg + db * db) >> 3);
                if (cost < best[i].cost) best[i] = {uint16_t(cost), best[j].z};
            };
            const int x = i % w, j = i - w * dir;
            if (x - dir >= 0 && x - dir < w) visit(i - dir, 9);
            if (j < 0 || j >= w * h) continue;
            visit(j, 9);
            if (x > 0) visit(j - 1, 13);
            if (x + 1 < w) visit(j + 1, 13);
        }
    }
    for (int i = 0; i < w * h; ++i) {
        if (std::abs(int(best[i].z) - field[i]) > 2 * kUnit) field[i] = best[i].z;
    }
}

// Joint bilateral upsampling avoids stretching foreground edges across high-contrast silhouettes.
// The weights are only evaluated at discontinuities; smooth patches use bilinear interpolation.
std::vector<uint16_t> upsample(const Image& image, const Depth& depth)
{
    const int w = image.width, h = image.height;
    std::vector<uint16_t> field(w * h);
    const auto atlas = edgeAtlas(depth);
    std::array<int, kDepthSize> xs{}, ys{};
    for (int i = 0; i < kDepthSize; ++i) {
        xs[i] = std::min(w - 1, ((2 * i + 1) * w) / (2 * kDepthSize));
        ys[i] = std::min(h - 1, ((2 * i + 1) * h) / (2 * kDepthSize));
    }
    for (int y = 0; y < h; ++y) {
        const float gy = std::clamp((y + 0.5f) * kDepthSize / h - 0.5f, 0.0f, float(kDepthSize - 1));
        const int j = std::min(int(gy), kDepthSize - 2);
        const float fy = gy - j;
        for (int x = 0; x < w; ++x) {
            const float gx = std::clamp((x + 0.5f) * kDepthSize / w - 0.5f, 0.0f, float(kDepthSize - 1));
            const int i = std::min(int(gx), kDepthSize - 2);
            const float fx = gx - i;
            const auto boundsZ = atlas[(j / kTile) * kSide + i / kTile];
            if (boundsZ.hi - boundsZ.lo > 70) {
                const float z = refine(image, depth, x, y, i, j, boundsZ, xs, ys);
                field[y * w + x] = static_cast<uint16_t>(z * ((kLevels - 1) * kUnit / 255.0f) + 0.5f);
                continue;
            }
            const auto* d = &depth[j * kDepthSize + i];
            const int v[] = { d[0], d[1], d[kDepthSize], d[kDepthSize + 1] };
            float a[] = { (1 - fx) * (1 - fy), fx * (1 - fy), (1 - fx) * fy, fx * fy };
            const auto bounds = std::minmax_element(v, v + 4);
            if (*bounds.second - *bounds.first > 9) {
                const auto* center = pixelAt(image, x, y);
                for (int k = 0; k < 4; ++k) {
                    const auto* p = pixelAt(image, xs[i + k % 2], ys[j + k / 2]);
                    const int dr = center[0] - p[0], dg = center[1] - p[1], db = center[2] - p[2];
                    a[k] = (a[k] + 0.006f) / (850 + dr * dr + dg * dg + db * db);
                }
            }
            const float z = (v[0] * a[0] + v[1] * a[1] + v[2] * a[2] + v[3] * a[3]) /
                            (a[0] + a[1] + a[2] + a[3]);
            field[y * w + x] = static_cast<uint16_t>(z * ((kLevels - 1) * kUnit / 255.0f) + 0.5f);
        }
    }
    connectContours(image, field);
    snapEdges(image, field);
    connectContours(image, field);
    // Move the single mixed antialiasing row with the foreground. Leaving it on a far
    // plane produces a dotted second silhouette when the two surfaces separate.
    std::vector<uint16_t> closed = field;
    for (int y = 1; y < h - 1; ++y) {
        for (int x = 1; x < w - 1; ++x) {
            const int i = y * w + x;
            const uint16_t nearest = std::max({field[i - 1], field[i + 1], field[i - w], field[i + w]});
            if (nearest - field[i] > 4 * kUnit) closed[i] = nearest;
        }
    }
    return closed;
}

struct Bounds {
    int left;
    int top;
    int right = -1;
    int bottom = -1;

    void include(int x, int y)
    {
        left = std::min(left, x);
        top = std::min(top, y);
        right = std::max(right, x);
        bottom = std::max(bottom, y);
    }
};

struct Patch {
    int dx = 0;
    int dy = 0;
    int depth = -1;
    int distance = 0;
    float score = 1e20f;
};

// Match small, overlapping patches entirely on the far side of the silhouette. Evaluating
// one offset per grid point keeps the work proportional to the disoccluded perimeter.
void synthesize(const Image& image, const std::vector<uint16_t>& field, std::vector<Pixel>& plate,
                const std::vector<uint16_t>& back, const std::vector<int>& hidden)
{
    if (hidden.empty()) return;
    const int w = image.width, h = image.height;
    const int cell = std::clamp(std::min(w, h) / 52, 4, 38);
    const int columns = (w + cell - 1) / cell + 1;
    const int rows = (h + cell - 1) / cell + 1;
    std::vector<Patch> grid(columns * rows);
    for (int i : hidden) {
        const int x = i % w, y = i / w, at = (y / cell) * columns + x / cell;
        for (int k : {at, at + 1, at + columns, at + columns + 1}) {
            auto& patch = grid[k];
            const int distance = std::abs(x - k % columns * cell) + std::abs(y - k / columns * cell);
            if (patch.depth < 0 || distance < patch.distance) {
                patch.depth = back[i];
                patch.distance = distance;
            }
        }
    }
    for (int k = 0; k < int(grid.size()); ++k) {
        auto& patch = grid[k];
        if (patch.depth < 0) continue;
        const int cx = k % columns * cell, cy = k / columns * cell;
        const auto match = [&](int dx, int dy) {
            if (cx + dx < cell || cy + dy < cell || cx + dx + cell >= w || cy + dy + cell >= h) return;
            int error = 0, count = 0;
            for (int ty = -2; ty <= 2; ++ty) {
                for (int tx = -2; tx <= 2; ++tx) {
                    const int x = cx + tx * cell / 2, y = cy + ty * cell / 2;
                    const int j = (y + dy) * w + x + dx;
                    if (field[j] > patch.depth + 2 * kUnit || plate[j][3]) return;
                    if (x < 0 || y < 0 || x >= w || y >= h) continue;
                    const int i = y * w + x;
                    if (!plate[i][3] && field[i] > patch.depth + 2 * kUnit) continue;
                    const auto* p = plate[i][3] ? plate[i].data() : &image.rgba[i * 4];
                    const auto* q = &image.rgba[j * 4];
                    const int dr = p[0] - q[0], dg = p[1] - q[1], db = p[2] - q[2];
                    const int weight = plate[i][3] ? 1 : 3;
                    error += std::min(2800, dr * dr + dg * dg + db * db) * weight;
                    count += weight;
                }
            }
            if (!count) return;
            float score = float(error) / count + 11.0f * (dx * dx + dy * dy) / (cell * cell);
            if ((k > 0 && grid[k - 1].dx == dx && grid[k - 1].dy == dy) ||
                (k >= columns && grid[k - columns].dx == dx && grid[k - columns].dy == dy)) {
                score *= 0.76f;
            }
            if (score < patch.score) {
                patch.score = score;
                patch.dx = dx;
                patch.dy = dy;
            }
        };
        for (int oy = -7; oy <= 7; ++oy) {
            for (int ox = -7; ox <= 7; ++ox) {
                if (ox != 0 || oy != 0) match(ox * cell, oy * cell);
            }
        }
    }
    // Blend the four overlapping predictions. Texture is always sampled from the source,
    // never from a previously reconstructed pixel or a different foreground object.
    for (int i : hidden) {
        const int x = i % w, y = i / w, at = (y / cell) * columns + x / cell;
        const int fx = x % cell, fy = y % cell;
        int r = 0, g = 0, b = 0, total = 0;
        const auto add = [&](int index, int weight) {
            const auto& p = grid[index];
            if (p.score > 1e10f || weight == 0) return;
            const int j = i + p.dy * w + p.dx;
            if (field[j] > back[i] + 2 * kUnit || plate[j][3]) return;
            const auto* color = &image.rgba[j * 4];
            total += weight;
            r += weight * color[0];
            g += weight * color[1];
            b += weight * color[2];
        };
        add(at, (cell - fx) * (cell - fy));
        add(at + 1, fx * (cell - fy));
        add(at + columns, (cell - fx) * fy);
        add(at + columns + 1, fx * fy);
        if (total < cell * cell / 8) continue;
        const auto mix = [&](int sum, int fallback) {
            return uint8_t((sum * 7 / total + fallback + 4) / 8);
        };
        plate[i] = {mix(r, plate[i][0]), mix(g, plate[i][1]), mix(b, plate[i][2]), 255};
    }
}

Pixel sample(const uint8_t* rgba, int w, int h, float x, float y);

// Estimate a common background behind discontinuities. All depth planes share it, so
// small errors in a silhouette cannot extrude one fringe pixel over a large area.
std::vector<Pixel> backfill(const Image& image, const std::vector<uint16_t>& field, std::vector<int>& queue,
                            const Depth* extra = nullptr, float reachFactor = 1.6f)
{
    const int w = image.width, h = image.height;
    const int jump = 3 * kUnit;
    const int radius = std::max(2, (std::min(w, h) + 128) / 256);
    const int reach = static_cast<int>(std::ceil(std::min(w, h) * kTravel * reachFactor)) + 3;
    std::vector<Pixel> plate(w * h);
    std::vector<uint16_t> back(w * h);
    for (int y = 0; y < h; ++y) {
        for (int x = 0; x < w; ++x) {
            const int i = y * w + x;
            const int maxDepth = field[i] - jump;
            if (maxDepth < 0) continue;
            if ((x == 0 || field[i - 1] > maxDepth) && (x == w - 1 || field[i + 1] > maxDepth) &&
                (y == 0 || field[i - w] > maxDepth) && (y == h - 1 || field[i + w] > maxDepth)) {
                continue;
            }
            // Prefer clean pixels inside the far region to mixed antialiasing colors on the edge.
            int count = 0, red = 0, green = 0, blue = 0, sum = 0;
            for (int ny = std::max(0, y - radius); ny <= std::min(h - 1, y + radius); ++ny) {
                for (int nx = std::max(0, x - radius); nx <= std::min(w - 1, x + radius); ++nx) {
                    const int j = ny * w + nx;
                    if (field[j] > maxDepth) continue;
                    const auto* p = &image.rgba[j * 4];
                    const int weight = 1 + std::abs(nx - x) + std::abs(ny - y);
                    count += weight;
                    red += p[0] * weight;
                    green += p[1] * weight;
                    blue += p[2] * weight;
                    sum += field[j] * weight;
                }
            }
            if (!count) continue;
            back[i] = static_cast<uint16_t>(sum / count);
            plate[i] = { uint8_t(red / count), uint8_t(green / count), uint8_t(blue / count), 255 };
            queue.push_back(i);
        }
    }
    size_t current = 0;
    for (int step = 1; step <= reach && current < queue.size(); ++step) {
        const size_t end = queue.size();
        while (current < end) {
            const int i = queue[current++];
            const int x = i % w, y = i / w;
            const auto grow = [&](int j) {
                if (plate[j][3] || field[j] < back[i] + jump) return;
                plate[j] = plate[i];
                back[j] = back[i];
                queue.push_back(j);
            };
            if (x > 0) grow(i - 1);
            if (x + 1 < w) grow(i + 1);
            if (y > 0) grow(i - w);
            if (y + 1 < h) grow(i + w);
        }
    }
    // Diffuse only the hidden region. Visible pixels remain byte-identical at neutral pose.
    for (int pass = 0; pass < 4; ++pass) {
        const int d = 1 << (pass % 3);
        for (size_t k = 0; k < queue.size(); ++k) {
            const int i = queue[pass % 2 ? queue.size() - k - 1 : k];
            const int x = i % w, y = i / w;
            int count = 2, r = plate[i][0] * 2, g = plate[i][1] * 2, b = plate[i][2] * 2;
            const auto mix = [&](int j) {
                if (!plate[j][3]) return;
                ++count;
                r += plate[j][0];
                g += plate[j][1];
                b += plate[j][2];
            };
            if (x >= d) mix(i - d);
            if (x + d < w) mix(i + d);
            if (y >= d) mix(i - w * d);
            if (y + d < h) mix(i + w * d);
            plate[i] = { uint8_t((r + count/2) / count), uint8_t((g + count/2) / count),
                         uint8_t((b + count/2) / count), 255 };
        }
    }
    synthesize(image, field, plate, back, queue);
    if (extra && extra->size() == kRepairBytes) {
        const int cut = (*extra)[kDepthBytes + 4] * (kLevels - 1) * kUnit / 255;
        const auto* rgb = extra->data() + kRepairOffset;
        for (int i : queue) {
            if (field[i] <= cut || back[i] > cut) continue;
            const float u = (i % w + 0.5f) * kRepairSize / w - 0.5f;
            const float v = (i / w + 0.5f) * kRepairSize / h - 0.5f;
            const Pixel fill = sample(rgb, kRepairSize, kRepairSize, u, v);
            if (fill[3] < 254) continue;
            // Blend a little source-grain detail back into the low-resolution
            // neural fill, without touching any RGB on the visible foreground.
            for (int k = 0; k < 3; ++k) plate[i][k] = uint8_t((fill[k] * 7 + plate[i][k] + 4) / 8);
        }
    }
    queue.clear();
    return plate;
}

// Grow color from the far side of a depth discontinuity into the covered area.
// Never propagate foreground pixels into visible background. The extra border is
// limited by the actual relative travel of the two planes plus a sampling margin.
void extend(std::vector<Pixel>& pixels, const std::vector<uint16_t>& field, int w, int h,
            int level, Bounds& box, std::vector<int>& queue, const std::vector<Pixel>& plate, float reachFactor)
{
    const int origin = level * kUnit;
    const int threshold = origin + kUnit;
    const float step = std::min(w, h) * kTravel / ((kLevels - 1) * kUnit);
    const int maxRadius = static_cast<int>(std::ceil(kUnit * (kLevels - 1 - level) * step * reachFactor)) + 3;
    queue.clear();
    for (int y = box.top; y <= box.bottom; ++y) {
        for (int x = box.left; x <= box.right; ++x) {
            const int i = y * w + x;
            if (pixels[i][3] != 255) {
                continue;
            }
            if ((x > 0 && field[i - 1] >= threshold) || (x + 1 < w && field[i + 1] >= threshold) ||
                (y > 0 && field[i - w] >= threshold) || (y + 1 < h && field[i + w] >= threshold)) {
                queue.push_back(i);
            }
        }
    }
    size_t current = 0;
    for (int r = 1; r <= maxRadius && current < queue.size(); ++r) {
        const size_t end = queue.size();
        while (current < end) {
            const int at = queue[current++];
            const int x = at % w, y = at / w;
            const auto spread = [&](int next, int nx, int ny) {
                if (pixels[next][3] || field[next] < threshold ||
                    r > (field[next] - origin) * step * reachFactor + 3.0f) {
                    return;
                }
                pixels[next] = plate[next][3] ? plate[next] : pixels[at];
                queue.push_back(next);
                box.include(nx, ny);
            };
            if (x > 0) spread(at - 1, x - 1, y);
            if (x + 1 < w) spread(at + 1, x + 1, y);
            if (y > 0) spread(at - w, x, y - 1);
            if (y + 1 < h) spread(at + w, x, y + 1);
        }
    }
}

// Bilinear texture sampling. Fractional camera positions keep slow motion smooth.
Pixel sample(const uint8_t* rgba, int w, int h, float x, float y)
{
    x = std::clamp(x, 0.0f, float(w - 1));
    y = std::clamp(y, 0.0f, float(h - 1));
    const int x0 = int(x), y0 = int(y);
    const int fx = int((x - x0) * kUnit), fy = int((y - y0) * kUnit);
    const auto* a = rgba + (y0 * w + x0) * 4;
    const auto* b = x0 + 1 < w ? a + 4 : a;
    const int row = y0 + 1 < h ? w * 4 : 0;
    Pixel result{};
    for (int c = 0; c < 4; ++c) {
        const int top = a[c] * (kUnit - fx) + b[c] * fx;
        const int bottom = a[c + row] * (kUnit - fx) + b[c + row] * fx;
        result[c] = static_cast<uint8_t>((top * (kUnit - fy) + bottom * fy + 32768) >> 16);
    }
    return result;
}

}  // namespace

void Image::validate(int maxEdge, int maxPixels) const
{
    if (width < 2 || height < 2 || width > maxEdge || height > maxEdge || width * height > maxPixels ||
        rgba.size() != static_cast<size_t>(width * height) * 4) {
        throw std::invalid_argument("IMAGE_SIZE");
    }
}

void fromBgra(Image& image, bool wide)
{
    if (wide) image.validate(kBitmapEdge, kBitmapArea);
    else image.validate();
    for (size_t i = 0; i < image.rgba.size(); i += 4) {
        std::swap(image.rgba[i], image.rgba[i + 2]);
    }
}

// Materialize the same repaired pixels as the renderer for portable archives.
// Only areas a camera can expose are synthesized. Preserve visible colors.
Image background(const Image& image, const Depth& depth)
{
    image.validate();
    if (!validDepth(depth)) throw std::invalid_argument("DEPTH_SIZE");
    Image result = image;
    if (!hasSolidBackdrop(image)) {
        const auto field = upsample(image, depth);
        std::vector<int> queue;
        const auto plate = backfill(image, field, queue, &depth);
        for (size_t i = 0; i < plate.size(); ++i) {
            if (plate[i][3]) std::memcpy(result.rgba.data() + i * 4, plate[i].data(), 4);
        }
    }
    for (size_t i = 3; i < result.rgba.size(); i += 4) result.rgba[i] = 255;
    return result;
}

void split(const Image& image, const Depth& depth, const PlaneSink& emit, bool extended)
{
    image.validate();
    if (!validDepth(depth)) {
        throw std::invalid_argument("DEPTH_SIZE");
    }
    const int w = image.width, h = image.height;
    if (hasSolidBackdrop(image)) {
        Plane p{0, 0, w, h, 0, image.rgba, surface(depth)};
        for (size_t i = 3; i < p.pixels.size(); i += 4) p.pixels[i] = 255;
        emit(std::move(p));
        return;
    }
    const auto field = upsample(image, depth);
    std::vector<Pixel> scratch(w * h);
    std::vector<int> queue;
    // Cover a diagonal sweep at twice the maximum displacement when enabled.
    const float reachFactor = extended ? 3.6f : 1.6f;
    const auto plate = backfill(image, field, queue, &depth, reachFactor);
    for (int layer = 0; layer < kLevels; ++layer) {
        std::fill(scratch.begin(), scratch.end(), Pixel{});
        Bounds box{ w, h };
        for (int y = 0; y < h; ++y) {
            for (int x = 0; x < w; ++x) {
                const int i = y * w + x;
                const int distance = int(field[i]) - layer * kUnit;
                if (distance <= -kUnit || distance >= kUnit) {
                    continue;
                }
                const int alpha = std::min(255, kUnit + distance);
                storeColor(scratch[i].data(), image.rgba.data() + i * 4, alpha);
                box.include(x, y);
            }
        }
        if (layer + 1 < kLevels && box.right >= 0) {
            extend(scratch, field, w, h, layer, box, queue, plate, reachFactor);
        }
        if (layer == 0) {
            // A full backplate also protects against cracks at very thin silhouettes.
            for (int i = 0; i < w * h; ++i) {
                if (scratch[i][3]) continue;
                if (plate[i][3]) scratch[i] = plate[i];
                else storeColor(scratch[i].data(), image.rgba.data() + i * 4, 255);
            }
            box = { 0, 0, w - 1, h - 1 };
        }
        if (box.right < 0) continue;
        const int pw = box.right - box.left + 1, ph = box.bottom - box.top + 1;
        const float shift = (float(layer) / (kLevels - 1) - kAnchor) * kTravel;
        Plane plane{ box.left, box.top, pw, ph, shift, std::vector<uint8_t>(pw * ph * 4) };
        for (int y = 0; y < ph; ++y) {
            std::memcpy(plane.pixels.data() + y * pw * 4, scratch[(box.top + y) * w + box.left].data(), pw * 4);
        }
        emit(std::move(plane));
    }
}

Pose orbit(int frame, int count, float power)
{
    const float theta = kTau * frame / std::max(1, count);
    return { 0.96f * std::sin(theta), 0.52f * std::cos(theta), power };
}

void composite(const std::vector<Plane>& planes, int width, int height, Pose pose, std::vector<uint8_t>& rgba)
{
    if (planes.empty() || width < 2 || height < 2 || width > kMaxEdge || height > kMaxEdge ||
        width * height > kMaxPixels || !std::isfinite(pose.power) || !std::isfinite(pose.x) || !std::isfinite(pose.y)) {
        throw std::invalid_argument("FRAME_INPUT");
    }
    rgba.resize(width * height * 4);
    const float power = std::clamp(pose.power, 0.0f, 2.0f);
    const float invZoom = 1.0f / (1 + kOverscan * power);
    const float cx = (width - 1) * 0.5f, cy = (height - 1) * 0.5f;
    const float sx = std::clamp(pose.x, -1.0f, 1.0f) * std::min(width, height) * power;
    const float sy = std::clamp(pose.y, -1.0f, 1.0f) * std::min(width, height) * power * kVertical;
    for (const auto& plane : planes) {
        if (!plane.mesh.empty()) {
            drawSurface(plane, width, height, sx, sy, 1 / invZoom, rgba);
            continue;
        }
        const float ox = cx * (1 - invZoom) - plane.left - sx * plane.shift;
        const float oy = cy * (1 - invZoom) - plane.top - sy * plane.shift;
        const int first = std::max(0, int(std::ceil((-0.5f - ox) / invZoom)));
        const int last = std::min(width, int(std::ceil((plane.width - 0.5f - ox) / invZoom)));
        const int y0 = std::max(0, int(std::ceil((-0.5f - oy) / invZoom)));
        const int y1 = std::min(height, int(std::ceil((plane.height - 0.5f - oy) / invZoom)));
        for (int y = y0; y < y1; ++y) {
            const float v = y * invZoom + oy;
            auto* row = rgba.data() + y * width * 4;
            const int ty = std::clamp(int(v), 0, plane.height - 1);
            const auto* top = plane.pixels.data() + ty * plane.width * 4;
            const auto* next = ty + 1 < plane.height ? top + plane.width * 4 : top;
            for (int x = first; x < last; ++x) {
                const float u = x * invZoom + ox;
                const int a = std::clamp(int(u), 0, plane.width - 1) * 4 + 3;
                const int b = std::min(a + 4, plane.width * 4 - 1);
                if (!(top[a] | top[b] | next[a] | next[b])) continue;
                const Pixel p = sample(plane.pixels.data(), plane.width, plane.height, u, v);
                auto* dst = row + x * 4;
                for (int c = 0; c < 3; ++c) {
                    dst[c] = static_cast<uint8_t>(std::min(255, p[c] + (int(dst[c]) * (255 - p[3]) + 127) / 255));
                }
                dst[3] = 255;
            }
        }
    }
}

Image crop(const Image& input, const Crop& area)
{
    input.validate();
    if (area.width < 2 || area.height < 2 || area.width > kMaxEdge || area.height > kMaxEdge ||
        area.width * area.height > kMaxPixels || !std::isfinite(area.panX) || !std::isfinite(area.panY)) {
        throw std::invalid_argument("CROP_SIZE");
    }
    Image out{ area.width, area.height, std::vector<uint8_t>(area.width * area.height * 4) };
    const float s = std::min(float(input.width) / area.width, float(input.height) / area.height);
    const float left = (input.width - s * area.width) * std::clamp(area.panX, 0.0f, 1.0f);
    const float top = (input.height - s * area.height) * std::clamp(area.panY, 0.0f, 1.0f);
    for (int y = 0; y < area.height; ++y) {
        for (int x = 0; x < area.width; ++x) {
            const auto p = sample(input.rgba.data(), input.width, input.height,
                                  left + (x + 0.5f) * s - 0.5f, top + (y + 0.5f) * s - 0.5f);
            std::memcpy(out.rgba.data() + (y * area.width + x) * 4, p.data(), 4);
        }
    }
    return out;
}

// BT.601 limited range. Padding is deterministic even on encoders with aligned strides.
void toNv12(const uint8_t* rgba, int width, int height, uint8_t* output, int stride, int slice)
{
    if (!rgba || !output || width < 2 || height < 2 || width % 2 || height % 2 ||
        width > stride || height > slice || stride > 8192 || slice > 8192 || slice % 2) {
        throw std::invalid_argument("YUV_STRIDE");
    }
    auto* uv = output + stride * slice;
    if (stride != width || slice != height) {
        std::memset(output, 16, stride * slice);
        std::memset(uv, 128, stride * slice / 2);
    }
    for (int y = 0; y < height; y += 2) {
        for (int x = 0; x < width; x += 2) {
            int r = 0, g = 0, b = 0;
            for (int dy = 0; dy < 2; ++dy) {
                const auto* p = rgba + ((y + dy) * width + x) * 4;
                auto* yy = output + (y + dy) * stride + x;
                for (int dx = 0; dx < 2; ++dx, p += 4) {
                    yy[dx] = static_cast<uint8_t>(16 + ((66 * p[0] + 129 * p[1] + 25 * p[2] + 128) >> 8));
                    r += p[0];
                    g += p[1];
                    b += p[2];
                }
            }
            auto* pair = uv + y / 2 * stride + x;
            pair[0] = static_cast<uint8_t>(128 + ((-38 * r - 74 * g + 112 * b + 512) >> 10));
            pair[1] = static_cast<uint8_t>(128 + ((112 * r - 94 * g - 18 * b + 512) >> 10));
        }
    }
}

}  // namespace spatial
