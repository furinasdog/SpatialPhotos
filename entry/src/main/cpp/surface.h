#pragma once

#include "scene.h"

namespace spatial {

// The same regular grid drives ArkUI's GPU path and the still/video CPU compositor.
constexpr int kGrid = 40;
constexpr int kGridSide = kGrid + 1;
constexpr int kVertices = kGridSide * kGridSide;
bool hasSolidBackdrop(const Image& image);
std::vector<float> surface(const Depth& depth);
void drawSurface(const Plane& plane, int w, int h, float sx, float sy, float zoom, std::vector<uint8_t>& out);

}  // namespace spatial
