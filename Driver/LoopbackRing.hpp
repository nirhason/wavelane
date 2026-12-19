// The memory between a virtual device's output and its input: what was
// written for a moment is read back for the same moment, sample for sample.
#pragma once

#include <atomic>
#include <cstdint>
#include <memory>

namespace wavelane {

/// One writer (the audio service's mix) and any number of readers, all on
/// realtime threads. No locks, and no allocation while sound goes through.
class LoopbackRing
{
public:
    /// About a third of a second at 48 kHz, far more than any client's
    /// buffer. A power of two.
    static constexpr uint64_t kFrames = 16384;

    explicit LoopbackRing(uint32_t channels)
        : channels_(channels)
        , samples_(new std::atomic<float>[kFrames * channels]())
    {
    }

    uint32_t Channels() const { return channels_; }

    /// Another number of channels, in new and silent memory. Only while
    /// nobody is writing or reading: the audio service has stopped the
    /// device's IO for it.
    void Resize(uint32_t channels)
    {
        samples_.reset(new std::atomic<float>[kFrames * channels]());
        channels_ = channels;
        Forget();
    }

    /// `start`: the moment of the first frame, on the device's clock.
    void Write(uint64_t start, const float* in, uint64_t frames) noexcept
    {
        if (frames > kFrames) {
            in += (frames - kFrames) * channels_;
            start += frames - kFrames;
            frames = kFrames;
        }
        // After a break the memory still holds what was played before it.
        // That is not wiped, which would take long on this thread; the
        // moment from which it counts moves up instead.
        if (start != end_.load(std::memory_order_relaxed)) {
            begin_.store(start, std::memory_order_release);
        }
        for (uint64_t n = 0; n < frames; ++n) {
            const uint64_t slot = ((start + n) & (kFrames - 1)) * channels_;
            for (uint32_t c = 0; c < channels_; ++c) {
                samples_[slot + c].store(in[n * channels_ + c], std::memory_order_relaxed);
            }
        }
        end_.store(start + frames, std::memory_order_release);
    }

    /// Silence for every moment that was never written, or no longer is here.
    void Read(uint64_t start, float* out, uint64_t frames) const noexcept
    {
        const uint64_t end = end_.load(std::memory_order_acquire);
        const uint64_t begin = begin_.load(std::memory_order_acquire);
        for (uint64_t n = 0; n < frames; ++n) {
            const uint64_t moment = start + n;
            const bool here = moment >= begin && moment < end && end - moment <= kFrames;
            const uint64_t slot = (moment & (kFrames - 1)) * channels_;
            for (uint32_t c = 0; c < channels_; ++c) {
                out[n * channels_ + c] = here ? samples_[slot + c].load(std::memory_order_relaxed) : 0.0f;
            }
        }
    }

    /// Before IO starts: the device's clock starts from nothing again.
    void Forget() noexcept
    {
        end_.store(0, std::memory_order_release);
        begin_.store(0, std::memory_order_release);
    }

private:
    uint32_t channels_;
    std::unique_ptr<std::atomic<float>[]> samples_;
    std::atomic<uint64_t> begin_{0};
    std::atomic<uint64_t> end_{0};
};

} // namespace wavelane
