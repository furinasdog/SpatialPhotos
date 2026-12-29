#pragma once

#include "scene.h"

#include <string>

namespace spatial {

using AssetReader = std::function<std::vector<uint8_t>(const std::string&, size_t)>;
using StageProbe = std::function<void(const std::string&, const float*, size_t)>;

// Single image DA3 Base. Only one pair of transformer blocks is resident at a time.
Depth estimateBase(const Image& image, const AssetReader& read, const StageProbe& probe = {});

}  // namespace spatial
