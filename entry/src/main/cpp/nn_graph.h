#pragma once
#include <neural_network_runtime/neural_network_core.h>
#include <neural_network_runtime/neural_network_runtime.h>
#include <cstdint>
#include <string>
#include <vector>

namespace spatial::nn {

using Index = uint32_t;
using Shape = std::vector<int32_t>;
using Nodes = std::vector<Index>;

struct View {
    const float* data;
    size_t elements;
};

// Small, typed owner for the public NNRt graph API. A Graph owns all of the
// driver's objects and never borrows JavaScript memory on a worker thread.
class Graph {
public:
    Graph();
    ~Graph();
    Graph(const Graph&) = delete;
    Graph& operator=(const Graph&) = delete;

    Index data(const Shape& dims, const float* weights = nullptr);
    Index longs(OH_NN_TensorType kind, const std::vector<int64_t>& values);
    Index number(OH_NN_TensorType kind, int32_t value);
    Index activation(OH_NN_TensorType kind);
    Index coeff(OH_NN_TensorType kind, float value);
    Index flag(OH_NN_TensorType kind, bool value);
    Index op(OH_NN_OperationType type, Nodes in, const Shape& shape, Nodes params = {});
    void build(Nodes inputs, Index output);
    const float* predict(const std::vector<View>& inputs, size_t outputSize);

private:
    Index add(const Shape& dims, OH_NN_DataType element, OH_NN_TensorType kind, const void* bytes, size_t length);
    NN_Tensor* allocate(size_t index, bool input);
    size_t id_ = 0;
    Index tensors_ = 0;
    std::vector<int> operations_;
    OH_NNModel* model_ = nullptr;
    OH_NNCompilation* build_ = nullptr;
    OH_NNExecutor* exec_ = nullptr;
    std::vector<NN_Tensor*> inputs_;
    NN_Tensor* output_ = nullptr;
};

} // namespace spatial::nn
