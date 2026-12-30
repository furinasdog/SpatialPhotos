#pragma once

#include <cstdint>
#include <map>
#include <mutex>
#include <string>
#include <utility>

namespace spatial {

enum class Workload { Transformer, Inpaint, Upscale };
enum class Accelerator { Npu, Vulkan };
enum class BackendMode { Auto, Npu, Vulkan, Cpu };

inline bool allowsBackend(BackendMode mode, Accelerator engine)
{
    return mode == BackendMode::Auto ||
           (mode == BackendMode::Npu && engine == Accelerator::Npu) ||
           (mode == BackendMode::Vulkan && engine == Accelerator::Vulkan);
}

// Conservative working set plus room for the display compositor. ncnn reports
// the available heap in MiB. The driver can change this budget between jobs.
inline bool supportsGpuJob(Workload kind, const std::string& gpu, uint32_t budget, BackendMode mode = BackendMode::Auto)
{
    // On the G610 a 518-square transformer monopolized the graphics queue
    // for over two minutes. Keep the compositor responsive on this family.
    if (!allowsBackend(mode, Accelerator::Vulkan)) return false;
    if (mode == BackendMode::Auto && gpu.find("Mali-G610") != std::string::npos) return false;
    switch (kind) {
        case Workload::Transformer: return budget >= 384;
        case Workload::Inpaint: return budget >= 256;
        case Workload::Upscale: return budget >= 192;
    }
    return false;
}

// Keep failed model/driver pairs out of subsequent photos. The cache is
// process-local: reopening the application allows driver changes to take effect.
class BackendHistory {
public:
    bool allowed(const std::string& model, Accelerator engine) const
    {
        std::lock_guard<std::mutex> lock(mutex_);
        return failures_.count({model, engine}) == 0;
    }

    void reject(const std::string& model, Accelerator engine, const std::string& reason)
    {
        if (reason == "CANCELLED") return;
        std::lock_guard<std::mutex> lock(mutex_);
        failures_.emplace(std::make_pair(model, engine), reason);
    }

    void record(const std::string& model, const std::string& engine)
    {
        std::lock_guard<std::mutex> lock(mutex_);
        reports_[model] = engine;
    }

    std::string describe() const
    {
        std::lock_guard<std::mutex> lock(mutex_);
        std::string result;
        for (const auto& item : reports_) {
            if (!result.empty()) result += '\n';
            result += item.first + " · " + item.second;
            const auto npu = failures_.find({item.first, Accelerator::Npu});
            if (npu != failures_.end()) {
                result += npu->second.rfind("NNRT_BUILD_", 0) == 0 ? "（NPU 编译失败）" : "（NPU 回退）";
            } else if (failures_.count({item.first, Accelerator::Vulkan})) {
                result += "（Vulkan 回退）";
            }
        }
        return result;
    }

private:
    mutable std::mutex mutex_;
    std::map<std::pair<std::string, Accelerator>, std::string> failures_;
    std::map<std::string, std::string> reports_;
};

} // namespace spatial
