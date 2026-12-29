#include "superres.h"
#include "acceleration.h"
#ifdef SPATIAL_DEVICE
#include "npu_models.h"
#endif
#include <memory>

#include <algorithm>
#include <cmath>
#include <stdexcept>
#include <vector>

namespace spatial {
namespace {

int mirror(int p, int length)
{
    const int period = 2 * (length - 1);
    const int t = std::abs(p) % period;
    return t >= length ? period - t : t;
}

ncnn::Mat prepare(const Image& image, int x0, int y0, int w, int h, int step)
{
    const int cols = w / step, rows = h / step;
    ncnn::Mat input(cols, rows, 3 * step * step);
    if (input.empty()) throw std::runtime_error("SR_INPUT");
    for (int channel = 0; channel < 3; ++channel) {
        for (int sy = 0; sy < step; ++sy) {
            for (int sx = 0; sx < step; ++sx) {
                float* dst = input.channel((channel * step + sy) * step + sx);
                for (int y = 0; y < rows; ++y) {
                    const int row = mirror(y0 + y * step + sy, image.height);
                    const uint8_t* src = image.rgba.data() + 4 * row * image.width;
                    for (int x = 0; x < cols; ++x) {
                        const int col = mirror(x0 + x * step + sx, image.width);
                        dst[x] = src[4 * col + channel] * (1.f / 255.f);
                    }
                    dst += cols;
                }
            }
        }
    }
    return input;
}


// Once a driver has passed the reference check all subsequent tiles reuse its
// compilation. If it fails, only the uncommitted tile needs to be retried.
class TileRunner {
public:
    TileRunner(int scale, const char* graph, const uint8_t* weights, size_t bytes) :
        graph_(graph), weights_(weights), bytes_(bytes)
    {
#ifdef SPATIAL_DEVICE
        label_ = scale == 4 ? "Anime 6B" : "x2plus";
        if (npuReady(label_)) {
            try {
                logBackend(label_, "begin NPU build");
                npu_ = std::make_unique<nn::Upscaler>(scale, weights, bytes);
                logBackend(label_, "NPU compiled");
                return;
            } catch (const std::exception& e) {
                if (std::string(e.what()) == "CANCELLED") throw;
                rejectBackend(label_, Accelerator::Npu, e.what());
            }
        }
        gpu_ = vulkanReady(label_, Workload::Upscale);
#else
        (void)scale;
#endif
    }

    bool fixedSize() const
    {
#ifdef SPATIAL_DEVICE
        return npu_ != nullptr;
#else
        return false;
#endif
    }

    ncnn::Mat run(const ncnn::Mat& tile)
    {
#ifdef SPATIAL_DEVICE
        while (npu_ || gpu_) {
            try {
                auto result = npu_ ? npu_->infer(tile) : infer(vk_, tile, true);
                check(result);
                if (!verified_) {
                    const auto reference = infer(cpu_, tile, false);
                    compare(result, reference);
                    cpu_.reset();
                    verified_ = true;
                    reportBackend(label_, npu_ ? "NPU" : "Vulkan");
                }
                return result;
            } catch (const std::exception& e) {
                if (std::string(e.what()) == "CANCELLED") throw;
                rejectBackend(label_, npu_ ? Accelerator::Npu : Accelerator::Vulkan, e.what());
                verified_ = false;
                if (npu_) {
                    npu_.reset();
                    gpu_ = vulkanReady(label_, Workload::Upscale);
                } else {
                    vk_.reset();
                    gpu_ = false;
                }
            }
        }
#endif
        auto result = infer(cpu_, tile, false);
#ifdef SPATIAL_DEVICE
        if (!verified_) {
            reportBackend(label_, "CPU");
            verified_ = true;
        }
#endif
        return result;
    }

private:
    const char* graph_;
    const uint8_t* weights_;
    size_t bytes_;
    std::unique_ptr<ncnn::Net> cpu_;
#ifdef SPATIAL_DEVICE
    const char* label_ = nullptr;
    std::unique_ptr<nn::Upscaler> npu_;
    std::unique_ptr<ncnn::Net> vk_;
    bool gpu_ = false;
    bool verified_ = false;

    static void check(const ncnn::Mat& result)
    {
        for (int c = 0; c < 3; ++c) {
            const float* values = result.channel(c);
            for (int i = 0; i < result.w * result.h; ++i) {
                if (!std::isfinite(values[i]) || std::abs(values[i]) > 8) throw std::runtime_error("SR_RANGE");
            }
        }
    }

    static void compare(const ncnn::Mat& result, const ncnn::Mat& reference)
    {
        double error = 0;
        size_t extreme = 0;
        const int pixels = result.w * result.h;
        for (int c = 0; c < 3; ++c) {
            const float* a = result.channel(c);
            const float* b = reference.channel(c);
            for (int i = 0; i < pixels; ++i) {
                const float diff = std::abs(a[i] - b[i]);
                error += diff;
                if (diff > 0.15f) ++extreme;
            }
        }
        const double mae = error / (3 * pixels);
        logBackend("SR", "reference MAE " + std::to_string(mae));
        if (!std::isfinite(mae) || mae > 0.012 || extreme > size_t(3 * pixels / 1000))
            throw std::runtime_error("SR_REFERENCE");
    }
#endif

    ncnn::Mat infer(std::unique_ptr<ncnn::Net>& cached, const ncnn::Mat& tile, bool gpu)
    {
        if (!cached) {
            auto net = std::make_unique<ncnn::Net>();
            configure(*net, gpu, false);
            net->opt.use_fp16_storage = true;
            net->opt.use_fp16_arithmetic = true;
            if (net->load_param_mem(graph_) || net->load_model(weights_) != bytes_) throw std::runtime_error("SR_LOAD");
            cached = std::move(net);
        }
        auto ex = cached->create_extractor();
        ncnn::Mat pred;
        if (ex.input("data", tile) || ex.extract("output", pred) || pred.empty() ||
            pred.w != tile.w * 4 || pred.h != tile.h * 4 || pred.c != 3 || pred.elemsize != sizeof(float))
            throw std::runtime_error("SR_OUTPUT");
        return pred;
    }
};

struct Tap {
    int first = 0;
    int count = 0;
    float weights[34] = {};
};

// Integrate the native-scale prediction over each destination pixel. Only the
// current tile and the final output need to be resident at once.
std::vector<Tap> filter(int input, int output)
{
    std::vector<Tap> table(output);
    for (int i = 0; i < output; ++i) {
        const double l = double(i) * input / output;
        const double r = double(i + 1) * input / output;
        auto& t = table[i];
        t.first = int(std::floor(l));
        t.count = int(std::ceil(r)) - t.first;
        if (t.count < 1 || t.count > 34) throw std::runtime_error("SR_RATIO");
        for (int j = 0; j < t.count; ++j) {
            t.weights[j] = float((std::min(r, double(t.first + j + 1)) -
                                  std::max(l, double(t.first + j))) / (r - l));
        }
    }
    return table;
}

void writeTile(Image& dst, const ncnn::Mat& pred, const std::vector<Tap>& fx, const std::vector<Tap>& fy,
               int x0, int y0, int x1, int y1, int originX, int originY)
{
    const float* channels[3] = {pred.channel(0), pred.channel(1), pred.channel(2)};
    for (int y = y0; y < y1; ++y) {
        uint8_t* row = dst.rgba.data() + (y * dst.width + x0) * 4;
        const auto& ty = fy[y];
        const int dy = ty.first - originY;
        for (int x = x0; x < x1; ++x) {
            const auto& tx = fx[x];
            const int dx = tx.first - originX;
            if (dx < 0 || dy < 0 || dx + tx.count > pred.w || dy + ty.count > pred.h)
                throw std::runtime_error("SR_CROP");
            for (int c = 0; c < 3; ++c) {
                float v = 0;
                for (int j = 0; j < ty.count; ++j) {
                    const float* src = channels[c] + (dy + j) * pred.w + dx;
                    float horizontal = 0;
                    for (int k = 0; k < tx.count; ++k) horizontal += src[k] * tx.weights[k];
                    v += horizontal * ty.weights[j];
                }
                if (!std::isfinite(v)) throw std::runtime_error("SR_NONFINITE");
                row[c] = uint8_t(255 * std::clamp(v, 0.f, 1.f) + 0.5f);
            }
            row[3] = 255;
            row += 4;
        }
    }
}

} // namespace

SuperSize superSize(int w, int h, int scale, bool limited)
{
    if ((scale != 2 && scale != 4) || w < 2 || h < 2 || w > kBitmapEdge || h > kBitmapEdge || w * h > kBitmapArea)
        throw std::invalid_argument("SR_SIZE");
    const double ratio = limited ? std::min(double(scale), double(kOutputEdge) / std::max(w, h)) : scale;
    const int ow = int(std::lround(w * ratio)), oh = int(std::lround(h * ratio));
    if (ow < 2 || oh < 2 || ow > kBitmapEdge || oh > kBitmapEdge || ow * oh > kBitmapArea)
        throw std::runtime_error("SR_CAPACITY");
    return {ow, oh};
}

Image enhance(const Image& input, int scale, const char* graph, const uint8_t* data, size_t bytes,
              const Progress& progress, bool limited)
{
    const int w = input.width, h = input.height;
    const auto size = superSize(w, h, scale, limited);
    if (input.rgba.size() != size_t(w * h * 4) || !graph || !data ||
        bytes != (scale == 4 ? kAnimeWeights : kRealWeights))
        throw std::invalid_argument("SR_MODEL");
    if (!progress(0)) throw std::runtime_error("CANCELLED");
    TileRunner runner(scale, graph, data, bytes);
    if (!progress(1)) throw std::runtime_error("CANCELLED");
    const int step = 4 / scale;
    const int core = 112 * step;
    const int pad = 16 * step;
    const auto fx = filter(w * scale, size.width);
    const auto fy = filter(h * scale, size.height);
    Image result{size.width, size.height, std::vector<uint8_t>(size.width * size.height * 4)};
    const int total = ((w + core - 1) / core) * ((h + core - 1) / core);
    int done = 0;
    for (int y = 0; y < h; y += core) {
        for (int x = 0; x < w; x += core) {
            const int right = std::min(x + core, w), bottom = std::min(y + core, h);
            const int cols = runner.fixedSize() ? core + 2 * pad : ((right - x + step - 1) / step) * step + 2 * pad;
            const int rows = runner.fixedSize() ? core + 2 * pad : ((bottom - y + step - 1) / step) * step + 2 * pad;
            const auto tile = prepare(input, x - pad, y - pad, cols, rows, step);
            const auto pred = runner.run(tile);
            writeTile(result, pred, fx, fy, x * size.width / w, y * size.height / h,
                      right * size.width / w, bottom * size.height / h, (x - pad) * scale, (y - pad) * scale);
            if (!progress(1 + ++done * 999 / total)) throw std::runtime_error("CANCELLED");
        }
    }
    return result;
}

} // namespace spatial
