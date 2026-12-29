#include "nn_graph.h"
#include "backends.h"
#include <cstring>
#include <memory>
#include <stdexcept>

namespace spatial::nn {
namespace {

void check(OH_NN_ReturnCode result, const std::string& name)
{
    if (result != OH_NN_SUCCESS) throw std::runtime_error("NNRT_" + name + "_" + std::to_string(int(result)));
}

struct Descriptor {
    NN_TensorDesc* desc;
    ~Descriptor() { if (desc) OH_NNTensorDesc_Destroy(&desc); }
};

OH_NN_UInt32Array array(Nodes& values)
{
    return {values.empty() ? nullptr : values.data(), static_cast<uint32_t>(values.size())};
}

float* memory(NN_Tensor* tensor, size_t n)
{
    size_t capacity = 0;
    check(OH_NNTensor_GetSize(tensor, &capacity), "LENGTH");
    auto p = static_cast<float*>(OH_NNTensor_GetDataBuffer(tensor));
    if (!p || capacity < n * sizeof(float)) throw std::runtime_error("NNRT_BUFFER");
    return p;
}
}

Graph::Graph()
{
    if (!devices().npu) throw std::runtime_error("NNRT_UNAVAILABLE");
    id_ = devices().id;
    model_ = OH_NNModel_Construct();
    if (!model_) throw std::runtime_error("NNRT_MODEL");
}

Graph::~Graph()
{
    for (auto& tensor : inputs_) if (tensor) OH_NNTensor_Destroy(&tensor);
    if (output_) OH_NNTensor_Destroy(&output_);
    if (exec_) OH_NNExecutor_Destroy(&exec_);
    if (build_) OH_NNCompilation_Destroy(&build_);
    if (model_) OH_NNModel_Destroy(&model_);
}

Index Graph::add(const Shape& dims, OH_NN_DataType element, OH_NN_TensorType kind, const void* bytes, size_t length)
{
    Descriptor d{OH_NNTensorDesc_Create()};
    if (!d.desc) throw std::runtime_error("NNRT_DESCRIPTOR");
    check(OH_NNTensorDesc_SetDataType(d.desc, element), "TYPE");
    check(OH_NNTensorDesc_SetFormat(d.desc, OH_NN_FORMAT_NHWC), "FORMAT");
    check(OH_NNTensorDesc_SetShape(d.desc, dims.data(), dims.size()), "SHAPE");
    check(OH_NNModel_AddTensorToModel(model_, d.desc), "TENSOR");
    const Index index = tensors_++;
    if (kind != OH_NN_TENSOR) check(OH_NNModel_SetTensorType(model_, index, kind), "PARAMETER");
    if (bytes) check(OH_NNModel_SetTensorData(model_, index, bytes, length), "CONSTANT");
    return index;
}

Index Graph::data(const Shape& dims, const float* weights)
{
    size_t n = 1;
    for (auto d : dims) {
        if (d <= 0 || n > (1u << 28) / uint32_t(d)) throw std::runtime_error("NNRT_DIM");
        n *= d;
    }
    return add(dims, OH_NN_FLOAT32, OH_NN_TENSOR, weights, n * sizeof(float));
}

Index Graph::longs(OH_NN_TensorType kind, const std::vector<int64_t>& values)
{
    return add({int32_t(values.size())}, OH_NN_INT64, kind, values.data(), values.size() * sizeof(int64_t));
}

Index Graph::number(OH_NN_TensorType kind, int32_t value)
{
    return add({1}, OH_NN_INT32, kind, &value, sizeof(value));
}

Index Graph::activation(OH_NN_TensorType kind)
{
    const int8_t code = OH_NN_FUSED_NONE;
    return add({1}, OH_NN_INT8, kind, &code, sizeof(code));
}

Index Graph::coeff(OH_NN_TensorType kind, float value)
{
    return add({1}, OH_NN_FLOAT32, kind, &value, sizeof(value));
}

Index Graph::flag(OH_NN_TensorType kind, bool value)
{
    return add({1}, OH_NN_BOOL, kind, &value, sizeof(value));
}

Index Graph::op(OH_NN_OperationType type, Nodes in, const Shape& shape, Nodes params)
{
    const Index output = data(shape);
    auto par = array(params);
    auto inputs = array(in);
    Nodes one{output};
    auto result = array(one);
    check(OH_NNModel_AddOperation(model_, type, &par, &inputs, &result), "OP_" + std::to_string(int(type)));
    operations_.push_back(int(type));
    return output;
}

NN_Tensor* Graph::allocate(size_t index, bool input)
{
    Descriptor desc{input ? OH_NNExecutor_CreateInputTensorDesc(exec_, index) :
                            OH_NNExecutor_CreateOutputTensorDesc(exec_, index)};
    if (!desc.desc) throw std::runtime_error("NNRT_IO_DESCRIPTOR");
    auto tensor = OH_NNTensor_Create(id_, desc.desc);
    if (!tensor) throw std::runtime_error("NNRT_ALLOC");
    return tensor;
}

void Graph::build(Nodes inputs, Index output)
{
    auto arguments = array(inputs);
    Nodes dst{output};
    auto result = array(dst);
    check(OH_NNModel_SpecifyInputsAndOutputs(model_, &arguments, &result), "IO");
    check(OH_NNModel_Finish(model_), "FINISH");
    const bool* supported = nullptr;
    uint32_t count = 0;
    check(OH_NNModel_GetAvailableOperations(model_, id_, &supported, &count), "CHECK");
    if (count == operations_.size() && supported) {
        for (unsigned i = 0; i < count; ++i) {
            if (!supported[i]) throw std::runtime_error("NNRT_UNSUPPORTED_" + std::to_string(operations_[i]));
        }
    } else {
        // Some vendors can only report support once the entire graph has been
        // compiled. Never dereference a missing or inconsistently sized list.
        logBackend("NNRt", "operation information " + std::to_string(count) + "/" +
                   std::to_string(operations_.size()) + (supported ? "" : " (empty)"));
    }
    build_ = OH_NNCompilation_Construct(model_);
    if (!build_) throw std::runtime_error("NNRT_COMPILE");
    check(OH_NNCompilation_SetDevice(build_, id_), "DEVICE");
    // Hints are optional. Some NPU drivers manage precision and frequency themselves.
    OH_NNCompilation_EnableFloat16(build_, true);
    OH_NNCompilation_SetPerformanceMode(build_, OH_NN_PERFORMANCE_MEDIUM);
    check(OH_NNCompilation_Build(build_), "BUILD");
    OH_NNModel_Destroy(&model_);
    exec_ = OH_NNExecutor_Construct(build_);
    if (!exec_) throw std::runtime_error("NNRT_EXECUTOR");
    for (size_t i = 0; i < inputs.size(); ++i) inputs_.push_back(allocate(i, true));
    output_ = allocate(0, false);
}

const float* Graph::predict(const std::vector<View>& inputs, size_t outputSize)
{
    if (!exec_ || inputs.size() != inputs_.size()) throw std::runtime_error("NNRT_ARGUMENTS");
    for (size_t i = 0; i < inputs.size(); ++i) {
        std::memcpy(memory(inputs_[i], inputs[i].elements), inputs[i].data, inputs[i].elements * sizeof(float));
    }
    check(OH_NNExecutor_RunSync(exec_, inputs_.data(), inputs_.size(), &output_, 1), "PREDICT");
    return memory(output_, outputSize);
}
} // namespace spatial::nn
