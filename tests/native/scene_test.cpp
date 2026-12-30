#include "scene.h"
#include "surface.h"

#include <cmath>
#include <iostream>
#include <stdexcept>
#include <utility>

using namespace spatial;

void check(bool ok, const char* name)
{
    if (!ok) throw std::runtime_error(name);
}

int main()
{
    Image swatch{2, 2, {0, 0, 255, 255, 255, 0, 0, 255, 37, 51, 123, 201, 11, 23, 34, 45}};
    fromBgra(swatch);
    check(swatch.rgba == std::vector<uint8_t>({255, 0, 0, 255, 0, 0, 255, 255,
                                               123, 51, 37, 201, 34, 23, 11, 45}), "BGRA area to RGBA");
    constexpr int w = 400, h = 300;
    Image image{w, h, std::vector<uint8_t>(w * h * 4, 255)};
    Depth depth(kDepthBytes, 0);
    for (int y = 0; y < h; ++y) {
        for (int x = 0; x < w; ++x) {
            auto* p = &image.rgba[(y * w + x) * 4];
            p[0] = x < w / 2 ? 12 : 238;
            p[1] = y / 2;
            p[2] = x < w / 2 ? 201 : 44;
        }
    }
    for (int y = 0; y < kDepthSize; ++y)
        for (int x = kDepthSize / 2; x < kDepthSize; ++x) depth[y * kDepthSize + x] = 255;
    std::vector<Plane> planes;
    split(image, depth, [&](Plane&& p) {
        check(p.left >= 0 && p.top >= 0 && p.left + p.width <= w && p.top + p.height <= h, "bounds");
        check(p.pixels.size() == p.width * p.height * 4u, "pixel buffer");
        check(planes.empty() || planes.back().shift < p.shift, "back-to-front");
        planes.push_back(std::move(p));
    });
    check(planes.size() >= 2 && planes.front().shift < 0 && planes.back().shift > 0, "parallax");
    std::vector<uint8_t> frame;
    composite(planes, w, h, {0, 0, 0}, frame);
    check(image.rgba == frame, "neutral frame must be lossless");
    int lastEdge = -1;
    for (int i = -10; i <= 10; ++i) {
        const float pos = i / 10.0f;
        composite(planes, w, h, {pos, -pos, 1}, frame);
        int edge = w, transitions = 0;
        for (int x = 0; x < w; ++x) {
            const int at = (w * (h / 2) + x) * 4;
            if (frame[at] > 120 && (x == 0 || frame[at - 4] <= 120)) {
                ++transitions;
                edge = x;
            }
        }
        check(transitions == 1 && edge >= lastEdge, "no duplicate or reversed silhouette");
        check(std::abs(edge - (200 + 10.36f * pos)) < 3, "depth displacement");
        lastEdge = edge;
        for (int p = 3; p < w * h * 4; p += 4) check(frame[p] == 255, "uncovered pixel");
    }
    std::vector<Plane> extended;
    split(image, depth, [&](Plane&& p) { extended.push_back(std::move(p)); }, true);
    composite(extended, w, h, {1, -1, 2}, frame);
    int edge = 0;
    while (edge < w && frame[(w * (h / 2) + edge) * 4] < 120) ++edge;
    check(edge > lastEdge + 7 && edge < lastEdge + 18, "extended travel");
    for (int p = 3; p < w * h * 4; p += 4) check(frame[p] == 255, "200% uncovered pixel");
    const auto left = crop(image, {90, 180, 0, 0.5f});
    const auto right = crop(image, {90, 180, 1, 0.5f});
    check(left.rgba[0] == 12 && right.rgba[0] == 238, "crop extremes");
    check(std::abs(orbit(0, 96, 1).x - orbit(96, 96, 1).x) < 0.00001f, "loop");
    const uint8_t reds[] = {255,0,0,255, 255,0,0,255, 255,0,0,255, 255,0,0,255};
    uint8_t nv[25]{};
    nv[24] = 0xAB;
    toNv12(reds, 2, 2, nv, 4, 4);
    check(nv[0] == 82 && nv[4] == 82 && nv[16] == 90 && nv[17] == 240, "NV12 channels");
    check(nv[2] == 16 && nv[20] == 128 && nv[24] == 0xAB, "NV12 padding and bounds");
    bool bad = false;
    try { split(image, {}, [](Plane&&) {}); } catch (const std::invalid_argument&) { bad = true; }
    check(bad, "truncated depth rejected");
    bad = false;
    try { crop(image, {1000000000, 5, 0, 0}); } catch (const std::invalid_argument&) { bad = true; }
    check(bad, "oversized crop rejected");
    for (int i = 0; i < kDepthBytes; ++i) depth[i] = static_cast<uint8_t>((i * 177u) % 256);
    planes.clear();
    split(image, depth, [&](Plane&& p) { planes.push_back(std::move(p)); });
    composite(planes, w, h, {0, 0, 0}, frame);
    for (size_t i = 0; i < frame.size(); ++i)
        check(std::abs(int(frame[i]) - image.rgba[i]) <= 1, "fractional alpha reconstruction");
    // A single fine ink contour crossing an intentionally noisy depth estimate must
    // remain connected as the camera sweeps left, right and along both diagonals.
    Image ink{w, h, std::vector<uint8_t>(w * h * 4, 255)};
    for (int y = 0; y < h; ++y) {
        for (int x : {200, 201}) {
            for (int c = 0; c < 3; ++c) ink.rgba[(y * w + x) * 4 + c] = 13;
        }
    }
    for (int y = 0; y < kDepthSize; ++y) {
        for (int x = 0; x < kDepthSize; ++x) {
            depth[y * kDepthSize + x] = uint8_t((y > kDepthSize / 2) ^ ((x + y) % 11 == 0) ? 245 : 9);
        }
    }
    check(hasSolidBackdrop(ink) && !hasSolidBackdrop(image), "solid backdrop classifier");
    planes.clear();
    split(ink, depth, [&](Plane&& p) { planes.push_back(std::move(p)); });
    check(planes.size() == 1 && planes[0].mesh.size() == kVertices, "continuous projection");
    composite(planes, w, h, {0, 0, 0}, frame);
    check(frame == ink.rgba, "neutral mesh is lossless");
    for (float x : {-1.f, 0.58f, 1.f}) {
        for (float y : {-1.f, 0.f, 1.f}) {
            frame.clear();
            composite(planes, w, h, {x, y, 1}, frame);
            for (int j = 0; j < h; ++j) {
                int count = 0;
                for (int i = 0; i < w; ++i) {
                    const int at = (j * w + i) * 4;
                    check(frame[at + 3] == 255, "uncovered mesh triangle");
                    if (frame[at] < 120 && (i == 0 || frame[at - 4] >= 120)) ++count;
                }
                check(count == 1, "doubled or broken strand");
            }
            check(frame[(w * 50 + 200) * 4] >= 120, "line has no parallax");
        }
    }
    std::cout << "scene geometry, depth discontinuities, alpha, crop, loop and bounds passed\n";
}
