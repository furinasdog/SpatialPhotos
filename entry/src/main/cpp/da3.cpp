#include "da3.h"

#include "acceleration.h"
#ifdef SPATIAL_DEVICE
#include "npu_models.h"
#endif

#include <algorithm>
#include <array>
#include <cmath>
#include <stdexcept>

namespace spatial {
namespace {

struct Stage {
    const char* name;
    size_t params;
    size_t bytes;
};

constexpr Stage kStages[] = {
    {"encoder0", 1932, 33509428}, {"encoder1", 1679, 28391472}, {"encoder2", 2796, 29411764},
    {"encoder3", 2680, 29703988}, {"encoder4", 2680, 30294580}, {"encoder5", 2654, 31475764},
    {"decoder", 2728, 18982580}
};

// The DPT head adds a separable UV sine/cosine embedding at five resolutions.
// Generate a row/column at a time instead of storing a 64 x 518 x 518 tensor.
class SpatialPosition final : public ncnn::Layer {
public:
    SpatialPosition()
    {
        one_blob_only = true;
        support_inplace = true;
    }

    int forward_inplace(ncnn::Mat& mat, const ncnn::Option&) const override
    {
        const int n = mat.w;
        if (mat.dims != 3 || mat.h != n || n < 1 || n > kDepthSize || mat.c % 4 ||
            mat.elempack != 1 || mat.elemsize != sizeof(float)) return -1;
        std::array<float, kDepthSize> wave{};
        const int quarter = mat.c / 4;
        for (int c = 0; c < mat.c; ++c) {
            const float freq = std::pow(100.0f, -(c % quarter) / float(quarter));
            const bool cosine = c / quarter % 2;
            for (int x = 0; x < n; ++x) {
                const float t = (2 * x + 1 - n) / (n * std::sqrt(2.0f)) * freq;
                wave[x] = 0.1f * (cosine ? std::cos(t) : std::sin(t));
            }
            float* dst = mat.channel(c);
            if (c < mat.c / 2) {
                for (int y = 0; y < n; ++y)
                    for (int x = 0; x < n; ++x) dst[y * n + x] += wave[x];
            } else {
                for (int y = 0; y < n; ++y) {
                    const float shift = wave[y];
                    for (int x = 0; x < n; ++x) dst[y * n + x] += shift;
                }
            }
        }
        return 0;
    }
};
DEFINE_LAYER_CREATOR(SpatialPosition)

#ifdef SPATIAL_DEVICE
class SpatialAttention final : public ncnn::Layer {
public:
    explicit SpatialAttention(nn::Attention* graph) : graph_(graph) {}
    int forward(const std::vector<ncnn::Mat>& inputs, std::vector<ncnn::Mat>& output,
                const ncnn::Option& opt) const override
    {
        if (!graph_ || output.size() != 1) return -1;
        try {
            graph_->run(inputs, output[0], opt);
            return 0;
        } catch (const std::exception& e) {
            logBackend("DA3 NPU", e.what());
            return -1;
        }
    }
private:
    nn::Attention* graph_;
};

static ncnn::Layer* createAttention(void* context)
{
    return new SpatialAttention(static_cast<nn::Attention*>(context));
}
#endif

class Network {
    // ncnn can retain pointers to the model buffer until the network is destroyed.
    std::vector<uint8_t> weights;

public:
    ncnn::Net net;
    Network(const Stage& stage, const AssetReader& read, bool gpu, void* attention = nullptr)
    {
        const std::string base = std::string("model/da3/") + stage.name;
        auto graph = read(base + ".param", stage.params);
        graph.push_back(0);
        weights = read(base + ".bin", stage.bytes);
        if (graph.size() != stage.params + 1 || weights.size() != stage.bytes)
            throw std::invalid_argument("DA3_ASSET");
        // Keep transformer normalization, attention scores and residuals in FP32.
        configure(net, gpu, true);
        std::string program(reinterpret_cast<const char*>(graph.data()));
#ifdef SPATIAL_DEVICE
        if (attention) {
            if (net.register_custom_layer("SpatialAttention", createAttention, nullptr, attention))
                throw std::runtime_error("NNRT_LAYER");
            for (size_t pos = 0; (pos = program.find("\nSDPA ", pos)) != std::string::npos; ++pos)
                program.replace(pos + 1, 4, "SpatialAttention");
        }
#else
        (void)attention;
#endif
        if (net.register_custom_layer("SpatialPosition", SpatialPosition_layer_creator) ||
            net.load_param_mem(program.c_str()) ||
            net.load_model(weights.data()) != weights.size())
            throw std::runtime_error("DA3_LOAD_" + std::string(stage.name));
    }
};

void inspect(const StageProbe& probe, const std::string& name, const ncnn::Mat& mat)
{
    if (!probe) return;
    for (int i = 0; i < mat.c; ++i) {
        const float* begin = mat.dims < 3 ? static_cast<const float*>(mat) : static_cast<const float*>(mat.channel(i));
        probe(name, begin, size_t(mat.h) * mat.w);
    }
}

}  // namespace

static Depth runBase(const Image& image, const AssetReader& read, const StageProbe& probe, bool gpu,
                     void* attention = nullptr)
{
    image.validate();
    ncnn::Mat tokens = ncnn::Mat::from_pixels_resize(image.rgba.data(), ncnn::Mat::PIXEL_RGBA2RGB,
                                                     image.width, image.height, kDepthSize, kDepthSize);
    if (tokens.empty()) throw std::runtime_error("DA3_INPUT");
    constexpr float mean[] = { 0.485f * 255, 0.456f * 255, 0.406f * 255 };
    constexpr float inv[] = { 1 / (255 * 0.229f), 1 / (255 * 0.224f), 1 / (255 * 0.225f) };
    tokens.substract_mean_normalize(mean, inv);
    inspect(probe, "input", tokens);
    std::array<ncnn::Mat, 4> features;
    for (int stage = 0; stage < 6; ++stage) {
        Network part(kStages[stage], read, gpu, attention);
        auto ex = part.net.create_extractor();
        if (ex.input("input", tokens)) throw std::runtime_error("DA3_TOKENS");
        if (stage >= 2) {
            auto& feature = features[stage - 2];
            if (ex.extract("features", feature) || feature.empty() || feature.w != 37 ||
                feature.h != 37 || feature.c != (96 << (stage - 2)) || feature.elemsize != sizeof(float))
                throw std::runtime_error("DA3_FEATURE");
            inspect(probe, "features" + std::to_string(stage - 2), feature);
        }
        tokens.release();
        if (stage < 5) {
            if (ex.extract("next", tokens) || tokens.empty() || tokens.w != 768 || tokens.h != 1370 ||
                tokens.elemsize != sizeof(float)) throw std::runtime_error("DA3_ATTENTION");
            inspect(probe, "pair" + std::to_string(stage), tokens);
        }
    }
    Network head(kStages[6], read, gpu);
    auto ex = head.net.create_extractor();
    for (int i = 0; i < 4; ++i) {
        if (ex.input(("features" + std::to_string(i)).c_str(), features[i])) throw std::runtime_error("DA3_HEAD");
    }
    ncnn::Mat logDepth;
    if (ex.extract("log_depth", logDepth) || logDepth.empty() || logDepth.w != kDepthSize ||
        logDepth.h != kDepthSize || logDepth.c != 1 || logDepth.elemsize != sizeof(float))
        throw std::runtime_error("DA3_OUTPUT");
    inspect(probe, "log_depth", logDepth);
    // DA3 predicts distance = exp(log_depth), whereas the renderer consumes
    // disparity, so nearer surfaces must have a larger value.
    float* values = logDepth;
    for (int i = 0; i < kDepthBytes; ++i) {
        if (!std::isfinite(values[i])) throw std::runtime_error("DA3_NONFINITE");
        values[i] = std::exp(std::clamp(-values[i], -18.0f, 18.0f));
    }
    auto result = normalizeDepth(values);
    if ((gpu || attention) && std::all_of(result.begin(), result.end(), [](uint8_t x) { return x == 128; }))
        throw std::runtime_error("DA3_FLAT");
    return result;
}

Depth estimateBase(const Image& image, const AssetReader& read, const StageProbe& probe)
{
#ifdef SPATIAL_DEVICE
    if (npuReady("DA3 Base")) {
        try {
            logBackend("DA3 Base", "begin NPU attention");
            nn::Attention attention;
            // Mixing two drivers would upload each attention block twice.
            auto result = runBase(image, read, probe, false, &attention);
            reportBackend("DA3 Base", "NPU (SDPA) + CPU");
            return result;
        } catch (const std::exception& e) {
            if (std::string(e.what()) == "CANCELLED") throw;
            rejectBackend("DA3 Base", Accelerator::Npu, e.what());
        }
    }
#endif
    return runWithFallback("DA3 Base", [&](bool gpu) { return runBase(image, read, probe, gpu); });
}

}  // namespace spatial
