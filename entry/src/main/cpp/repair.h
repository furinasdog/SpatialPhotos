#pragma once

#include "scene.h"

namespace spatial {

constexpr size_t kMaxBrushFloats = 16384 * 5;
void inpaintSelection(Image& image, const std::vector<float>& segments,
                      const char* graph, const uint8_t* weights, size_t bytes);

constexpr int kRepairSize = 384;
constexpr int kRepairOffset = kDepthBytes + 8;
constexpr int kRepairBytes = kRepairOffset + 4 * kRepairSize * kRepairSize;
constexpr size_t kRepairWeights = 91325132;
constexpr size_t kRepairGraph = 11949;

struct Occluder {
    int cutoff;
    std::vector<uint8_t> mask;
};

inline bool validDepth(const Depth& d)
{
    if (d.size() == kDepthBytes) return true;
    if (d.size() != kRepairBytes) return false;
    const auto* h = &d[kDepthBytes];
    return h[0] == 'S' && h[1] == 'P' && h[2] == 'R' && h[3] == 1 &&
           h[4] > 0 && h[4] < 255 && h[5] == 0 && (h[6] | (h[7] << 8)) == kRepairSize;
}

Occluder occlusionMask(const Image& image, const Depth& depth);
void restoreHidden(const Image& image, const Occluder& hole, Depth& depth,
                   const char* graph, const uint8_t* weights, size_t bytes);

}  // namespace spatial
