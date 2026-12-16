// The connections between the channels that come in and the channels that go
// out. Each is on or off, and takes a moment to become the other.
#ifndef SC_MATRIX_H
#define SC_MATRIX_H

#include "AudioCore/sc_core.h"

#include <atomic>

namespace sc {

class Matrix {
public:
    static constexpr uint32_t kChannels = SC_MATRIX_CHANNELS;
    /// The most frames that are worked out at a time.
    static constexpr uint32_t kPiece = 512;

    /// Control side.
    void Connect(const uint64_t *inputs_of_channel, uint32_t count) {
        for (uint32_t channel = 0; channel < kChannels; ++channel) {
            wanted_[channel].store(channel < count ? inputs_of_channel[channel] : 0, std::memory_order_relaxed);
        }
    }

    /// Notes where this cycle's channels are. Returns how many frames came.
    uint32_t Take(const AudioBufferList *input, uint32_t first, uint32_t count) SC_REALTIME {
        inputs_ = 0;
        uint32_t frames = 0;
        const uint32_t streams = input != nullptr ? input->mNumberBuffers : 0;
        for (uint32_t index = first; index < streams && index - first < count; ++index) {
            const AudioBuffer &buffer = input->mBuffers[index];
            const uint32_t channels = buffer.mNumberChannels;
            if (channels == 0) {
                continue;
            }
            // A stream that is missing or empty keeps its channels' places,
            // and holds nobody else up. No stream that is read is shorter
            // than the frames returned.
            const uint32_t here = buffer.mDataByteSize / (static_cast<uint32_t>(sizeof(float)) * channels);
            const auto *samples = here > 0 ? static_cast<const float *>(buffer.mData) : nullptr;
            if (samples != nullptr) {
                frames = frames == 0 || here < frames ? here : frames;
            }
            for (uint32_t channel = 0; channel < channels && inputs_ < kChannels; ++channel) {
                input_[inputs_++] = {samples != nullptr ? samples + channel : nullptr, channels};
            }
        }
        return frames;
    }

    /// The connections as they are wanted now.
    void Adopt(uint32_t ramp_frames) SC_REALTIME {
        step_ = ramp_frames > 0 ? 1.0f / static_cast<float>(ramp_frames) : 1.0f;
        for (uint32_t out = 0; out < kChannels; ++out) {
            target_[out] = wanted_[out].load(std::memory_order_relaxed);
            if (!begun_) {
                sounding_[out] = target_[out];
                for (uint32_t in = 0; in < kChannels; ++in) {
                    level_[out][in] = (target_[out] >> in) & 1u ? 1.0f : 0.0f;
                }
            }
        }
        begun_ = true;
    }

    /// The next piece: interleaved, `channels` wide, good until the next call.
    const float *Render(uint32_t from, uint32_t frames, uint32_t channels, float &peak,
                        uint32_t &guard_hits) SC_REALTIME {
        // Each channel once, whoever it goes to: its broken samples are
        // counted once, and it is measured although nobody hears it.
        for (uint32_t in = 0; in < inputs_; ++in) {
            const Channel &source = input_[in];
            for (uint32_t frame = 0; frame < frames; ++frame) {
                float sample = source.samples != nullptr ? source.samples[(from + frame) * source.stride] : 0.0f;
                if (!(sample - sample == 0.0f)) {
                    sample = 0.0f;
                    ++guard_hits;
                }
                const float magnitude = sample < 0.0f ? -sample : sample;
                peak = magnitude > peak ? magnitude : peak;
                clean_[in][frame] = sample;
            }
        }
        for (uint32_t i = 0; i < frames * channels; ++i) {
            mixed_[i] = 0.0f;
        }
        for (uint32_t out = 0; out < channels; ++out) {
            const uint64_t active = target_[out] | sounding_[out];
            if (active == 0) {
                continue;
            }
            for (uint32_t in = 0; in < inputs_; ++in) {
                const uint64_t bit = uint64_t{1} << in;
                if ((active & bit) != 0) {
                    Add(out, in, (target_[out] & bit) != 0 ? 1.0f : 0.0f, frames, channels);
                    if (level_[out][in] > 0.0f) {
                        sounding_[out] |= bit;
                    } else {
                        sounding_[out] &= ~bit;
                    }
                }
            }
        }
        return mixed_;
    }

private:
    struct Channel {
        const float *samples;
        uint32_t stride;
    };

    void Add(uint32_t out, uint32_t in, float target, uint32_t frames, uint32_t channels) SC_REALTIME {
        float level = level_[out][in];
        const float *from = clean_[in];
        uint32_t frame = 0;
        for (; level != target && frame < frames; ++frame) {
            level = target > level ? level + step_ : level - step_;
            // Lands on it exactly; what is left over is rounding.
            if (target > 0.5f ? level > 1.0f - step_ * 0.5f : level < step_ * 0.5f) {
                level = target;
            }
            mixed_[frame * channels + out] += from[frame] * level;
        }
        if (level > 0.0f) {
            for (; frame < frames; ++frame) {
                mixed_[frame * channels + out] += from[frame];
            }
        }
        level_[out][in] = level;
    }

    std::atomic<uint64_t> wanted_[kChannels] = {}; // control → IO
    // All that follows belongs to the IO thread.
    uint64_t target_[kChannels] = {};
    uint64_t sounding_[kChannels] = {};            // not at nothing yet
    float level_[kChannels][kChannels] = {};
    bool begun_ = false;
    float step_ = 1.0f;
    Channel input_[kChannels] = {};
    uint32_t inputs_ = 0;
    float clean_[kChannels][kPiece] = {};
    float mixed_[kChannels * kPiece] = {};
};

} // namespace sc

#endif // SC_MATRIX_H
