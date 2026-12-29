#include "scene.h"

#include "acceleration.h"

#include <algorithm>
#include <cmath>
#include <stdexcept>

namespace spatial {

// Keep outliers (e.g. a specular highlight) from consuming the entire parallax range.
Depth normalizeDepth(const float* values)
{
    std::vector<float> sorted(values, values + kDepthBytes);
    for (float d : sorted) {
        if (!std::isfinite(d)) {
            throw std::runtime_error("DEPTH_NONFINITE");
        }
    }
    const auto low = sorted.begin() + kDepthBytes / 100;
    const auto high = sorted.end() - kDepthBytes / 200;
    std::nth_element(sorted.begin(), low, sorted.end());
    std::nth_element(low + 1, high, sorted.end());
    const float span = *high - *low;
    Depth result(kDepthBytes, 128);
    if (span < 0.0001f) {
        return result;
    }
    const float scale = 255.0f / span;
    for (int i = 0; i < kDepthBytes; ++i) {
        const float norm = std::clamp((values[i] - *low) * scale, 0.0f, 255.0f);
        result[i] = static_cast<uint8_t>(norm + 0.5f);
    }
    return result;
}

static Depth runDepth(const Image& image, const char* graph, const uint8_t* weights, size_t bytes, bool gpu)
{
    image.validate();
    if (!graph || !weights || bytes != 50592872) {
        throw std::invalid_argument("MODEL_SIZE");
    }
    ncnn::Net net;
    configure(net, gpu, gpu);
    if (net.load_param_mem(graph) != 0 || net.load_model(weights) != bytes) {
        throw std::runtime_error("MODEL_LOAD");
    }
    ncnn::Mat rgb = ncnn::Mat::from_pixels_resize(image.rgba.data(), ncnn::Mat::PIXEL_RGBA2RGB,
                                                  image.width, image.height, kDepthSize, kDepthSize);
    if (rgb.empty()) {
        throw std::runtime_error("MODEL_INPUT");
    }
    constexpr float mean[] = { 0.485f * 255.0f, 0.456f * 255.0f, 0.406f * 255.0f };
    constexpr float invStd[] = { 1 / (255.0f * 0.229f), 1 / (255.0f * 0.224f), 1 / (255.0f * 0.225f) };
    rgb.substract_mean_normalize(mean, invStd);
    ncnn::Extractor ex = net.create_extractor();
    ncnn::Mat out;
    if (ex.input("image", rgb) != 0 || ex.extract("depth", out) != 0 || out.empty() ||
        out.w != kDepthSize || out.h != kDepthSize || out.c != 1 || out.elemsize != sizeof(float)) {
        throw std::runtime_error("MODEL_OUTPUT");
    }
    auto depth = normalizeDepth(out);
    if (gpu && std::all_of(depth.begin(), depth.end(), [](uint8_t v) { return v == 128; }))
        throw std::runtime_error("DEPTH_FLAT");
    return depth;
}

Depth estimate(const Image& image, const char* graph, const uint8_t* weights, size_t bytes)
{
    return runWithFallback("DA2 Small", [&](bool gpu) { return runDepth(image, graph, weights, bytes, gpu); });
}

}  // namespace spatial
