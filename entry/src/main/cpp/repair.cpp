#include "repair.h"
#include "surface.h"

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

static Depth restore(const Image& image, const Occluder& hole, Depth depth, const char* graph,
                     const uint8_t* weights, size_t bytes, bool gpu)
{
    constexpr int s = kRepairSize;
    image.validate();
    if (!graph || !weights || bytes != kRepairWeights) throw std::invalid_argument("MODEL_SIZE");
    if (hole.mask.size() != s * s || hole.cutoff < 1 || hole.cutoff > 254 || depth.size() != kDepthBytes)
        throw std::invalid_argument("MASK_SIZE");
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
        for (int i = 0; i < s * s; ++i) dst[i] = hole.mask[i] ? 0 : src[i] / 255;
    }
    float* alpha = masked.channel(3);
    for (int i = 0; i < s * s; ++i) alpha[i] = hole.mask[i] ? 1 : 0;
    auto ex = net.create_extractor();
    ncnn::Mat out;
    if (ex.input("masked", masked) || ex.extract("filled", out) || out.empty() ||
        out.w != s || out.h != s || out.c != 3 || out.elemsize != sizeof(float))
        throw std::runtime_error("REPAIR_OUTPUT");
    // Append a versioned, fixed-size atlas to the existing 518x518 disparity map.
    // Alpha marks covered texels. Visible parts of the photo are never replaced.
    depth.resize(kRepairBytes);
    const uint8_t header[] = {'S', 'P', 'R', 1, uint8_t(hole.cutoff), 0, uint8_t(s & 255), uint8_t(s >> 8)};
    std::copy_n(header, sizeof(header), depth.begin() + kDepthBytes);
    auto* pixels = &depth[kRepairOffset];
    for (int c = 0; c < 3; ++c) {
        const float* src = out.channel(c);
        const float* original = rgb.channel(c);
        for (int i = 0; i < s * s; ++i) {
            if (!std::isfinite(src[i])) throw std::runtime_error("REPAIR_NONFINITE");
            const float value = hole.mask[i] ? 255.0f * src[i] : original[i];
            pixels[i * 4 + c] = uint8_t(std::clamp(value, 0.0f, 255.0f) + 0.5f);
            pixels[i * 4 + 3] = hole.mask[i];
        }
    }
    return depth;
}

void restoreHidden(const Image& image, const Occluder& hole, Depth& depth, const char* graph,
                   const uint8_t* weights, size_t bytes)
{
    depth = runWithFallback("LaMa", [&](bool gpu) {
        return restore(image, hole, depth, graph, weights, bytes, gpu);
    }, true);
}

}  // namespace spatial
