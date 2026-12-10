#include "hevc_decoder.h"

#include <algorithm>
#include <chrono>
#include <cstring>
#include <thread>

#include <hilog/log.h>

#undef LOG_DOMAIN
#define LOG_DOMAIN 0xD011
#undef LOG_TAG
#define LOG_TAG "ODHevcProbe"

namespace {

int64_t NowUs() {
  return std::chrono::duration_cast<std::chrono::microseconds>(
             std::chrono::steady_clock::now().time_since_epoch())
      .count();
}

}  // namespace

HevcProbeDecoder &HevcProbeDecoder::Instance() {
  static HevcProbeDecoder instance;
  return instance;
}

bool HevcProbeDecoder::probeHevcSupport() {
  OH_AVCapability *cap =
      OH_AVCodec_GetCapability(OH_AVCODEC_MIMETYPE_VIDEO_HEVC, false);
  if (cap == nullptr) {
    OH_LOG_ERROR(LOG_APP, "no HEVC decoder capability exposed");
    return false;
  }
  const char *name = OH_AVCapability_GetName(cap);
  stats_.codecName = name == nullptr ? "unknown" : std::string(name);
  OH_LOG_INFO(LOG_APP, "HEVC decoder: %{public}s", stats_.codecName.c_str());
  return true;
}

bool HevcProbeDecoder::ContainsIdr(const uint8_t *data, size_t size) {
  for (size_t i = 0; i + 5 <= size; ++i) {
    if (data[i] == 0 && data[i + 1] == 0 && data[i + 2] == 0 &&
        data[i + 3] == 1) {
      int nalType = (data[i + 4] >> 1) & 0x3F;
      if (nalType == 19 || nalType == 20 || nalType == 21) {
        return true;
      }
      i += 3;
    }
  }
  return false;
}

int32_t HevcProbeDecoder::loadStream(const uint8_t *data, size_t size) {
  std::lock_guard<std::recursive_mutex> lock(mutex_);
  pending_.clear();
  latencyMs_.clear();
  sentAtUs_.clear();
  nextPts_ = 0;
  paced_ = true;

  // Split Annex B bytes into access units, not into NALUs: one wire frame
  // carries VPS+SPS+PPS+IDR together and the decoder needs all of them.
  size_t frameStart = std::string::npos;
  bool currentHasVcl = false;

  auto flush = [&](size_t from, size_t to) {
    if (from == std::string::npos || to <= from) return;
    PendingFrame frame;
    frame.bytes.assign(data + from, data + to);
    frame.pts = nextPts_++;
    frame.sync = ContainsIdr(frame.bytes.data(), frame.bytes.size());
    frame.arrivedAtUs = NowUs();
    pending_.push_back(std::move(frame));
  };

  for (size_t i = 0; i + 5 <= size; ++i) {
    if (data[i] == 0 && data[i + 1] == 0 && data[i + 2] == 0 &&
        data[i + 3] == 1) {
      int nalType = (data[i + 4] >> 1) & 0x3F;
      bool vcl = nalType <= 31;
      if (vcl && currentHasVcl) {
        flush(frameStart, i);
        frameStart = i;
        currentHasVcl = false;
      }
      if (frameStart == std::string::npos) frameStart = i;
      if (vcl) currentHasVcl = true;
      i += 3;
    }
  }
  flush(frameStart, size);

  stats_.framesPushed = 0;
  stats_.framesRendered = 0;
  stats_.decodeErrors = 0;
  stats_.state = "loaded";
  OH_LOG_INFO(LOG_APP, "parsed %{public}zu access units", pending_.size());
  return static_cast<int32_t>(pending_.size());
}

int32_t HevcProbeDecoder::pushFrame(const uint8_t *data, size_t size) {
  if (data == nullptr || size == 0) return -1;
  // One lock for the whole operation: PushOne() calls into the codec, and
  // reset() destroys it under the same lock, so no use-after-free is possible.
  std::lock_guard<std::recursive_mutex> lock(mutex_);
  PendingFrame frame;
  frame.bytes.assign(data, data + size);
  frame.pts = nextPts_++;
  frame.sync = ContainsIdr(frame.bytes.data(), frame.bytes.size());
  frame.arrivedAtUs = NowUs();
  int64_t framePts = frame.pts;
  pending_.push_back(std::move(frame));
  // Live frames arrive already paced by the sender; never sleep in OnNeedInput.
  paced_ = false;
  if (stats_.state == "idle" || stats_.state == "prepared" ||
      stats_.state == "loaded") {
    stats_.state = running_ ? "live" : "live-buffered";
  }

  // An OnNeedInput that arrived while the queue was empty parked its buffer
  // in freeInputs_. Feed it now, from the network thread, instead of leaving
  // the codec's IPC callback blocked until the next capture.
  if (running_ && codec_ != nullptr && !freeInputs_.empty()) {
    FreeInput in = freeInputs_.front();
    freeInputs_.erase(freeInputs_.begin());
    PushOne(codec_, in.index, in.buffer);
  }
  int32_t queued = static_cast<int32_t>(pending_.size());
  static int logged = 0;
  if (logged++ < 3 || logged % 100 == 0) {
    OH_LOG_INFO(LOG_APP,
                "pushFrame %{public}zu bytes pts=%{public}lld queued=%{public}d free=%{public}zu",
                size, static_cast<long long>(framePts), queued,
                freeInputs_.size());
  }
  return queued;
}

bool HevcProbeDecoder::PushOne(OH_AVCodec *codec, uint32_t index,
                                OH_AVBuffer *buffer) {
  // mutex_ is held by the caller.
  if (codec == nullptr || buffer == nullptr || pending_.empty()) return false;
  PendingFrame frame = std::move(pending_.front());
  pending_.erase(pending_.begin());

  uint8_t *addr = OH_AVBuffer_GetAddr(buffer);
  if (addr != nullptr && frame.bytes.size() > 0) {
    std::memcpy(addr, frame.bytes.data(), frame.bytes.size());
  }
  OH_AVCodecBufferAttr attr{};
  attr.pts = frame.pts;
  attr.size = static_cast<int32_t>(frame.bytes.size());
  attr.flags = frame.sync ? AVCODEC_BUFFER_FLAGS_SYNC_FRAME
                          : AVCODEC_BUFFER_FLAGS_NONE;
  OH_AVBuffer_SetBufferAttr(buffer, &attr);

  const int64_t now = NowUs();
  if (frame.arrivedAtUs > 0) {
    feedCount_++;
    feedSumMs_ += static_cast<double>(now - frame.arrivedAtUs) / 1000.0;
  }
  sentAtUs_[frame.pts] = now;
  stats_.framesPushed++;
  OH_VideoDecoder_PushInputBuffer(codec, index);
  return true;
}

void HevcProbeDecoder::RecordCallbackCost(int64_t beginUs) {
  const double ms = static_cast<double>(NowUs() - beginUs) / 1000.0;
  callbackCount_++;
  callbackSumMs_ += ms;
  if (ms > callbackMaxMs_) callbackMaxMs_ = ms;
}

int32_t HevcProbeDecoder::init(const std::string &surfaceId, int32_t width,
                               int32_t height) {
  std::lock_guard<std::recursive_mutex> lock(mutex_);
  if (codec_ != nullptr) {
    stats_.state = "already-initialized";
    return 0;
  }

  uint64_t sid = std::strtoull(surfaceId.c_str(), nullptr, 10);
  if (sid == 0) {
    stats_.state = "bad-surface-id";
    return -1;
  }

  int32_t rc = OH_NativeWindow_CreateNativeWindowFromSurfaceId(sid, &window_);
  if (rc != 0 || window_ == nullptr) {
    stats_.state = "native-window-failed";
    OH_LOG_ERROR(LOG_APP, "CreateNativeWindow failed rc=%{public}d", rc);
    return -2;
  }

  codec_ = OH_VideoDecoder_CreateByMime(OH_AVCODEC_MIMETYPE_VIDEO_HEVC);
  if (codec_ == nullptr) {
    stats_.state = "decoder-create-failed";
    return -3;
  }

  OH_AVFormat *format = OH_AVFormat_Create();
  OH_AVFormat_SetIntValue(format, OH_MD_KEY_WIDTH, width);
  OH_AVFormat_SetIntValue(format, OH_MD_KEY_HEIGHT, height);
  OH_AVFormat_SetIntValue(format, OH_MD_KEY_VIDEO_ENABLE_LOW_LATENCY, 1);
  rc = OH_VideoDecoder_Configure(codec_, format);
  OH_AVFormat_Destroy(format);
  if (rc != AV_ERR_OK) {
    stats_.state = "configure-failed";
    OH_LOG_ERROR(LOG_APP, "Configure failed rc=%{public}d", rc);
    return -4;
  }

  rc = OH_VideoDecoder_SetSurface(codec_, window_);
  if (rc != AV_ERR_OK) {
    stats_.state = "set-surface-failed";
    OH_LOG_ERROR(LOG_APP, "SetSurface failed rc=%{public}d", rc);
    return -5;
  }

  OH_AVCodecCallback callbacks = {OnError, OnStreamChanged, OnNeedInput,
                                  OnNewOutput};
  rc = OH_VideoDecoder_RegisterCallback(codec_, callbacks, this);
  if (rc != AV_ERR_OK) {
    stats_.state = "set-callback-failed";
    return -6;
  }

  rc = OH_VideoDecoder_Prepare(codec_);
  if (rc != AV_ERR_OK) {
    stats_.state = "prepare-failed";
    OH_LOG_ERROR(LOG_APP, "Prepare failed rc=%{public}d", rc);
    return -7;
  }

  stats_.width = width;
  stats_.height = height;
  stats_.state = "prepared";
  return 0;
}

int32_t HevcProbeDecoder::start() {
  std::lock_guard<std::recursive_mutex> lock(mutex_);
  // Live mode starts before the first TCP frame arrives; pending_ may be empty.
  if (codec_ == nullptr) {
    stats_.state = "not-ready";
    return -1;
  }
  int32_t rc = OH_VideoDecoder_Start(codec_);
  if (rc != AV_ERR_OK) {
    stats_.state = "start-failed";
    OH_LOG_ERROR(LOG_APP, "ODHevcProbe Start failed rc=%{public}d queued=%{public}zu",
                 rc, pending_.size());
    return -2;
  }
  running_ = true;
  nextFrameAtUs_ = 0;
  stats_.state = "running";
  return 0;
}

int32_t HevcProbeDecoder::stop() {
  std::lock_guard<std::recursive_mutex> lock(mutex_);
  if (codec_ == nullptr || !running_) return 0;
  int32_t rc = OH_VideoDecoder_Stop(codec_);
  running_ = false;
  // Any parked input buffers are released by Stop; do not push them later.
  freeInputs_.clear();
  stats_.state = "stopped";
  return rc;
}

void HevcProbeDecoder::reset() {
  std::lock_guard<std::recursive_mutex> lock(mutex_);
  if (codec_ != nullptr) {
    OH_VideoDecoder_Reset(codec_);
    OH_VideoDecoder_Destroy(codec_);
    codec_ = nullptr;
  }
  if (window_ != nullptr) {
    OH_NativeWindow_DestroyNativeWindow(window_);
    window_ = nullptr;
  }
  pending_.clear();
  freeInputs_.clear();
  sentAtUs_.clear();
  latencyMs_.clear();
  callbackCount_ = 0;
  callbackSumMs_ = 0.0;
  callbackMaxMs_ = 0.0;
  feedCount_ = 0;
  feedSumMs_ = 0.0;
  renderCount_ = 0;
  renderSumMs_ = 0.0;
  nextPts_ = 0;
  paced_ = true;
  running_ = false;
  stats_ = DecodeProbeStats{};
}

void HevcProbeDecoder::OnError(OH_AVCodec *, int32_t code, void *userData) {
  auto *self = static_cast<HevcProbeDecoder *>(userData);
  std::lock_guard<std::recursive_mutex> lock(self->mutex_);
  self->stats_.decodeErrors++;
  self->stats_.state = "decoder-error";
  OH_LOG_ERROR(LOG_APP, "decoder error %{public}d", code);
}

void HevcProbeDecoder::OnStreamChanged(OH_AVCodec *, OH_AVFormat *format,
                                       void *userData) {
  auto *self = static_cast<HevcProbeDecoder *>(userData);
  int32_t width = 0;
  int32_t height = 0;
  OH_AVFormat_GetIntValue(format, OH_MD_KEY_WIDTH, &width);
  OH_AVFormat_GetIntValue(format, OH_MD_KEY_HEIGHT, &height);
  std::lock_guard<std::recursive_mutex> lock(self->mutex_);
  if (width > 0) self->stats_.width = width;
  if (height > 0) self->stats_.height = height;
  OH_LOG_INFO(LOG_APP, "stream changed %{public}dx%{public}d", width, height);
}

void HevcProbeDecoder::OnNeedInput(OH_AVCodec *codec, uint32_t index,
                                   OH_AVBuffer *buffer, void *userData) {
  auto *self = static_cast<HevcProbeDecoder *>(userData);
  const int64_t beginUs = NowUs();
  // One lock for the whole callback: PushOne() calls into the codec, and
  // recursive_mutex lets it synchronously re-enter OnNeedInput/OnNewOutput
  // on the same thread without deadlocking.
  std::lock_guard<std::recursive_mutex> lock(self->mutex_);
  if (!self->running_ || self->codec_ == nullptr) return;

  // Offline replay (loadStream) paces at 60fps. A live stream is already
  // paced by the sender and takes the no-sleep path.
  if (self->paced_) {
    int64_t now = NowUs();
    if (self->nextFrameAtUs_ == 0 || now > self->nextFrameAtUs_ + 100000) {
      self->nextFrameAtUs_ = now;
    }
    if (self->nextFrameAtUs_ > now) {
      std::this_thread::sleep_until(std::chrono::steady_clock::time_point(
          std::chrono::microseconds(self->nextFrameAtUs_)));
    }
    self->nextFrameAtUs_ += 16667;
  }

  if (!self->PushOne(codec, index, buffer)) {
    // No frame ready. Do NOT park this thread waiting for one: this is the
    // codec service's listener IPC callback, and a ~1s wait also holds up
    // delivery of OnNewOutput — decoded pictures stay off the glass. Keep
    // the input buffer and push it from pushFrame() when the frame arrives
    // (AVCodec/MediaCodec semantics: the buffer belongs to the client until
    // PushInputBuffer). Returning it unconsumed would stop the codec from
    // ever asking for input again on a slow stream — we do not do that.
    FreeInput in;
    in.index = index;
    in.buffer = buffer;
    self->freeInputs_.push_back(in);
  }
  self->RecordCallbackCost(beginUs);
}

void HevcProbeDecoder::OnNewOutput(OH_AVCodec *codec, uint32_t index,
                                   OH_AVBuffer *buffer, void *userData) {
  auto *self = static_cast<HevcProbeDecoder *>(userData);
  OH_AVCodecBufferAttr attr{};
  OH_AVBuffer_GetBufferAttr(buffer, &attr);

  // Keep RenderOutputBuffer under the same lock as reset() destroys the
  // codec: a teardown must not race an in-flight render. recursive_mutex
  // also covers a re-entrant callback from inside the codec call.
  std::lock_guard<std::recursive_mutex> lock(self->mutex_);
  auto it = self->sentAtUs_.find(attr.pts);
  if (it != self->sentAtUs_.end()) {
    double ms = static_cast<double>(NowUs() - it->second) / 1000.0;
    self->latencyMs_.push_back(ms);
    self->sentAtUs_.erase(it);
  }
  self->stats_.framesRendered++;
  const int64_t renderBegin = NowUs();
  OH_VideoDecoder_RenderOutputBuffer(codec, index);
  const double renderMs =
      static_cast<double>(NowUs() - renderBegin) / 1000.0;
  self->renderCount_++;
  self->renderSumMs_ += renderMs;
}

DecodeProbeStats HevcProbeDecoder::stats() const {
  std::lock_guard<std::recursive_mutex> lock(mutex_);
  DecodeProbeStats result = stats_;
  if (!latencyMs_.empty()) {
    std::vector<double> sorted = latencyMs_;
    std::sort(sorted.begin(), sorted.end());
    double sum = 0.0;
    for (double v : sorted) sum += v;
    result.avgMs = sum / static_cast<double>(sorted.size());
    result.minMs = sorted.front();
    result.maxMs = sorted.back();
    size_t p95Index = static_cast<size_t>(sorted.size() * 0.95);
    if (p95Index >= sorted.size()) p95Index = sorted.size() - 1;
    result.p95Ms = sorted[p95Index];
  }
  result.avgCallbackMs = callbackCount_ > 0
      ? callbackSumMs_ / static_cast<double>(callbackCount_) : 0.0;
  result.maxCallbackMs = callbackMaxMs_;
  result.avgFeedLagMs = feedCount_ > 0
      ? feedSumMs_ / static_cast<double>(feedCount_) : 0.0;
  result.avgRenderMs = renderCount_ > 0
      ? renderSumMs_ / static_cast<double>(renderCount_) : 0.0;
  return result;
}
