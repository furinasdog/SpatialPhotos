#include "scene.h"
#include "repair.h"
#include "style.h"
#include "da3.h"
#include "superres.h"
#include "backends.h"
#include <condition_variable>

#include <napi/native_api.h>
#include <multimedia/image_framework/image/pixelmap_native.h>
#include <rawfile/raw_file_manager.h>

#include <atomic>
#include <cmath>
#include <cstring>
#include <memory>
#include <mutex>
#include <stdexcept>
#include <string>
#include <utility>
#include <unistd.h>

namespace {
using namespace spatial;
using Manager = std::unique_ptr<NativeResourceManager, decltype(&OH_ResourceManager_ReleaseNativeResourceManager)>;
using Map = std::unique_ptr<OH_PixelmapNative, decltype(&OH_PixelmapNative_Release)>;

enum class Task { Probe, Style, Enhance, Erase, Estimate, EstimateBase, Repair, Layers, Background, Still, Movie };

struct Layer {
    int left, top, width, height;
    float shift;
    Map map;
    std::vector<float> mesh;
};

std::mutex workerGate;
std::atomic<BackendMode> requestedBackend{BackendMode::Auto};
std::atomic<int> percent{0};
std::atomic<bool> cancel{false};
std::atomic<uint32_t> generation{0};
std::atomic<int> depthStep{0};
std::atomic<int> enhanced{0};
std::mutex pauseMutex;
std::condition_variable resume;
bool paused = false;

bool checkpoint(uint32_t owner)
{
    std::unique_lock<std::mutex> guard(pauseMutex);
    resume.wait(guard, [&] { return !paused || owner != generation.load(); });
    return owner == generation.load();
}

void check(bool ok, const char* message)
{
    if (!ok) throw std::runtime_error(message);
}

struct Job {
    Task task;
    const BackendMode backend = requestedBackend.load();
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    std::string description;
    Image input{};
    // All callers own a private readPixels buffer that is never mutated or
    // transferred after dispatch. Retain it until the JS completion callback.
    napi_ref pixelOwner = nullptr;
    const uint8_t* bgra = nullptr;
    Depth depth;
    std::vector<float> strokes;
    Manager resources{nullptr, OH_ResourceManager_ReleaseNativeResourceManager};
    std::vector<Layer> layers;
    Pose pose{};
    Crop crop{};
    Map still{nullptr, OH_PixelmapNative_Release};
    double probability = 0;
    int scale = 0;
    bool limited = true;
    int fd = -1;
    std::string error;
    uint32_t owner = generation.load();

    explicit Job(Task kind) : task(kind) {}
    ~Job()
    {
        if (fd >= 0) close(fd);
    }
};

std::vector<uint8_t> readAsset(NativeResourceManager* manager, const char* path, size_t expected)
{
    std::unique_ptr<RawFile, decltype(&OH_ResourceManager_CloseRawFile)> file(
        OH_ResourceManager_OpenRawFile(manager, path), OH_ResourceManager_CloseRawFile);
    check(file && OH_ResourceManager_GetRawFileSize(file.get()) == static_cast<long>(expected), "MODEL_MISSING");
    std::vector<uint8_t> bytes(expected);
    size_t pos = 0;
    while (pos < expected) {
        const int n = OH_ResourceManager_ReadRawFile(file.get(), bytes.data() + pos, expected - pos);
        check(n > 0 && size_t(n) <= expected - pos, "MODEL_READ");
        pos += static_cast<size_t>(n);
    }
    return bytes;
}

Map makeMap(std::vector<uint8_t>& pixels, int w, int h)
{
    OH_Pixelmap_InitializationOptions* raw = nullptr;
    check(OH_PixelmapInitializationOptions_Create(&raw) == IMAGE_SUCCESS && raw, "MAP_OPTIONS");
    std::unique_ptr<OH_Pixelmap_InitializationOptions, decltype(&OH_PixelmapInitializationOptions_Release)>
        options(raw, OH_PixelmapInitializationOptions_Release);
    check(OH_PixelmapInitializationOptions_SetWidth(raw, w) == IMAGE_SUCCESS &&
          OH_PixelmapInitializationOptions_SetHeight(raw, h) == IMAGE_SUCCESS &&
          OH_PixelmapInitializationOptions_SetSrcPixelFormat(raw, PIXEL_FORMAT_RGBA_8888) == IMAGE_SUCCESS &&
          OH_PixelmapInitializationOptions_SetPixelFormat(raw, PIXEL_FORMAT_RGBA_8888) == IMAGE_SUCCESS &&
          OH_PixelmapInitializationOptions_SetAlphaType(raw, PIXELMAP_ALPHA_TYPE_PREMULTIPLIED) == IMAGE_SUCCESS,
          "MAP_FORMAT");
    OH_PixelmapNative* map = nullptr;
    // The data-taking constructor interprets its input as straight alpha and converts it.
    // Plane colors already include coverage. Writing to the empty map copies RGBA rows
    // as-is and avoids a second multiply (visible as dark bands at fractional depths).
    check(OH_PixelmapNative_CreateEmptyPixelmap(raw, &map) == IMAGE_SUCCESS && map, "MAP_CREATE");
    Map result(map, OH_PixelmapNative_Release);
    check(OH_PixelmapNative_WritePixels(map, pixels.data(), pixels.size()) == IMAGE_SUCCESS, "MAP_WRITE");
    return result;
}

std::string describeDevices()
{
    const auto& device = devices();
    std::string label;
    if (device.npu) {
        auto name = device.accelerator;
        const size_t chip = name.find("Kirin");
        if (chip != std::string::npos) {
            name = name.substr(chip);
            name = name.substr(0, name.find('_'));
        }
        label = "NPU · " + name + "\n";
    }
    if (device.vulkan) label += "Vulkan · " + device.gpu + "\n";
    label += "CPU · ncnn";
    return label;
}

void run(Job& job)
{
    if (job.task == Task::Probe) {
        job.description = describeDevices();
        return;
    }
    // Bound peak memory if a preview is closed while its worker is still generating planes.
    std::lock_guard<std::mutex> guard(workerGate);
    activeBackend = job.backend;
    // All processing entry points receive the same BGRA area buffer. Keep conversion off the UI
    // thread and keep ncnn, the plane compositor and the AVC encoder consistently RGBA.
    if (job.task == Task::Estimate || job.task == Task::EstimateBase ||
        job.task == Task::Repair || job.task == Task::Enhance || job.task == Task::Erase)
        check(checkpoint(job.owner), "CANCELLED");
    // Copy and swizzle on the worker, not on the touch/animation thread.
    job.input.rgba.assign(job.bgra, job.bgra + size_t(job.input.width) * job.input.height * 4);
    fromBgra(job.input, job.task == Task::Enhance || job.task == Task::Erase);
    const int w = job.input.width, h = job.input.height;
    switch (job.task) {
        case Task::Probe: break;
        case Task::Style: {
            auto graph = readAsset(job.resources.get(), "model/isacg.param", kStyleGraph);
            graph.push_back(0);
            const auto weights = readAsset(job.resources.get(), "model/isacg.bin", kStyleWeights);
            job.probability = acgProbability(job.input, reinterpret_cast<const char*>(graph.data()),
                                             weights.data(), weights.size());
            reportBackend("IsACG v2", "CPU");
            break;
        }
        case Task::Erase: {
            auto graph = readAsset(job.resources.get(), "model/repair.param", kRepairGraph);
            graph.push_back(0);
            const auto weights = readAsset(job.resources.get(), "model/repair.bin", kRepairWeights);
            check(checkpoint(job.owner), "CANCELLED");
            inpaintSelection(job.input, job.strokes, reinterpret_cast<const char*>(graph.data()),
                             weights.data(), weights.size());
            check(checkpoint(job.owner), "CANCELLED");
            job.still = makeMap(job.input.rgba, w, h);
            break;
        }
        case Task::Enhance: {
            const bool anime = job.scale == 4;
            const std::string base = anime ? "model/sr/anime" : "model/sr/real";
            auto graph = readAsset(job.resources.get(), (base + ".param").c_str(), anime ? kAnimeGraph : kRealGraph);
            graph.push_back(0);
            const auto weights = readAsset(job.resources.get(), (base + ".bin").c_str(),
                                          anime ? kAnimeWeights : kRealWeights);
            Image output = enhance(job.input, job.scale, reinterpret_cast<const char*>(graph.data()),
                                   weights.data(), weights.size(), [&](int progress) {
                if (!checkpoint(job.owner)) return false;
                enhanced.store(progress);
                return true;
            }, job.limited);
            job.still = makeMap(output.rgba, output.width, output.height);
            break;
        }
        case Task::Estimate: {
            auto graph = readAsset(job.resources.get(), "model/depth.param", 35703);
            graph.push_back(0);
            const auto weights = readAsset(job.resources.get(), "model/depth.bin", 50592872);
            const char* description = reinterpret_cast<const char*>(graph.data());
            job.depth = estimate(job.input, description, weights.data(), weights.size());
            break;
        }
        case Task::EstimateBase: {
            int step = 0;
            job.depth = estimateBase(job.input, [&](const std::string& path, size_t bytes) {
                check(checkpoint(job.owner), "CANCELLED");
                if (path.find(".param") != std::string::npos) depthStep.store(++step);
                return readAsset(job.resources.get(), path.c_str(), bytes);
            });
            break;
        }
        case Task::Repair: {
            const auto hole = occlusionMask(job.input, job.depth);
            if (hole.mask.empty()) break;
            auto graph = readAsset(job.resources.get(), "model/repair.param", kRepairGraph);
            graph.push_back(0);
            const auto weights = readAsset(job.resources.get(), "model/repair.bin", kRepairWeights);
            restoreHidden(job.input, hole, job.depth, reinterpret_cast<const char*>(graph.data()),
                          weights.data(), weights.size());
            break;
        }
        case Task::Layers:
            split(job.input, job.depth, [&](Plane&& p) {
                job.layers.push_back({p.left, p.top, p.width, p.height, p.shift, makeMap(p.pixels, p.width, p.height),
                                      std::move(p.mesh)});
            }, job.pose.power > 1);
            break;
        case Task::Background: {
            auto plate = background(job.input, job.depth);
            job.still = makeMap(plate.rgba, w, h);
            break;
        }
        case Task::Still: {
            Image frame{w, h, {}};
            if (job.pose.power <= 0) {
                frame.rgba = std::move(job.input.rgba);
            } else {
                // Composite as planes arrive instead of retaining another full-resolution layer stack.
                std::vector<Plane> single;
                split(job.input, job.depth, [&](Plane&& p) {
                    single.emplace_back(std::move(p));
                    composite(single, w, h, job.pose, frame.rgba);
                    single.clear();
                }, job.pose.power > 1);
            }
            if (job.crop.width != w || job.crop.height != h) {
                frame = crop(frame, job.crop);
            }
            job.still = makeMap(frame.rgba, frame.width, frame.height);
            break;
        }
        case Task::Movie:
            encodeMovie(job.fd, job.input, job.depth, job.pose.power, [](int n) {
                percent.store(n);
                return !cancel.load();
            });
            break;
    }
}

void execute(napi_env, void* opaque)
{
    auto& job = *static_cast<Job*>(opaque);
    try {
        run(job);
    } catch (const std::exception& e) {
        job.error = e.what();
    } catch (...) {
        job.error = "PROCESS_ERROR";
    }
    std::vector<uint8_t>().swap(job.input.rgba);
}

napi_value number(napi_env env, double value)
{
    napi_value result = nullptr;
    check(napi_create_double(env, value, &result) == napi_ok, "NUMBER");
    return result;
}

napi_value toJsMap(napi_env env, OH_PixelmapNative* map)
{
    napi_value result = nullptr;
    check(OH_PixelmapNative_ConvertPixelmapNativeToNapi(env, map, &result) == IMAGE_SUCCESS && result, "MAP_WRAP");
    return result;
}

napi_value resultOf(napi_env env, Job& job)
{
    napi_value result = nullptr;
    switch (job.task) {
        case Task::Style:
            check(napi_create_double(env, job.probability, &result) == napi_ok, "STYLE_RESULT");
            break;
        case Task::Probe:
            check(napi_create_string_utf8(env, job.description.c_str(), job.description.size(), &result) == napi_ok,
                  "PROBE_RESULT");
            break;
        case Task::Estimate:
        case Task::EstimateBase:
        case Task::Repair: {
            void* data = nullptr;
            check(napi_create_arraybuffer(env, job.depth.size(), &data, &result) == napi_ok, "DEPTH_BUFFER");
            std::memcpy(data, job.depth.data(), job.depth.size());
            break;
        }
        case Task::Layers:
            check(napi_create_array_with_length(env, job.layers.size(), &result) == napi_ok, "LAYER_ARRAY");
            for (size_t i = 0; i < job.layers.size(); ++i) {
                const auto& layer = job.layers[i];
                napi_value item = nullptr;
                check(napi_create_object(env, &item) == napi_ok, "LAYER_ITEM");
                auto set = [&](const char* name, napi_value val) {
                    check(napi_set_named_property(env, item, name, val) == napi_ok, "LAYER_PROPERTY");
                };
                set("left", number(env, layer.left));
                set("top", number(env, layer.top));
                set("width", number(env, layer.width));
                set("height", number(env, layer.height));
                set("shift", number(env, layer.shift));
                if (!layer.mesh.empty()) {
                    void* raw = nullptr;
                    napi_value grid = nullptr;
                    const size_t bytes = layer.mesh.size() * sizeof(float);
                    check(napi_create_arraybuffer(env, bytes, &raw, &grid) == napi_ok, "MESH_BUFFER");
                    std::memcpy(raw, layer.mesh.data(), bytes);
                    set("mesh", grid);
                }
                set("map", toJsMap(env, layer.map.get()));
                check(napi_set_element(env, result, i, item) == napi_ok, "LAYER_STORE");
            }
            break;
        case Task::Erase:
        case Task::Enhance:
        case Task::Background:
        case Task::Still:
            result = toJsMap(env, job.still.get());
            break;
        case Task::Movie:
            napi_get_undefined(env, &result);
            break;
    }
    return result;
}

void complete(napi_env env, napi_status status, void* opaque)
{
    std::unique_ptr<Job> job(static_cast<Job*>(opaque));
    if (!env) return;
    if (job->pixelOwner) napi_delete_reference(env, job->pixelOwner);
    if (status != napi_ok) job->error = "CANCELLED";
    if (job->error.empty()) {
        try {
            napi_resolve_deferred(env, job->deferred, resultOf(env, *job));
        } catch (const std::exception& e) {
            job->error = e.what();
        }
    }
    if (!job->error.empty()) {
        napi_value message = nullptr, error = nullptr;
        napi_create_string_utf8(env, job->error.c_str(), NAPI_AUTO_LENGTH, &message);
        napi_create_error(env, nullptr, message, &error);
        napi_reject_deferred(env, job->deferred, error);
    }
    napi_delete_async_work(env, job->work);
}

double numeric(napi_env env, napi_value value)
{
    double n = 0;
    check(napi_get_value_double(env, value, &n) == napi_ok && std::isfinite(n) && std::abs(n) < 1e9, "NUMBER_INPUT");
    return n;
}

std::vector<uint8_t> bytes(napi_env env, napi_value value, size_t expected, size_t alternative = 0)
{
    void* raw = nullptr;
    size_t length = 0;
    check(napi_get_arraybuffer_info(env, value, &raw, &length) == napi_ok && raw &&
          (length == expected || (alternative && length == alternative)), "BUFFER_SIZE");
    const auto* p = static_cast<const uint8_t*>(raw);
    return std::vector<uint8_t>(p, p + length);
}

napi_value enqueue(napi_env env, std::unique_ptr<Job> job, napi_value pixels = nullptr)
{
    napi_value promise = nullptr, name = nullptr;
    check(napi_create_string_utf8(env, "SpatialPhotos", NAPI_AUTO_LENGTH, &name) == napi_ok &&
          napi_create_promise(env, &job->deferred, &promise) == napi_ok &&
          napi_create_async_work(env, nullptr, name, execute, complete, job.get(), &job->work) == napi_ok, "WORK");
    if (pixels && napi_create_reference(env, pixels, 1, &job->pixelOwner) != napi_ok) {
        napi_delete_async_work(env, job->work);
        throw std::runtime_error("PIXEL_OWNER");
    }
    if (napi_queue_async_work(env, job->work) != napi_ok) {
        if (job->pixelOwner) napi_delete_reference(env, job->pixelOwner);
        napi_delete_async_work(env, job->work);
        throw std::runtime_error("QUEUE");
    }
    job.release();
    return promise;
}

template<Task Kind, size_t Count>
napi_value schedule(napi_env env, napi_callback_info info)
{
    try {
        napi_value args[Count]{};
        size_t argc = Count;
        check(napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) == napi_ok && argc == Count, "ARGUMENTS");
        auto job = std::make_unique<Job>(Kind);
        auto arg = [&](size_t index) { return numeric(env, args[index]); };
        const int w = int(arg(1)), h = int(arg(2));
        constexpr bool fullSize = Kind == Task::Enhance || Kind == Task::Erase;
        constexpr int limit = fullSize ? kBitmapEdge : kMaxEdge;
        constexpr int area = fullSize ? kBitmapArea : kMaxPixels;
        check(w >= 2 && h >= 2 && w <= limit && h <= limit && w * h <= area, "DIMENSIONS");
        if constexpr (Kind == Task::Enhance) {
            job->scale = int(arg(3));
            check(job->scale == 2 || job->scale == 4, "SR_SCALE");
            check(napi_get_value_bool(env, args[4], &job->limited) == napi_ok, "SR_LIMIT");
            superSize(w, h, job->scale, job->limited);
            enhanced.store(0);
        }
        void* raw = nullptr;
        size_t length = 0;
        check(napi_get_arraybuffer_info(env, args[0], &raw, &length) == napi_ok && raw &&
              length == size_t(w) * h * 4, "BUFFER_SIZE");
        job->input.width = w;
        job->input.height = h;
        job->bgra = static_cast<const uint8_t*>(raw);
        if constexpr (fullSize || Kind == Task::Style || Kind == Task::Estimate || Kind == Task::EstimateBase || Kind == Task::Repair) {
            job->resources.reset(OH_ResourceManager_InitNativeResourceManager(env, args[Count - 1]));
            check(job->resources != nullptr, "MODEL_RESOURCES");
        }
        if constexpr (Kind == Task::EstimateBase) depthStep.store(0);
        if constexpr (Kind == Task::Erase) {
            check(napi_get_arraybuffer_info(env, args[3], &raw, &length) == napi_ok && raw && length &&
                  length % (sizeof(float) * 5) == 0 && length <= kMaxBrushFloats * sizeof(float), "MASK_SIZE");
            job->strokes.resize(length / sizeof(float));
            std::memcpy(job->strokes.data(), raw, length);
        } else if constexpr (Kind != Task::Style && Kind != Task::Estimate && Kind != Task::EstimateBase && Kind != Task::Enhance) {
            job->depth = bytes(env, args[3], kDepthBytes, kRepairBytes);
            check(validDepth(job->depth), "DEPTH_SIZE");
        }
        if constexpr (Kind == Task::Layers) job->pose.power = float(arg(4));
        if constexpr (Kind == Task::Still) {
            job->pose = {float(arg(4)), float(arg(5)), float(arg(6))};
            job->crop = {int(arg(7)), int(arg(8)), float(arg(9)), float(arg(10))};
        }
        if constexpr (Kind == Task::Movie) {
            job->pose.power = float(arg(4));
            job->fd = dup(int(arg(5)));
            check(job->fd >= 0, "MOVIE_FILE");
            cancel.store(false);
            percent.store(0);
        }
        return enqueue(env, std::move(job), args[0]);
    } catch (const std::exception& e) {
        napi_throw_error(env, nullptr, e.what());
        return nullptr;
    }
}

napi_value modelProgress(napi_env env, napi_callback_info)
{
    napi_value value = nullptr;
    napi_create_int32(env, depthStep.load(), &value);
    return value;
}

napi_value enhanceProgress(napi_env env, napi_callback_info)
{
    napi_value value = nullptr;
    napi_create_int32(env, enhanced.load(), &value);
    return value;
}

napi_value pauseImport(napi_env env, napi_callback_info info)
{
    napi_value arg = nullptr, value = nullptr;
    size_t count = 1;
    bool requested = false;
    if (napi_get_cb_info(env, info, &count, &arg, nullptr, nullptr) == napi_ok && count == 1 &&
        napi_get_value_bool(env, arg, &requested) == napi_ok) {
        std::lock_guard<std::mutex> guard(pauseMutex);
        paused = requested;
        if (!paused) resume.notify_all();
    }
    napi_get_undefined(env, &value);
    return value;
}

napi_value cancelImport(napi_env env, napi_callback_info)
{
    {
        std::lock_guard<std::mutex> guard(pauseMutex);
        generation.fetch_add(1);
        paused = false;
    }
    resume.notify_all();
    napi_value value = nullptr;
    napi_get_undefined(env, &value);
    return value;
}

napi_value progress(napi_env env, napi_callback_info)
{
    napi_value value = nullptr;
    napi_create_int32(env, percent.load(), &value);
    return value;
}

napi_value cancelExport(napi_env env, napi_callback_info)
{
    cancel.store(true);
    napi_value value = nullptr;
    napi_get_undefined(env, &value);
    return value;
}

napi_value capabilities(napi_env env, napi_callback_info)
{
    try {
        return enqueue(env, std::make_unique<Job>(Task::Probe));
    } catch (const std::exception& e) {
        napi_throw_error(env, nullptr, e.what());
        return nullptr;
    }
}

napi_value setBackend(napi_env env, napi_callback_info info)
{
    napi_value arg = nullptr, result = nullptr;
    size_t n = 1;
    int mode = -1;
    if (napi_get_cb_info(env, info, &n, &arg, nullptr, nullptr) != napi_ok || n != 1 ||
        napi_get_value_int32(env, arg, &mode) != napi_ok || mode < 0 || mode > 3) {
        napi_throw_range_error(env, nullptr, "BACKEND_MODE");
        return nullptr;
    }
    requestedBackend.store(static_cast<BackendMode>(mode));
    napi_get_undefined(env, &result);
    return result;
}

napi_value lastInference(napi_env env, napi_callback_info)
{
    const std::string label = lastBackends();
    napi_value result = nullptr;
    napi_create_string_utf8(env, label.c_str(), label.size(), &result);
    return result;
}

napi_value init(napi_env env, napi_value exports)
{
    const napi_property_descriptor props[] = {
        {"setBackend", nullptr, setBackend, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"lastInference", nullptr, lastInference, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"capabilities", nullptr, capabilities, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"classify", nullptr, schedule<Task::Style, 4>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"erase", nullptr, schedule<Task::Erase, 5>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"enhance", nullptr, schedule<Task::Enhance, 6>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"enhanceProgress", nullptr, enhanceProgress, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"pauseImport", nullptr, pauseImport, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"estimate", nullptr, schedule<Task::Estimate, 4>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"estimateBase", nullptr, schedule<Task::EstimateBase, 4>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"modelProgress", nullptr, modelProgress, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"cancelImport", nullptr, cancelImport, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"repair", nullptr, schedule<Task::Repair, 5>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"layers", nullptr, schedule<Task::Layers, 5>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"background", nullptr, schedule<Task::Background, 4>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"still", nullptr, schedule<Task::Still, 11>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"movie", nullptr, schedule<Task::Movie, 6>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"movieProgress", nullptr, progress, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"cancelMovie", nullptr, cancelExport, nullptr, nullptr, nullptr, napi_default, nullptr}
    };
    napi_define_properties(env, exports, sizeof(props) / sizeof(*props), props);
    return exports;
}

napi_module module = {1, 0, nullptr, init, "spatial", nullptr, {nullptr}};
}  // namespace

extern "C" __attribute__((constructor)) void RegisterSpatialModule()
{
    napi_module_register(&module);
}
