#ifndef OPENDISPLAY_HEVC_DECODER_H
#define OPENDISPLAY_HEVC_DECODER_H

#include <cstddef>
#include <cstdint>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avcapability.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avcodec_videodecoder.h>
#include <multimedia/player_framework/native_avformat.h>
#include <native_window/external_window.h>

struct DecodeProbeStats {
  int32_t width = 0;
  int32_t height = 0;
  int64_t framesPushed = 0;
  int64_t framesRendered = 0;
  int64_t decodeErrors = 0;
  double avgMs = 0.0;
  double minMs = 0.0;
  double p95Ms = 0.0;
  double maxMs = 0.0;
  /** How long the codec's IPC callback was blocked (should approach 0). */
  double avgCallbackMs = 0.0;
  double maxCallbackMs = 0.0;
  /** Wire-frame arrival -> PushInputBuffer, i.e. our own feed latency. */
  double avgFeedLagMs = 0.0;
  /** RenderOutputBuffer call cost. */
  double avgRenderMs = 0.0;
  std::string state = "idle";
  std::string codecName;
};

class HevcProbeDecoder {
 public:
  static HevcProbeDecoder &Instance();

  // Query whether the device exposes an HEVC software/hardware decoder entry.
  bool probeHevcSupport();

  // surfaceId comes from XComponentController.getXComponentSurfaceId() as a
  // decimal string. The NDK entry takes uint64_t.
  int32_t init(const std::string &surfaceId, int32_t width, int32_t height);
  int32_t loadStream(const uint8_t *data, size_t size);
  // Stage-1 live path: enqueue one Annex B access unit received over TCP.
  int32_t pushFrame(const uint8_t *data, size_t size);
  int32_t start();
  int32_t stop();
  void reset();
  DecodeProbeStats stats() const;

 private:
  HevcProbeDecoder() = default;
  ~HevcProbeDecoder() = default;
  HevcProbeDecoder(const HevcProbeDecoder &) = delete;
  HevcProbeDecoder &operator=(const HevcProbeDecoder &) = delete;

  struct PendingFrame {
    std::vector<uint8_t> bytes;
    int64_t pts = 0;
    bool sync = false;
    /** steady_clock us at network arrival, for feed-lag telemetry. */
    int64_t arrivedAtUs = 0;
  };

  /**
   * An input buffer handed to us by OnNeedInput while no frame was ready.
   * We keep it (MediaCodec/AVCodec semantics: the buffer belongs to the
   * client until PushInputBuffer) instead of parking the codec service's
   * IPC callback thread in a condition_variable wait.
   */
  struct FreeInput {
    uint32_t index = 0;
    OH_AVBuffer *buffer = nullptr;
  };

  /** Requires mutex_ held. Fills and pushes one queued frame, if any. */
  bool PushOne(OH_AVCodec *codec, uint32_t index, OH_AVBuffer *buffer);
  void RecordCallbackCost(int64_t beginUs);

  static void OnError(OH_AVCodec *codec, int32_t code, void *userData);
  static void OnStreamChanged(OH_AVCodec *codec, OH_AVFormat *format, void *userData);
  static void OnNeedInput(OH_AVCodec *codec, uint32_t index, OH_AVBuffer *buffer, void *userData);
  static void OnNewOutput(OH_AVCodec *codec, uint32_t index, OH_AVBuffer *buffer, void *userData);

  static bool ContainsIdr(const uint8_t *data, size_t size);

  OH_AVCodec *codec_ = nullptr;
  OHNativeWindow *window_ = nullptr;
  /**
   * Recursive on purpose: PushOne() calls PushInputBuffer() while holding
   * this lock, and the codec may synchronously re-enter OnNeedInput /
   * OnNewOutput on the same thread. All codec API calls and reset() stay
   * under this lock, so a teardown cannot race a pending push.
   */
  mutable std::recursive_mutex mutex_;
  std::vector<PendingFrame> pending_;
  std::vector<FreeInput> freeInputs_;
  std::unordered_map<int64_t, int64_t> sentAtUs_;
  std::vector<double> latencyMs_;
  DecodeProbeStats stats_;
  int64_t callbackCount_ = 0;
  double callbackSumMs_ = 0.0;
  double callbackMaxMs_ = 0.0;
  int64_t feedCount_ = 0;
  double feedSumMs_ = 0.0;
  int64_t renderCount_ = 0;
  double renderSumMs_ = 0.0;
  int64_t nextFrameAtUs_ = 0;
  int64_t nextPts_ = 0;
  bool paced_ = true;
  bool running_ = false;
};

#endif  // OPENDISPLAY_HEVC_DECODER_H
