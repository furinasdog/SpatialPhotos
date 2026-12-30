#include "acceleration.h"

namespace spatial {
bool vulkanReady(const char* model, Workload workload)
{
#if NCNN_VULKAN
    if (!backendAllowed(model, Accelerator::Vulkan) || !devices().vulkan ||
        !supportsGpuJob(workload, devices().gpu, UINT32_MAX, activeBackend)) return false;
    // Keep ncnn's global instance across captures, and re-check the *current*
    // heap before allocating each model. A low budget is a temporary condition.
    static const auto* gpu = []() -> const ncnn::VulkanDevice* {
        try {
            if (ncnn::create_gpu_instance() != 0 || ncnn::get_gpu_count() <= 0 ||
                ncnn::get_default_gpu_index() < 0) return nullptr;
            return ncnn::get_gpu_device();
        } catch (const std::exception&) {
            return nullptr;
        }
    }();
    return gpu && supportsGpuJob(workload, devices().gpu, gpu->get_heap_budget(), activeBackend);
#else
    (void)model;
    (void)workload;
    return false;
#endif
}
} // namespace spatial
