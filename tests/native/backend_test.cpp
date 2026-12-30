#include "backend_policy.h"
#include <iostream>
#include <stdexcept>
using namespace spatial;

static void require(bool condition, const char* reason)
{
    if (!condition) throw std::runtime_error(reason);
}

int main()
{
    try {
        BackendHistory history;
        constexpr auto npu = Accelerator::Npu;
        constexpr auto vk = Accelerator::Vulkan;
        require(allowsBackend(BackendMode::Auto, npu) && allowsBackend(BackendMode::Auto, vk), "automatic");
        require(allowsBackend(BackendMode::Npu, npu) && !allowsBackend(BackendMode::Npu, vk), "NPU only");
        require(!allowsBackend(BackendMode::Vulkan, npu) && allowsBackend(BackendMode::Vulkan, vk), "Vulkan only");
        require(!allowsBackend(BackendMode::Cpu, npu) && !allowsBackend(BackendMode::Cpu, vk), "CPU only");
        require(supportsGpuJob(Workload::Transformer, "Mali-G610", 4096, BackendMode::Vulkan), "explicit choice");
        require(!supportsGpuJob(Workload::Transformer, "Mali-G610", 128, BackendMode::Vulkan), "keep memory guard");
        require(history.describe().empty(), "a detected device is not a completed inference");
        history.reject("DA3 Base", npu, "CANCELLED");
        require(history.allowed("DA3 Base", npu), "cancel must not disable an accelerator");
        history.reject("DA3 Base", npu, "NNRT_BUILD_1");
        require(!history.allowed("DA3 Base", npu), "repeat NPU compilation after failure");
        require(history.allowed("DA3 Base", vk), "Vulkan not eligible after NPU failure");
        require(history.allowed("x2plus", npu), "model-specific failure disabled unrelated networks");
        history.record("DA3 Base", "Vulkan");
        require(history.describe().find("DA3 Base · Vulkan（NPU 编译失败）") != std::string::npos, "compile diagnostic");
        history.reject("DA3 Base", vk, "EXTRACT");
        history.record("DA3 Base", "CPU");
        require(history.describe().find("DA3 Base · CPU") != std::string::npos, "incorrect last engine");
        require(history.describe().find("Vulkan") == std::string::npos, "older report retained");
        require(BackendHistory().allowed("DA3 Base", npu), "session must retry on relaunch");

        require(!supportsGpuJob(Workload::Transformer, "Mali-G610 MC6", 4096), "UI starvation regression");
        require(!supportsGpuJob(Workload::Transformer, "GPU", 200), "low memory transformer");
        require(supportsGpuJob(Workload::Upscale, "GPU", 200), "tiled SR eligibility");
        require(!supportsGpuJob(Workload::Inpaint, "GPU", 0), "zero memory");
        require(supportsGpuJob(Workload::Inpaint, "GPU", 1024), "sufficient memory");
    } catch (const std::exception& e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
