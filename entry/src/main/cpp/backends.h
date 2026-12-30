#pragma once
#include "backend_policy.h"
#include <string>

namespace spatial {
struct Devices {
    bool npu = false;
    bool vulkan = false;
    size_t id = 0;
    std::string accelerator;
    std::string gpu;
};
const Devices& devices();
extern thread_local BackendMode activeBackend;
void logBackend(const char* name, const std::string& detail);
void reportBackend(const std::string& model, const std::string& engine);
std::string lastBackends();
bool npuReady(const char* model);
bool vulkanReady(const char* model, Workload workload);
bool backendAllowed(const char* model, Accelerator engine);
void rejectBackend(const char* model, Accelerator engine, const char* reason);
} // namespace spatial
