#include "repair.h"
#include "surface.h"
#include "superres.h"

#include "acceleration.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <stdexcept>

namespace spatial {
namespace {

// Weight each possible separation plane by how many *actual jumps* it crosses.
// A smooth distance gradient, e.g. a floor, is not a reason to erase the floor.
int chooseCut(const Depth& d)
{
    std::array<double, 256> votes{};
    std::array<int, 256> distribution{};
    constexpr int stride = 6;
    const auto vote = [&](int a, int b) {
        const int lo = std::min(a, b), hi = std::max(a, b);
        if (hi - lo < 52) return;
        const double weight = double(hi - lo - 36) / 128;
        for (int t = lo + 10; t < hi - 9; ++t) {
            const double centrality = 1 - std::abs(double(t * 2 - lo - hi) / (hi - lo));
            votes[t] += weight * weight * (0.6 + 0.4 * centrality);
        }
    };
    for (int y = 0; y < kDepthSize; ++y) {
        for (int x = 0; x < kDepthSize; ++x) {
            const int i = y * kDepthSize + x;
            ++distribution[d[i]];
            if (x >= stride) vote(d[i], d[i - stride]);
            if (y >= stride) vote(d[i], d[i - stride * kDepthSize]);
        }
    }
    int distant = 0;
    int best = -1;
    double maxVote = 36;
    for (int t = 0; t < 255; ++t) {
        distant += distribution[t];
        if (t < 26 || t > 232 || distant < kDepthBytes * 0.40 || distant > kDepthBytes * 0.997) continue;
        if (votes[t] > maxVote) {
            best = t;
            maxVote = votes[t];
        }
    }
    return best;
}

}  // namespace

Occluder occlusionMask(const Image& image, const Depth& depth)
{
    image.validate();
    if (depth.size() != kDepthBytes) throw std::invalid_argument("DEPTH_SIZE");
    if (hasSolidBackdrop(image)) return {-1, {}};
    const int cut = chooseCut(depth);
    if (cut < 0) return {-1, {}};
    // Dilate before resampling. Even thin features and the mixed edge of a
    // silhouette must be hidden from the model, or their colors bleed into the fill.
    constexpr int pad = 6;
    constexpr int s = kRepairSize;
    std::vector<uint8_t> temp(s * kDepthSize), mask(s * s);
    const auto coord = [](int i) { return (i * 2 + 1) * kDepthSize / (2 * kRepairSize); };
    for (int y = 0; y < kDepthSize; ++y) {
        for (int x = 0; x < s; ++x) {
            const int start = std::max(0, coord(x) - pad);
            const int end = std::min(kDepthSize - 1, coord(x) + pad);
            for (int j = start; j <= end; ++j) {
                if (depth[y * kDepthSize + j] > cut) {
                    temp[y * s + x] = 255;
                    break;
                }
            }
        }
    }
    int count = 0;
    for (int y = 0; y < s; ++y) {
        const int start = std::max(0, coord(y) - pad);
        const int end = std::min(kDepthSize - 1, coord(y) + pad);
        for (int x = 0; x < s; ++x) {
            for (int j = start; j <= end; ++j) {
                if (temp[j * s + x]) {
                    mask[y * s + x] = 255;
                    ++count;
                    break;
                }
            }
        }
    }
    if (count < s * s / 300 || count > s * s * 0.69f) return {-1, {}};
    return {cut, std::move(mask)};
}

static std::vector<uint8_t> predict(const Image& image, const std::vector<uint8_t>& mask, const char* graph,
                     const uint8_t* weights, size_t bytes, bool gpu)
{
    constexpr int s = kRepairSize;
    image.validate();
    if (!graph || !weights || bytes != kRepairWeights) throw std::invalid_argument("MODEL_SIZE");
    if (mask.size() != s * s) throw std::invalid_argument("MASK_SIZE");
    ncnn::Net net;
    configure(net, gpu, false);
    if (net.load_param_mem(graph) != 0 || net.load_model(weights) != bytes) throw std::runtime_error("REPAIR_LOAD");
    const ncnn::Mat rgb = ncnn::Mat::from_pixels_resize(image.rgba.data(), ncnn::Mat::PIXEL_RGBA2RGB,
                                                        image.width, image.height, s, s);
    ncnn::Mat masked(s, s, 4);
    if (rgb.empty() || masked.empty()) throw std::runtime_error("REPAIR_INPUT");
    for (int channel = 0; channel < 3; ++channel) {
        const float* src = rgb.channel(channel);
        float* dst = masked.channel(channel);
        for (int i = 0; i < s * s; ++i) dst[i] = mask[i] ? 0 : src[i] / 255;
    }
    float* alpha = masked.channel(3);
    for (int i = 0; i < s * s; ++i) alpha[i] = mask[i] ? 1 : 0;
    auto ex = net.create_extractor();
    ncnn::Mat out;
    if (ex.input("masked", masked) || ex.extract("filled", out) || out.empty() ||
        out.w != s || out.h != s || out.c != 3 || out.elemsize != sizeof(float))
        throw std::runtime_error("REPAIR_OUTPUT");
    std::vector<uint8_t> pixels(s * s * 4);
    for (int c = 0; c < 3; ++c) {
        const float* src = out.channel(c);
        const float* original = rgb.channel(c);
        for (int i = 0; i < s * s; ++i) {
            if (!std::isfinite(src[i])) throw std::runtime_error("REPAIR_NONFINITE");
            const float value = mask[i] ? 255.0f * src[i] : original[i];
            pixels[i * 4 + c] = uint8_t(std::clamp(value, 0.0f, 255.0f) + 0.5f);
            pixels[i * 4 + 3] = mask[i];
        }
    }
    return pixels;
}

void restoreHidden(const Image& image, const Occluder& hole, Depth& depth, const char* graph,
                   const uint8_t* weights, size_t bytes)
{
    constexpr int s = kRepairSize;
    if (hole.cutoff < 1 || hole.cutoff > 254 || depth.size() != kDepthBytes)
        throw std::invalid_argument("MASK_SIZE");
    const auto pixels = runWithFallback("LaMa", [&](bool gpu) {
        return predict(image, hole.mask, graph, weights, bytes, gpu);
    }, true);
    // Append a versioned, fixed-size atlas to the existing 518x518 disparity map.
    // Alpha marks covered texels. Visible parts of the photo are never replaced.
    depth.resize(kRepairBytes);
    const uint8_t header[] = {'S', 'P', 'R', 1, uint8_t(hole.cutoff), 0, uint8_t(s & 255), uint8_t(s >> 8)};
    std::copy_n(header, sizeof(header), depth.begin() + kDepthBytes);
    std::copy(pixels.begin(), pixels.end(), depth.begin() + kRepairOffset);
}

namespace {
// Each segment stores normalized endpoints and a radius measured along the short edge.
// Preserve coverage at source resolution so only the painted area is composited back.
struct Selection {
    int left, top, right, bottom;
    std::vector<uint8_t> alpha;
};

Selection rasterize(int w, int h, const std::vector<float>& segments)
{
    if (segments.empty() || segments.size() % 5 || segments.size() > kMaxBrushFloats)
        throw std::invalid_argument("MASK_SIZE");
    Selection area{w, h, 0, 0, std::vector<uint8_t>(size_t(w) * h)};
    size_t work = 0;
    for (size_t i = 0; i < segments.size(); i += 5) {
        const auto* line = segments.data() + i;
        for (int j = 0; j < 5; ++j)
            if (!(line[j] >= 0 && line[j] <= 1)) throw std::invalid_argument("MASK_SIZE");
        if (line[4] <= 0 || line[4] > 0.25f) throw std::invalid_argument("MASK_SIZE");
        const float ax = line[0] * w, ay = line[1] * h, bx = line[2] * w, by = line[3] * h;
        const float dx = bx - ax, dy = by - ay, rr = std::max(0.00001f, dx * dx + dy * dy);
        const float radius = std::max(1.0f, line[4] * std::min(w, h));
        const int x0 = std::max(0, int(std::min(ax, bx) - radius - 1));
        const int y0 = std::max(0, int(std::min(ay, by) - radius - 1));
        const int x1 = std::min(w, int(std::max(ax, bx) + radius + 2));
        const int y1 = std::min(h, int(std::max(ay, by) + radius + 2));
        work += size_t(x1 - x0) * (y1 - y0);
        if (work > 1024u * 1024 * 1024) throw std::invalid_argument("MASK_COMPLEX");
        area.left = std::min(area.left, x0);
        area.top = std::min(area.top, y0);
        area.right = std::max(area.right, x1);
        area.bottom = std::max(area.bottom, y1);
        for (int y = y0; y < y1; ++y) {
            for (int x = x0; x < x1; ++x) {
                auto& alpha = area.alpha[y * w + x];
                if (alpha == 255) continue;
                const float u = x + 0.5f - ax, v = y + 0.5f - ay;
                const float t = std::clamp((u * dx + v * dy) / rr, 0.0f, 1.0f);
                const float rx = u - t * dx, ry = v - t * dy;
                const float cover = radius + 0.5f - std::sqrt(rx * rx + ry * ry);
                alpha = std::max(alpha, uint8_t(255 * std::clamp(cover, 0.0f, 1.0f) + 0.5f));
            }
        }
    }
    return area;
}

struct Axis {
    int a, b;
    float fraction;
    Axis(float at, int length)
    {
        at = std::clamp(at, 0.0f, float(length - 1));
        a = int(at);
        b = std::min(a + 1, length - 1);
        fraction = at - a;
    }
};

float sample(const std::vector<uint8_t>& pixels, int width, Axis x, Axis y, int channel)
{
    auto row = [&](int j) {
        const auto* start = &pixels[j * width * 4 + channel];
        return start[x.a * 4] * (1 - x.fraction) + start[x.b * 4] * x.fraction;
    };
    return row(y.a) * (1 - y.fraction) + row(y.b) * y.fraction;
}
} // namespace

void inpaintSelection(Image& image, const std::vector<float>& segments,
                      const char* graph, const uint8_t* weights, size_t bytes)
{
    image.validate(kBitmapEdge, kBitmapArea);
    const int w = image.width, h = image.height;
    const auto area = rasterize(w, h, segments);
    constexpr int s = kRepairSize;
    // Spend the model's full receptive field on the local patch. Pad short edges
    // by replication so thin subjects are never stretched to fit a square.
    const int span = std::max(area.right - area.left, area.bottom - area.top);
    const int side = std::min(std::max(w, h), std::max(96, span * 2));
    const auto origin = [side](int start, int end, int length) {
        return length < side ? (length - side) / 2 : std::clamp((start + end - side) / 2, 0, length - side);
    };
    const int left = origin(area.left, area.right, w), top = origin(area.top, area.bottom, h);
    const float scale = float(side) / s;
    Image patch{s, s, std::vector<uint8_t>(s * s * 4, 255)};
    std::vector<uint8_t> mask(s * s), covered(s * s);
    for (int y = 0; y < s; ++y) {
        Axis py(top + (y + 0.5f) * scale - 0.5f, h);
        for (int x = 0; x < s; ++x) {
            Axis px(left + (x + 0.5f) * scale - 0.5f, w);
            for (int c = 0; c < 3; ++c)
                patch.rgba[(y * s + x) * 4 + c] = uint8_t(sample(image.rgba, w, px, py, c) + 0.5f);
            covered[y * s + x] = area.alpha[py.a * w + px.a];
        }
    }
    // Project every source pixel too, so thin strokes survive downsampling.
    for (int y = area.top; y < area.bottom; ++y)
        for (int x = area.left; x < area.right; ++x)
            if (area.alpha[y * w + x]) covered[((y - top) * s / side) * s + (x - left) * s / side] = 255;
    for (int y = 0; y < s; ++y) {
        for (int x = 0; x < s; ++x) {
            if (!covered[y * s + x]) continue;
            for (int j = std::max(0, y - 2); j <= std::min(s - 1, y + 2); ++j)
                std::fill(mask.begin() + j * s + std::max(0, x - 2),
                          mask.begin() + j * s + std::min(s, x + 3), 255);
        }
    }
    if (std::count(mask.begin(), mask.end(), 255) > s * s * 0.85f)
        throw std::invalid_argument("MASK_LARGE");
    const auto result = runWithFallback("LaMa", [&](bool gpu) {
        return predict(patch, mask, graph, weights, bytes, gpu);
    }, true);
    for (int y = area.top; y < area.bottom; ++y) {
        Axis py((y - top + 0.5f) / scale - 0.5f, s);
        for (int x = area.left; x < area.right; ++x) {
            const float alpha = area.alpha[y * w + x] / 255.0f;
            if (!alpha) continue;
            Axis px((x - left + 0.5f) / scale - 0.5f, s);
            for (int c = 0; c < 3; ++c) {
                auto& dst = image.rgba[(y * w + x) * 4 + c];
                dst = uint8_t(dst * (1 - alpha) + alpha * sample(result, s, px, py, c) + 0.5f);
            }
        }
    }
}

}  // namespace spatial
