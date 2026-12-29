#pragma once
#include "scene.h"

namespace spatial {
constexpr int kOutputEdge = 4096;
// Keep dimensions and byte counts within the platform's PixelMap allocator.
constexpr int kBitmapEdge = 32768;
constexpr int kBitmapArea = 128 * 1024 * 1024;
constexpr size_t kAnimeGraph = 30560, kAnimeWeights = 8943500;
constexpr size_t kRealGraph = 52846, kRealWeights = 33434888;

// Both RRDB networks predict RGB at 4x feature resolution. The x2 model
// starts with a stride-two pixel unshuffle. Keep its tiles on even coordinates.
struct SuperSize {
    int width;
    int height;
};

SuperSize superSize(int w, int h, int scale, bool limited = true);
Image enhance(const Image& input, int scale, const char* graph, const uint8_t* data, size_t bytes,
              const Progress& progress, bool limited = true);
} // namespace spatial
