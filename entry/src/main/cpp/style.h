#pragma once
#include "scene.h"

namespace spatial {
constexpr size_t kStyleGraph = 10323;
constexpr size_t kStyleWeights = 3688636;

// P(ACG). Preserve the probability so callers can decline ambiguous predictions.
double acgProbability(const Image& image, const char* graph, const uint8_t* weights, size_t bytes);
} // namespace spatial
