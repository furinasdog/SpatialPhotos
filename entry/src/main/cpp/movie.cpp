#include "scene.h"

#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avcodec_videoencoder.h>
#include <multimedia/player_framework/native_avmuxer.h>
#include <algorithm>
#include <chrono>
#include <condition_variable>
#include <cstring>
#include <deque>
#include <memory>
#include <mutex>
#include <stdexcept>

namespace spatial {
namespace {

constexpr int kFps = 24;
constexpr int kFrameCount = 4 * kFps;
using Format = std::unique_ptr<OH_AVFormat, decltype(&OH_AVFormat_Destroy)>;

void require(bool ok, const char* message)
{
    if (!ok) throw std::runtime_error(message);
}

struct Buffer {
    uint32_t index;
    OH_AVBuffer* handle;
    bool output;
};

// Keep the encoder callbacks short. A single worker owns muxing and always drains
// output before filling another input, so neither the UI nor a codec thread blocks.
class Events {
public:
    static void failed(OH_AVCodec*, int32_t, void* opaque)
    {
        auto& q = *static_cast<Events*>(opaque);
        std::lock_guard<std::mutex> lock(q.mutex_);
        q.failed_ = true;
        q.ready_.notify_one();
    }

    static void changed(OH_AVCodec*, OH_AVFormat*, void*) {}

    static void input(OH_AVCodec*, uint32_t index, OH_AVBuffer* handle, void* opaque)
    {
        static_cast<Events*>(opaque)->push({index, handle, false});
    }

    static void output(OH_AVCodec*, uint32_t index, OH_AVBuffer* handle, void* opaque)
    {
        static_cast<Events*>(opaque)->push({index, handle, true});
    }

    Buffer pop()
    {
        std::unique_lock<std::mutex> lock(mutex_);
        const bool ready = ready_.wait_for(lock, std::chrono::seconds(8), [this]() {
            return failed_ || !outputs_.empty() || !inputs_.empty();
        });
        require(ready && !failed_, "VIDEO_CODEC_STALLED");
        auto& pending = outputs_.empty() ? inputs_ : outputs_;
        const auto result = pending.front();
        pending.pop_front();
        require(result.handle != nullptr, "VIDEO_INVALID_BUFFER");
        return result;
    }

private:
    void push(Buffer b)
    {
        std::lock_guard<std::mutex> lock(mutex_);
        auto& pending = b.output ? outputs_ : inputs_;
        if (pending.size() >= 64) failed_ = true;
        else pending.push_back(b);
        ready_.notify_one();
    }

    std::mutex mutex_;
    std::condition_variable ready_;
    std::deque<Buffer> inputs_, outputs_;
    bool failed_ = false;
};

struct Encoder {
    Events events;
    OH_AVCodec* codec = nullptr;
    OH_AVMuxer* mux = nullptr;
    int32_t track = -1;
    int32_t stride = 0, slice = 0;
    bool started = false, muxing = false;

    ~Encoder()
    {
        if (started) OH_VideoEncoder_Stop(codec);
        if (codec) OH_VideoEncoder_Destroy(codec);
        if (muxing) OH_AVMuxer_Stop(mux);
        if (mux) OH_AVMuxer_Destroy(mux);
    }

    void open(int fd, int w, int h)
    {
        codec = OH_VideoEncoder_CreateByMime(OH_AVCODEC_MIMETYPE_VIDEO_AVC);
        mux = OH_AVMuxer_Create(fd, AV_OUTPUT_FORMAT_MPEG_4);
        require(codec && mux, "VIDEO_UNAVAILABLE");
        OH_AVCodecCallback callbacks{Events::failed, Events::changed, Events::input, Events::output};
        require(OH_VideoEncoder_RegisterCallback(codec, callbacks, &events) == AV_ERR_OK, "VIDEO_CALLBACK");
        Format config(OH_AVFormat_CreateVideoFormat(OH_AVCODEC_MIMETYPE_VIDEO_AVC, w, h), OH_AVFormat_Destroy);
        require(config && OH_AVFormat_SetIntValue(config.get(), OH_MD_KEY_PIXEL_FORMAT, AV_PIXEL_FORMAT_NV12) &&
                OH_AVFormat_SetDoubleValue(config.get(), OH_MD_KEY_FRAME_RATE, kFps) &&
                OH_AVFormat_SetLongValue(config.get(), OH_MD_KEY_BITRATE, 6000000) &&
                OH_AVFormat_SetIntValue(config.get(), OH_MD_KEY_I_FRAME_INTERVAL, 2000), "VIDEO_FORMAT");
        // toNv12 uses limited-range BT.601. Preserve the matrix for HD players.
        OH_AVFormat_SetIntValue(config.get(), OH_MD_KEY_RANGE_FLAG, 0);
        OH_AVFormat_SetIntValue(config.get(), OH_MD_KEY_COLOR_PRIMARIES, COLOR_PRIMARY_BT601_525);
        OH_AVFormat_SetIntValue(config.get(), OH_MD_KEY_TRANSFER_CHARACTERISTICS, TRANSFER_CHARACTERISTIC_BT601);
        OH_AVFormat_SetIntValue(config.get(), OH_MD_KEY_MATRIX_COEFFICIENTS, MATRIX_COEFFICIENT_BT601_525);
        require(OH_VideoEncoder_Configure(codec, config.get()) == AV_ERR_OK &&
                OH_VideoEncoder_Prepare(codec) == AV_ERR_OK, "VIDEO_CONFIG");
        if (OH_AVMuxer_AddTrack(mux, &track, config.get()) != AV_ERR_OK) {
            // Older muxers reject color attributes even when the encoder can
            // write the correct VUI into the bitstream. Keep the track minimal.
            Format simple(OH_AVFormat_CreateVideoFormat(OH_AVCODEC_MIMETYPE_VIDEO_AVC, w, h), OH_AVFormat_Destroy);
            require(simple && OH_AVFormat_SetDoubleValue(simple.get(), OH_MD_KEY_FRAME_RATE, kFps) &&
                    OH_AVMuxer_AddTrack(mux, &track, simple.get()) == AV_ERR_OK, "VIDEO_TRACK");
        }
        require(track >= 0 && OH_AVMuxer_Start(mux) == AV_ERR_OK, "VIDEO_START_MUX");
        muxing = true;
        require(OH_VideoEncoder_Start(codec) == AV_ERR_OK, "VIDEO_START");
        started = true;
        Format desc(OH_VideoEncoder_GetInputDescription(codec), OH_AVFormat_Destroy);
        if (desc) {
            OH_AVFormat_GetIntValue(desc.get(), OH_MD_KEY_VIDEO_STRIDE, &stride);
            OH_AVFormat_GetIntValue(desc.get(), OH_MD_KEY_VIDEO_SLICE_HEIGHT, &slice);
        }
        if (stride < w) stride = w;
        if (slice < h) slice = h;
        require(stride <= 8192 && slice <= 8192, "VIDEO_STRIDE");
    }

    bool write(Buffer b)
    {
        OH_AVCodecBufferAttr attr{};
        bool ok = OH_AVBuffer_GetBufferAttr(b.handle, &attr) == AV_ERR_OK;
        // Some encoders return a duplicate keyframe at the EOS timestamp.
        // The loop is half-open [0,4s). Keep codec configuration packets.
        const bool config = (attr.flags & AVCODEC_BUFFER_FLAGS_CODEC_DATA) != 0;
        if (ok && attr.size > 0 && (config || attr.pts < kFrameCount * 1000000LL / kFps)) {
            ok = OH_AVMuxer_WriteSampleBuffer(mux, static_cast<uint32_t>(track), b.handle) == AV_ERR_OK;
        }
        require(OH_VideoEncoder_FreeOutputBuffer(codec, b.index) == AV_ERR_OK && ok, "VIDEO_WRITE");
        return (attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0;
    }
};

}  // namespace

void encodeMovie(int fd, const Image& input, const Depth& depth, float power, const Progress& progress)
{
    input.validate();
    const int w = input.width, h = input.height;
    require(fd >= 0 && w % 2 == 0 && h % 2 == 0 && w <= 1280 && h <= 1280, "VIDEO_DIMENSIONS");
    std::vector<Plane> layers;
    split(input, depth, [&](Plane&& p) { layers.push_back(std::move(p)); }, power > 1);
    std::vector<uint8_t> rgba;
    Encoder encoder;
    encoder.open(fd, w, h);
    int next = 0;
    bool eof = false;
    for (;;) {
        require(progress(std::min(99, next * 100 / kFrameCount)), "CANCELLED");
        const auto b = encoder.events.pop();
        if (b.output) {
            if (encoder.write(b)) break;
            continue;
        }
        if (eof) continue;
        OH_AVCodecBufferAttr attr{};
        attr.pts = next * 1000000LL / kFps;
        if (next == kFrameCount) {
            attr.flags = AVCODEC_BUFFER_FLAGS_EOS;
            eof = true;
        } else {
            composite(layers, w, h, orbit(next, kFrameCount, power), rgba);
            auto* data = OH_AVBuffer_GetAddr(b.handle);
            attr.size = encoder.stride * encoder.slice * 3 / 2;
            require(data && attr.size <= OH_AVBuffer_GetCapacity(b.handle), "VIDEO_CAPACITY");
            toNv12(rgba.data(), w, h, data, encoder.stride, encoder.slice);
            ++next;
        }
        require(OH_AVBuffer_SetBufferAttr(b.handle, &attr) == AV_ERR_OK &&
                OH_VideoEncoder_PushInputBuffer(encoder.codec, b.index) == AV_ERR_OK, "VIDEO_PUSH");
    }
    require(eof && next == kFrameCount, "VIDEO_INCOMPLETE");
    const auto result = OH_AVMuxer_Stop(encoder.mux);
    encoder.muxing = false;
    require(result == AV_ERR_OK, "VIDEO_TRAILER");
    progress(100);
}

}  // namespace spatial
