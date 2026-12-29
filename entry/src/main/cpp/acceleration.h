#pragma once

#include <net.h>
#include <stdexcept>
#include <string>
#ifdef SPATIAL_DEVICE
#include "backends.h"
#endif

namespace spatial {

inline void configure(ncnn::Net& net, bool gpu, bool precise)
{
    net.opt.num_threads = 4;
    net.opt.lightmode = true;
    net.opt.use_vulkan_compute = gpu;
    net.opt.use_fp16_arithmetic = false;
    if (precise) {
        net.opt.use_fp16_storage = false;
        net.opt.use_fp16_packed = false;
        net.opt.use_bf16_storage = false;
    }
#if defined(SPATIAL_DEVICE) && NCNN_VULKAN
    if (gpu) net.set_vulkan_device(ncnn::get_default_gpu_index());
#endif
}

// Retry with a fresh net. No output from a failed attempt may be committed.
// Host tools always exercise the deterministic CPU reference.
template<typename Run>
auto runWithFallback(const char* model, Run run, bool repair = false) -> decltype(run(false))
{
#ifdef SPATIAL_DEVICE
    if (vulkanReady(model, repair ? Workload::Inpaint : Workload::Transformer)) {
        try {
            logBackend(model, "begin Vulkan");
            auto result = run(true);
            reportBackend(model, "Vulkan");
            return result;
        } catch (const std::exception& e) {
            if (std::string(e.what()) == "CANCELLED") throw;
            rejectBackend(model, Accelerator::Vulkan, e.what());
        }
    }
    auto result = run(false);
    reportBackend(model, "CPU");
    return result;
#else
    (void)repair;
    (void)model;
    return run(false);
#endif
}

} // namespace spatial
