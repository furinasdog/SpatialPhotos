#include "style.h"
#include "acceleration.h"
#include <cmath>

namespace spatial {

double acgProbability(const Image& image, const char* graph, const uint8_t* weights, size_t bytes)
{
    image.validate();
    if (!graph || !weights || bytes != kStyleWeights) throw std::invalid_argument("STYLE_MODEL");
    // A small, short-lived classification pass. Avoid device compilation and GPU wake-up.
    ncnn::Net net;
    configure(net, false, true);
    net.opt.num_threads = 2;
    if (net.load_param_mem(graph) || net.load_model(weights) != bytes) throw std::runtime_error("STYLE_LOAD");
    ncnn::Mat input = ncnn::Mat::from_pixels_resize(image.rgba.data(), ncnn::Mat::PIXEL_RGBA2RGB,
                                                    image.width, image.height, 512, 512);
    if (input.empty()) throw std::runtime_error("STYLE_INPUT");
    constexpr float means[] = {255 * 0.485f, 255 * 0.456f, 255 * 0.406f};
    constexpr float norms[] = {1 / (255 * 0.229f), 1 / (255 * 0.224f), 1 / (255 * 0.225f)};
    input.substract_mean_normalize(means, norms);
    auto ex = net.create_extractor();
    ncnn::Mat logits;
    if (ex.input("in0", input) || ex.extract("out0", logits) || logits.empty() ||
        logits.dims != 1 || logits.w != 2 || logits.elemsize != sizeof(float) ||
        !std::isfinite(logits[0]) || !std::isfinite(logits[1]))
        throw std::runtime_error("STYLE_OUTPUT");
    // Two-class softmax. Index zero denotes non-ACG, index one denotes ACG.
    return 1.0 / (1.0 + std::exp(double(logits[0]) - logits[1]));
}

} // namespace spatial
