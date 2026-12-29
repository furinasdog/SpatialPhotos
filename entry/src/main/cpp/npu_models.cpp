#include "npu_models.h"
#include <algorithm>
#include <cmath>
#include <cstring>
#include <stdexcept>

namespace spatial::nn {
namespace {

// Use the same packed ncnn model as the CPU and GPU paths. Its convolution
// records are FP16 OIHW kernels followed by one FP32 bias per output filter.
class Rrdb {
public:
    Rrdb(Graph& graph, const uint8_t* data, size_t bytes) : g(graph), p(data), left(bytes) {}

    void compile(int channels, int count)
    {
        const Index input = g.data(shape(channels));
        const Index first = conv(input, channels, 64);
        Index x = first;
        for (int block = 0; block < count; ++block) {
            const Index before = x;
            for (int layer = 0; layer < 3; ++layer) {
                Nodes features{x};
                for (int i = 0; i < 5; ++i) {
                    const int c = 64 + i * 32;
                    const Index joined = i == 0 ? x : concat(features, c);
                    features.push_back(conv(joined, c, i < 4 ? 32 : 64, i < 4));
                }
                x = residual(x, features.back());
            }
            x = residual(before, x);
        }
        x = add(first, conv(x, 64, 64));
        for (int pass = 0; pass < 2; ++pass) {
            // [x, x, x, x] + DCR depth-to-space implements nearest upsampling.
            const Index packed = concat({x, x, x, x}, 256);
            size *= 2;
            x = g.op(OH_NN_OPS_DEPTH_TO_SPACE, {packed}, shape(64), {
                g.longs(OH_NN_DEPTH_TO_SPACE_BLOCK_SIZE, {2}), g.number(OH_NN_DEPTH_TO_SPACE_MODE, 0)});
            x = conv(x, 64, 64, true);
        }
        x = conv(x, 64, 64, true);
        const Index output = conv(x, 64, 3);
        if (left) throw std::runtime_error("SR_WEIGHT_END");
        g.build({input}, output);
    }

private:
    Graph& g;
    const uint8_t* p;
    size_t left;
    int size = Upscaler::kTile;

    Shape shape(int c) const { return {1, size, size, c}; }

    Index add(Index x, Index y)
    {
        return g.op(OH_NN_OPS_ADD, {x, y}, shape(64), {g.activation(OH_NN_ADD_ACTIVATIONTYPE)});
    }

    Index residual(Index x, Index y)
    {
        const float scale = 0.2f;
        const Index value = g.data({1}, &scale);
        return add(x, g.op(OH_NN_OPS_MUL, {y, value}, shape(64), {g.activation(OH_NN_MUL_ACTIVATION_TYPE)}));
    }

    Index concat(Nodes channels, int out)
    {
        return g.op(OH_NN_OPS_CONCAT, channels, shape(out), {g.longs(OH_NN_CONCAT_AXIS, {3})});
    }

    Index conv(Index x, int in, int out, bool leaky = false)
    {
        const size_t count = 9 * in * out;
        const size_t bytes = 4 + count * 2 + out * 4;
        if (left < bytes) throw std::runtime_error("SR_WEIGHT_BOUNDS");
        uint32_t tag;
        std::memcpy(&tag, p, sizeof(tag));
        if (tag != 0x01306b47u) throw std::runtime_error("SR_WEIGHT_FORMAT");
        std::vector<float> kernel(count), bias(out);
        for (int filter = 0; filter < out; ++filter) {
            for (int channel = 0; channel < in; ++channel) {
                for (int i = 0; i < 9; ++i) {
                    uint16_t half;
                    std::memcpy(&half, p + 4 + ((filter * in + channel) * 9 + i) * 2, 2);
                    kernel[(filter * 9 + i) * in + channel] = ncnn::float16_to_float32(half);
                }
            }
        }
        std::memcpy(bias.data(), p + 4 + 2 * count, 4 * out);
        p += bytes;
        left -= bytes;
        const auto weights = g.data({out, 3, 3, in}, kernel.data());
        const auto offset = g.data({out}, bias.data());
        auto result = g.op(OH_NN_OPS_CONV2D, {x, weights, offset}, shape(out), {
            g.longs(OH_NN_CONV2D_STRIDES, {1, 1}), g.longs(OH_NN_CONV2D_DILATION, {1, 1}),
            g.longs(OH_NN_CONV2D_PAD, {1, 1, 1, 1}), g.longs(OH_NN_CONV2D_GROUP, {1}),
            g.activation(OH_NN_CONV2D_ACTIVATION_TYPE)});
        if (!leaky) return result;
        return g.op(OH_NN_OPS_LEAKY_RELU, {result}, shape(out),
                    {g.coeff(OH_NN_LEAKY_RELU_NEGATIVE_SLOPE, 0.2f)});
    }
};

constexpr int kHeads = 3;
constexpr int kTokens = 1370;
constexpr int kWidth = 64;
constexpr size_t kStride = kTokens * kWidth;
constexpr size_t kElements = kHeads * kStride;

} // namespace

Upscaler::Upscaler(int scale, const uint8_t* weights, size_t bytes) : channels_(scale == 4 ? 3 : 12)
{
    Rrdb(graph_, weights, bytes).compile(channels_, scale == 4 ? 6 : 23);
}

ncnn::Mat Upscaler::infer(const ncnn::Mat& tile)
{
    if (tile.c != channels_ || tile.w != kTile || tile.h != kTile || tile.elempack != 1)
        throw std::runtime_error("NPU_TILE");
    std::vector<float> packed(kTile * kTile * channels_);
    for (int c = 0; c < channels_; ++c) {
        const float* plane = tile.channel(c);
        for (int i = 0; i < kTile * kTile; ++i) packed[i * channels_ + c] = plane[i];
    }
    constexpr int edge = 4 * kTile;
    const auto* prediction = graph_.predict({{packed.data(), packed.size()}}, edge * edge * 3);
    ncnn::Mat result(edge, edge, 3);
    if (result.empty()) throw std::runtime_error("SR_CAPACITY");
    for (int c = 0; c < 3; ++c) {
        float* plane = result.channel(c);
        for (int i = 0; i < edge * edge; ++i) plane[i] = prediction[3 * i + c];
    }
    return result;
}

Attention::Attention()
{
    const Shape tokens{1, kHeads, kTokens, kWidth};
    const Shape scores{1, kHeads, kTokens, kTokens};
    Index q = graph_.data(tokens), k = graph_.data(tokens), v = graph_.data(tokens);
    auto product = [&](Index a, Index b, bool transposeB, const Shape& out) {
        return graph_.op(OH_NN_OPS_MATMUL, {a, b}, out, {graph_.flag(OH_NN_MATMUL_TRANSPOSE_A, false),
            graph_.flag(OH_NN_MATMUL_TRANSPOSE_B, transposeB), graph_.activation(OH_NN_MATMUL_ACTIVATION_TYPE)});
    };
    const Index qk = product(q, k, true, scores);
    const float inv = 1.f / std::sqrt(float(kWidth));
    const Index scale = graph_.data({1}, &inv);
    const Index logits = graph_.op(OH_NN_OPS_MUL, {qk, scale}, scores,
                                   {graph_.activation(OH_NN_MUL_ACTIVATION_TYPE)});
    const Index prob = graph_.op(OH_NN_OPS_SOFTMAX, {logits}, scores, {graph_.longs(OH_NN_SOFTMAX_AXIS, {3})});
    graph_.build({q, k, v}, product(prob, v, false, tokens));
}

// Check representative rows of every invocation. Layout errors, unsupported
// broadcasting and FP16 overflow must never become a plausible-looking depth map.
static void validateRow(const float* q, const float* k, const float* v, const float* actual)
{
    float weights[kTokens];
    for (int i = 0; i < kTokens; ++i) {
        float score = 0;
        for (int j = 0; j < kWidth; ++j) score += q[j] * k[i * kWidth + j];
        weights[i] = score * 0.125f;
    }
    const float peak = *std::max_element(weights, weights + kTokens);
    float total = 0;
    for (float& value : weights) {
        value = std::exp(value - peak);
        total += value;
    }
    float error = 0, norm = 0;
    for (int j = 0; j < kWidth; ++j) {
        float sum = 0;
        for (int i = 0; i < kTokens; ++i) sum += weights[i] * v[i * kWidth + j];
        error += std::abs(sum / total - actual[j]);
        norm += std::abs(sum / total);
    }
    if (!std::isfinite(error) || error > 0.02f * norm + 0.002f * kWidth)
        throw std::runtime_error("NNRT_ATTENTION_MISMATCH");
}

void Attention::run(const std::vector<ncnn::Mat>& inputs, ncnn::Mat& result, const ncnn::Option& opt)
{
    if (inputs.size() != 3) throw std::runtime_error("NNRT_QUERY");
    for (const auto& mat : inputs) {
        if (mat.w != kWidth || mat.h != kTokens || mat.c != 12 || mat.cstep != kStride ||
            mat.elempack != 1 || mat.elemsize != sizeof(float)) throw std::runtime_error("NNRT_TOKENS");
    }
    result.create(kWidth, kTokens, 12, sizeof(float), 1, opt.blob_allocator);
    if (result.empty()) throw std::runtime_error("NNRT_ALLOC");
    for (int h = 0; h < 12; h += kHeads) {
        const float* q = inputs[0].channel(h);
        const float* k = inputs[1].channel(h);
        const float* v = inputs[2].channel(h);
        const auto* output = graph_.predict({{q, kElements}, {k, kElements}, {v, kElements}}, kElements);
        if (!std::all_of(output, output + kElements, [](float x) { return std::isfinite(x); }))
            throw std::runtime_error("NNRT_ATTENTION_NONFINITE");
        const size_t pos = size_t((h * 113 + 1) % kTokens) * kWidth;
        validateRow(q + pos, k, v, output + pos);
        std::copy_n(output, kElements, static_cast<float*>(result.channel(h)));
    }
}

} // namespace spatial::nn
