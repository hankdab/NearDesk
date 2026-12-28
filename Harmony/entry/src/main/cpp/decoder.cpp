#include <napi/native_api.h>
#include <multimedia/player_framework/native_avcodec_videodecoder.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avformat.h>
#include <multimedia/player_framework/native_avbuffer.h>
#include <native_window/external_window.h>
#include <charconv>
#include <cstring>
#include <deque>

namespace {
// The foreground page owns one surface. Synchronous mode only, no blocking
// waits or callbacks into a disposed Ark runtime. All calls are on its UI thread.
class Video final {
    OH_AVCodec *codec = nullptr;
    OHNativeWindow *window = nullptr;
    int width = 0, height = 0, rate = 0;
    int64_t serial = 0;
    bool started = false;
    struct Frame { int64_t pts; uint32_t sequence; };
    std::deque<Frame> pending;

    bool matchesFormat() const {
        OH_AVFormat *out = OH_VideoDecoder_GetOutputDescription(codec);
        if (!out) return false;
        int32_t w = 0, h = 0;
        if (!OH_AVFormat_GetIntValue(out, OH_MD_KEY_VIDEO_PIC_WIDTH, &w))
            OH_AVFormat_GetIntValue(out, OH_MD_KEY_WIDTH, &w);
        if (!OH_AVFormat_GetIntValue(out, OH_MD_KEY_VIDEO_PIC_HEIGHT, &h))
            OH_AVFormat_GetIntValue(out, OH_MD_KEY_HEIGHT, &h);
        OH_AVFormat_Destroy(out);
        return w == width && h == height;
    }
public:
    ~Video() { stop(); }
    void stop() {
        if (codec) {
            if (started) OH_VideoDecoder_Stop(codec);
            OH_VideoDecoder_Destroy(codec);
            codec = nullptr;
        }
        started = false;
        if (window) OH_NativeWindow_DestroyNativeWindow(window);
        window = nullptr;
        pending.clear();
        serial = 0;
    }
    bool start(uint64_t id, int w, int h, int fps) {
        stop();
        if (!id || w < 128 || h < 128 || w > 1920 || h > 1920 || (w | h) & 1 ||
            w * h > 1920 * 1200 || (fps != 30 && fps != 60)) return false;
        width = w; height = h; rate = fps;
        if (OH_NativeWindow_CreateNativeWindowFromSurfaceId(id, &window) != 0 || !window) return false;
        codec = OH_VideoDecoder_CreateByMime("video/avc");
        if (!codec) return false;
        OH_AVFormat *format = OH_AVFormat_CreateVideoFormat("video/avc", w, h);
        if (!format) return false;
        OH_AVFormat_SetIntValue(format, OH_MD_KEY_ENABLE_SYNC_MODE, 1);
        OH_AVFormat_SetIntValue(format, OH_MD_KEY_VIDEO_ENABLE_LOW_LATENCY, 1);
        OH_AVFormat_SetDoubleValue(format, OH_MD_KEY_FRAME_RATE, static_cast<double>(fps));
        const auto result = OH_VideoDecoder_Configure(codec, format);
        OH_AVFormat_Destroy(format);
        started = result == AV_ERR_OK && OH_VideoDecoder_SetSurface(codec, window) == AV_ERR_OK &&
                  OH_VideoDecoder_Prepare(codec) == AV_ERR_OK && OH_VideoDecoder_Start(codec) == AV_ERR_OK;
        return started;
    }
    int push(const void *bytes, size_t count, uint32_t sequence, bool config, bool key) {
        if (!started || !bytes || count < 5 || count > 4 * 1024 * 1024 || pending.size() >= 4) return -1;
        uint32_t index = 0;
        const auto result = OH_VideoDecoder_QueryInputBuffer(codec, &index, 0);
        if (result == AV_ERR_TRY_AGAIN_LATER) return 0;
        if (result != AV_ERR_OK) return -1;
        auto *buffer = OH_VideoDecoder_GetInputBuffer(codec, index);
        if (!buffer || OH_AVBuffer_GetCapacity(buffer) < static_cast<int32_t>(count)) return -1;
        auto *dest = OH_AVBuffer_GetAddr(buffer);
        if (!dest) return -1;
        std::memcpy(dest, bytes, count);
        OH_AVCodecBufferAttr attr{};
        attr.size = static_cast<int32_t>(count);
        attr.pts = config ? 0 : (++serial * 1000000 / rate);
        attr.flags = config ? AVCODEC_BUFFER_FLAGS_CODEC_DATA :
                     (key ? AVCODEC_BUFFER_FLAGS_SYNC_FRAME : AVCODEC_BUFFER_FLAGS_NONE);
        if (OH_AVBuffer_SetBufferAttr(buffer, &attr) != AV_ERR_OK ||
            OH_VideoDecoder_PushInputBuffer(codec, index) != AV_ERR_OK) return -1;
        if (!config) pending.push_back({attr.pts, sequence});
        return 1;
    }
    int64_t poll() {
        if (!started) return -2;
        uint32_t index = 0;
        const auto result = OH_VideoDecoder_QueryOutputBuffer(codec, &index, 0);
        if (result == AV_ERR_TRY_AGAIN_LATER) return -1;
        if (result == AV_ERR_STREAM_CHANGED) return matchesFormat() ? -1 : -2;
        if (result != AV_ERR_OK) return -2;
        auto *buffer = OH_VideoDecoder_GetOutputBuffer(codec, index);
        OH_AVCodecBufferAttr attr{};
        if (!buffer || OH_AVBuffer_GetBufferAttr(buffer, &attr) != AV_ERR_OK ||
            (attr.flags & (AVCODEC_BUFFER_FLAGS_EOS | AVCODEC_BUFFER_FLAGS_DISCARD |
                           AVCODEC_BUFFER_FLAGS_CODEC_DATA | AVCODEC_BUFFER_FLAGS_INCOMPLETE_FRAME)) ||
            pending.empty() || pending.front().pts != attr.pts ||
            OH_VideoDecoder_RenderOutputBuffer(codec, index) != AV_ERR_OK) return -2;
        auto sequence = pending.front().sequence;
        pending.pop_front();
        return sequence;
    }
};
thread_local Video video;

napi_value Start(napi_env env, napi_callback_info info) {
    size_t n = 4, length = 0;
    napi_value args[4], value;
    char surface[32]{};
    int32_t w = 0, h = 0, rate = 0;
    uint64_t id = 0;
    bool ok = napi_get_cb_info(env, info, &n, args, nullptr, nullptr) == napi_ok && n == 4 &&
        napi_get_value_string_utf8(env, args[0], surface, sizeof(surface), &length) == napi_ok &&
        length > 0 && length <= 20 &&
        napi_get_value_int32(env, args[1], &w) == napi_ok &&
        napi_get_value_int32(env, args[2], &h) == napi_ok &&
        napi_get_value_int32(env, args[3], &rate) == napi_ok;
    if (ok) {
        const auto parsed = std::from_chars(surface, surface + length, id);
        ok = parsed.ec == std::errc{} && parsed.ptr == surface + length && video.start(id, w, h, rate);
    }
    if (!ok) video.stop();
    napi_get_boolean(env, ok, &value);
    return value;
}
napi_value Push(napi_env env, napi_callback_info info) {
    size_t n = 4, length = 0;
    napi_value args[4], value;
    void *bytes = nullptr;
    uint32_t sequence = 0;
    bool config = false, key = false;
    int status = -1;
    if (napi_get_cb_info(env, info, &n, args, nullptr, nullptr) == napi_ok && n == 4 &&
        napi_get_arraybuffer_info(env, args[0], &bytes, &length) == napi_ok &&
        napi_get_value_uint32(env, args[1], &sequence) == napi_ok &&
        napi_get_value_bool(env, args[2], &config) == napi_ok &&
        napi_get_value_bool(env, args[3], &key) == napi_ok) {
        status = video.push(bytes, length, sequence, config, key);
    }
    napi_create_int32(env, status, &value);
    return value;
}
napi_value Poll(napi_env env, napi_callback_info) {
    napi_value value;
    napi_create_int64(env, video.poll(), &value);
    return value;
}
napi_value Stop(napi_env env, napi_callback_info) {
    video.stop();
    napi_value value;
    napi_get_undefined(env, &value);
    return value;
}
napi_value Register(napi_env env, napi_value exports) {
    napi_property_descriptor functions[] = {
        {"start", nullptr, Start, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"push", nullptr, Push, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"poll", nullptr, Poll, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"stop", nullptr, Stop, nullptr, nullptr, nullptr, napi_default, nullptr}
    };
    napi_define_properties(env, exports, sizeof(functions) / sizeof(functions[0]), functions);
    return exports;
}
napi_module videoModule = {1, 0, nullptr, Register, "neardesk", nullptr, {nullptr}};
}
extern "C" __attribute__((constructor)) void RegisterNearDesk() {
    napi_module_register(&videoModule);
}
