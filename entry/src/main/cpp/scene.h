#pragma once

#include <cstddef>
#include <cstdint>
#include <functional>
#include <vector>

namespace spatial {

constexpr int kDepthSize = 518;
constexpr int kDepthBytes = kDepthSize * kDepthSize;
constexpr int kLevels = 15;
constexpr float kTravel = 0.060f;
constexpr float kVertical = 0.76f;
constexpr float kAnchor = 0.47f;
constexpr float kOverscan = 0.086f;
constexpr int kMaxEdge = 2560;
constexpr int kMaxPixels = 4 * 1024 * 1024;

struct Image {
    int width;
    int height;
    std::vector<uint8_t> rgba;
    void validate(int maxEdge = kMaxEdge, int maxPixels = kMaxPixels) const;
};

struct Plane {
    int left;
    int top;
    int width;
    int height;
    float shift;
    std::vector<uint8_t> pixels; // tightly packed premultiplied RGBA8888
    std::vector<float> mesh{}; // optional normalized, continuous disparity grid
};

struct Pose {
    float x;
    float y;
    float power;
};

using PlaneSink = std::function<void(Plane&&)>;
using Depth = std::vector<uint8_t>;

// The ncnn model references its weight buffer for the lifetime of the extractor.
Depth estimate(const Image& image, const char* graph, const uint8_t* weights, size_t bytes);
Depth normalizeDepth(const float* values);
// ArkTS PixelMap.readPixels(PositionArea) returns BGRA, irrespective of the source's RGB format.
void fromBgra(Image& image, bool wide = false);
Image background(const Image& image, const Depth& depth);
void split(const Image& image, const Depth& depth, const PlaneSink& emit, bool extended = false);
Pose orbit(int frame, int count, float power);
void composite(const std::vector<Plane>& planes, int width, int height, Pose pose, std::vector<uint8_t>& rgba);

// Canvas coordinates are normalized to the usable pan range, independent of screen density.
struct Crop {
    int width;
    int height;
    float panX;
    float panY;
};

Image crop(const Image& input, const Crop& area);
void toNv12(const uint8_t* rgba, int width, int height, uint8_t* output, int stride, int slice);
using Progress = std::function<bool(int)>;
void encodeMovie(int fd, const Image& input, const Depth& depth, float power, const Progress& progress);

}  // namespace spatial
