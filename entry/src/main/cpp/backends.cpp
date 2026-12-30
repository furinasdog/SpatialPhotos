#include "backends.h"
#include <neural_network_runtime/neural_network_core.h>
#include <vulkan/vulkan.h>
#include <algorithm>
#include <vector>
#include <hilog/log.h>

namespace spatial {
thread_local BackendMode activeBackend = BackendMode::Auto;
namespace {
BackendHistory history;

Devices discover()
{
    Devices result;
    const size_t* ids = nullptr;
    uint32_t count = 0;
    if (OH_NNDevice_GetAllDevicesID(&ids, &count) == OH_NN_SUCCESS && ids) {
        for (uint32_t i = 0; i < count; ++i) {
            OH_NN_DeviceType type{};
            if (OH_NNDevice_GetType(ids[i], &type) != OH_NN_SUCCESS || type != OH_NN_ACCELERATOR) continue;
            result.npu = true;
            result.id = ids[i];
            const char* name = nullptr;
            result.accelerator = OH_NNDevice_GetName(ids[i], &name) == OH_NN_SUCCESS && name ? name : "NNRt";
            break;
        }
    }
    VkApplicationInfo info{};
    info.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO;
    info.pApplicationName = "SpatialPhotos";
    info.apiVersion = VK_API_VERSION_1_1;
    VkInstanceCreateInfo ci{};
    ci.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO;
    ci.pApplicationInfo = &info;
    VkInstance instance = VK_NULL_HANDLE;
    if (vkCreateInstance(&ci, nullptr, &instance) != VK_SUCCESS) return result;
    VkPhysicalDevice list[8]{};
    count = 8;
    if (vkEnumeratePhysicalDevices(instance, &count, list) == VK_SUCCESS) {
        for (unsigned i = 0; i < count; ++i) {
            VkPhysicalDeviceProperties props{};
            vkGetPhysicalDeviceProperties(list[i], &props);
            if (props.deviceType == VK_PHYSICAL_DEVICE_TYPE_CPU) continue;
            uint32_t n = 0;
            vkGetPhysicalDeviceQueueFamilyProperties(list[i], &n, nullptr);
            std::vector<VkQueueFamilyProperties> queues(n);
            vkGetPhysicalDeviceQueueFamilyProperties(list[i], &n, queues.data());
            if (std::any_of(queues.begin(), queues.end(), [](const VkQueueFamilyProperties& q) {
                return q.queueCount > 0 && (q.queueFlags & VK_QUEUE_COMPUTE_BIT);
            })) {
                result.gpu = props.deviceName;
                result.vulkan = true;
                break;
            }
        }
    }
    vkDestroyInstance(instance, nullptr);
    return result;
}
}
void logBackend(const char* name, const std::string& detail)
{
    OH_LOG_Print(LOG_APP, LOG_INFO, 0x0000, "SpatialEngine", "%{public}s %{public}s", name, detail.c_str());
}

void reportBackend(const std::string& model, const std::string& engine)
{
    history.record(model, engine);
    logBackend(model.c_str(), engine);
}

std::string lastBackends()
{
    return history.describe();
}

bool backendAllowed(const char* model, Accelerator engine)
{
    return allowsBackend(activeBackend, engine) && history.allowed(model, engine);
}

bool npuReady(const char* model)
{
    return backendAllowed(model, Accelerator::Npu) && devices().npu;
}

void rejectBackend(const char* model, Accelerator engine, const char* reason)
{
    history.reject(model, engine, reason);
    logBackend(model, std::string(engine == Accelerator::Npu ? "NPU fallback: " : "Vulkan fallback: ") + reason);
}

const Devices& devices()
{
    static const Devices result = discover();
    return result;
}
} // namespace spatial
