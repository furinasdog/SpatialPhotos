#pragma once

#include "nn_graph.h"
#include <mat.h>

namespace spatial::nn {

class Upscaler {
public:
    static constexpr int kTile = 144;
    Upscaler(int scale, const uint8_t* weights, size_t bytes);
    ncnn::Mat infer(const ncnn::Mat& tile);
private:
    int channels_;
    Graph graph_;
};

// The same attention graph is shared by the twelve DA3 encoder blocks. Each
// invocation uses a small group of heads to keep peak memory bounded.
class Attention {
public:
    Attention();
    void run(const std::vector<ncnn::Mat>& inputs, ncnn::Mat& result, const ncnn::Option& opt);
private:
    Graph graph_;
};

} // namespace spatial::nn
