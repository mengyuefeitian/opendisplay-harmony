#include <napi/native_api.h>

#include <cstdint>
#include <string>
#include <vector>

#include "hevc_decoder.h"

namespace {

void SetInt32(napi_env env, napi_value object, const char *key, int32_t value) {
  napi_value child;
  napi_create_int32(env, value, &child);
  napi_set_named_property(env, object, key, child);
}

void SetInt64(napi_env env, napi_value object, const char *key, int64_t value) {
  napi_value child;
  napi_create_int64(env, value, &child);
  napi_set_named_property(env, object, key, child);
}

void SetDouble(napi_env env, napi_value object, const char *key, double value) {
  napi_value child;
  napi_create_double(env, value, &child);
  napi_set_named_property(env, object, key, child);
}

void SetString(napi_env env, napi_value object, const char *key,
               const std::string &value) {
  napi_value child;
  napi_create_string_utf8(env, value.c_str(), NAPI_AUTO_LENGTH, &child);
  napi_set_named_property(env, object, key, child);
}

napi_value ProbeHevcSupport(napi_env env, napi_callback_info info) {
  napi_value result;
  napi_get_boolean(env, HevcProbeDecoder::Instance().probeHevcSupport(),
                   &result);
  return result;
}

napi_value InitDecoder(napi_env env, napi_callback_info info) {
  size_t argc = 3;
  napi_value args[3] = {nullptr, nullptr, nullptr};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  if (argc < 3) {
    napi_value out;
    napi_create_int32(env, -100, &out);
    return out;
  }

  size_t len = 0;
  napi_get_value_string_utf8(env, args[0], nullptr, 0, &len);
  std::vector<char> buffer(len + 1, 0);
  napi_get_value_string_utf8(env, args[0], buffer.data(), len + 1, &len);

  int32_t width = 0;
  int32_t height = 0;
  napi_get_value_int32(env, args[1], &width);
  napi_get_value_int32(env, args[2], &height);

  int32_t rc = HevcProbeDecoder::Instance().init(
      std::string(buffer.data(), len), width, height);
  napi_value out;
  napi_create_int32(env, rc, &out);
  return out;
}

napi_value LoadStream(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value args[1] = {nullptr};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  if (argc < 1) {
    napi_value out;
    napi_create_int32(env, -100, &out);
    return out;
  }

  void *data = nullptr;
  size_t length = 0;
  napi_get_typedarray_info(env, args[0], nullptr, &length, &data, nullptr,
                           nullptr);
  int32_t frames = HevcProbeDecoder::Instance().loadStream(
      static_cast<const uint8_t *>(data), length);
  napi_value out;
  napi_create_int32(env, frames, &out);
  return out;
}

napi_value PushFrame(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value args[1] = {nullptr};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  if (argc < 1) {
    napi_value out;
    napi_create_int32(env, -100, &out);
    return out;
  }

  void *data = nullptr;
  size_t length = 0;
  napi_get_typedarray_info(env, args[0], nullptr, &length, &data, nullptr,
                           nullptr);
  int32_t queued = HevcProbeDecoder::Instance().pushFrame(
      static_cast<const uint8_t *>(data), length);
  napi_value out;
  napi_create_int32(env, queued, &out);
  return out;
}

napi_value StartDecoder(napi_env env, napi_callback_info info) {
  int32_t rc = HevcProbeDecoder::Instance().start();
  napi_value out;
  napi_create_int32(env, rc, &out);
  return out;
}

napi_value StopDecoder(napi_env env, napi_callback_info info) {
  int32_t rc = HevcProbeDecoder::Instance().stop();
  napi_value out;
  napi_create_int32(env, rc, &out);
  return out;
}

napi_value ResetDecoder(napi_env env, napi_callback_info info) {
  HevcProbeDecoder::Instance().reset();
  napi_value out;
  napi_get_undefined(env, &out);
  return out;
}

napi_value GetStats(napi_env env, napi_callback_info info) {
  DecodeProbeStats s = HevcProbeDecoder::Instance().stats();
  napi_value out;
  napi_create_object(env, &out);
  SetInt32(env, out, "width", s.width);
  SetInt32(env, out, "height", s.height);
  SetInt64(env, out, "framesPushed", s.framesPushed);
  SetInt64(env, out, "framesRendered", s.framesRendered);
  SetInt64(env, out, "decodeErrors", s.decodeErrors);
  SetDouble(env, out, "avgMs", s.avgMs);
  SetDouble(env, out, "minMs", s.minMs);
  SetDouble(env, out, "p95Ms", s.p95Ms);
  SetDouble(env, out, "maxMs", s.maxMs);
  SetDouble(env, out, "avgCallbackMs", s.avgCallbackMs);
  SetDouble(env, out, "maxCallbackMs", s.maxCallbackMs);
  SetDouble(env, out, "avgFeedLagMs", s.avgFeedLagMs);
  SetDouble(env, out, "avgRenderMs", s.avgRenderMs);
  SetString(env, out, "state", s.state);
  SetString(env, out, "codecName", s.codecName);
  return out;
}

napi_value ModuleInit(napi_env env, napi_value exports) {
  napi_property_descriptor descriptors[] = {
      {"probeHevcSupport", nullptr, ProbeHevcSupport, nullptr, nullptr, nullptr,
       napi_default, nullptr},
      {"init", nullptr, InitDecoder, nullptr, nullptr, nullptr, napi_default,
       nullptr},
      {"loadStream", nullptr, LoadStream, nullptr, nullptr, nullptr,
       napi_default, nullptr},
      {"pushFrame", nullptr, PushFrame, nullptr, nullptr, nullptr,
       napi_default, nullptr},
      {"start", nullptr, StartDecoder, nullptr, nullptr, nullptr, napi_default,
       nullptr},
      {"stop", nullptr, StopDecoder, nullptr, nullptr, nullptr, napi_default,
       nullptr},
      {"reset", nullptr, ResetDecoder, nullptr, nullptr, nullptr, napi_default,
       nullptr},
      {"getStats", nullptr, GetStats, nullptr, nullptr, nullptr, napi_default,
       nullptr},
  };
  napi_define_properties(env, exports,
                         sizeof(descriptors) / sizeof(descriptors[0]),
                         descriptors);
  return exports;
}

}  // namespace

static napi_module nativeModule = {
    1,                    // nm_version
    0,                    // nm_flags
    nullptr,              // nm_filename
    ModuleInit,           // nm_register_func
    "opendisplay_native", // nm_modname
    nullptr,              // nm_priv
    {nullptr, nullptr, nullptr, nullptr}};

extern "C" __attribute__((constructor)) void RegisterOpenDisplayNativeModule() {
  napi_module_register(&nativeModule);
}
