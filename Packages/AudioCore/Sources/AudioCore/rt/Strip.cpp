#include "AudioCore/sc_core.h"

#include <atomic>
#include <new>

// Everything the IO thread touches is either owned by it (ramp) or an atomic.
struct sc_strip {
    double sample_rate;
    sc_gain_ramp ramp;                       // IO thread only
    std::atomic<float> target_gain{1.0f};    // control → IO
    std::atomic<uint64_t> callbacks{0};      // IO → control
    std::atomic<uint64_t> frames{0};
    std::atomic<float> input_peak{0.0f};
    std::atomic<float> output_peak{0.0f};
    std::atomic<uint32_t> nan_guard_hits{0};
};

namespace {

constexpr double kRampSeconds = 0.010;

inline float Magnitude(float x) SC_REALTIME { return x < 0.0f ? -x : x; }

// True for NaN and ±Inf without calling into libm.
inline bool IsNotFinite(float x) SC_REALTIME { return !(x - x == 0.0f); }

inline void RaisePeak(std::atomic<float> &peak, float value) SC_REALTIME {
    if (value > peak.load(std::memory_order_relaxed)) {
        peak.store(value, std::memory_order_relaxed);
    }
}

} // namespace

sc_strip *sc_strip_create(double sample_rate) {
    // The ramp length is computed from the rate; a NaN, an infinity or an
    // absurd value from a broken driver must not reach that arithmetic.
    if (!(sample_rate >= 1.0 && sample_rate <= 1.0e6)) {
        return nullptr;
    }
    auto *strip = new (std::nothrow) sc_strip();
    if (strip == nullptr) {
        return nullptr;
    }
    strip->sample_rate = sample_rate;
    sc_gain_ramp_init(&strip->ramp, 1.0f);
    return strip;
}

void sc_strip_destroy(sc_strip *strip) { delete strip; }

void sc_strip_set_gain(sc_strip *strip, float gain) {
    strip->target_gain.store(gain, std::memory_order_relaxed);
}

void sc_strip_reset_gain(sc_strip *strip, float gain) {
    sc_gain_ramp_init(&strip->ramp, gain);
    strip->target_gain.store(gain, std::memory_order_relaxed);
}

void sc_strip_read_stats(sc_strip *strip, sc_strip_stats *out) {
    out->callbacks = strip->callbacks.load(std::memory_order_relaxed);
    out->frames = strip->frames.load(std::memory_order_relaxed);
    out->input_peak = strip->input_peak.exchange(0.0f, std::memory_order_relaxed);
    out->output_peak = strip->output_peak.exchange(0.0f, std::memory_order_relaxed);
    out->nan_guard_hits = strip->nan_guard_hits.load(std::memory_order_relaxed);
}

void sc_strip_process(sc_strip *strip, const float *in, uint32_t in_channels,
                      float *out, uint32_t out_channels,
                      uint32_t frames) SC_REALTIME {
    const float wanted = strip->target_gain.load(std::memory_order_relaxed);
    if (wanted != strip->ramp.target) {
        sc_gain_ramp_set_target(&strip->ramp, wanted,
                                static_cast<uint32_t>(strip->sample_rate * kRampSeconds));
    }

    const bool has_input = in != nullptr && in_channels > 0;
    float input_peak = 0.0f;
    float output_peak = 0.0f;
    uint32_t guard_hits = 0;

    for (uint32_t frame = 0; frame < frames; ++frame) {
        sc_gain_ramp &ramp = strip->ramp;
        if (ramp.remaining > 0) {
            ramp.current += ramp.step;
            if (--ramp.remaining == 0) {
                ramp.current = ramp.target;
            }
        }
        const float gain = ramp.current;

        for (uint32_t channel = 0; channel < out_channels; ++channel) {
            float sample = 0.0f;
            if (has_input) {
                sample = in[frame * in_channels + (channel % in_channels)];
                if (IsNotFinite(sample)) {
                    sample = 0.0f;
                    ++guard_hits;
                }
                const float magnitude = Magnitude(sample);
                if (magnitude > input_peak) {
                    input_peak = magnitude;
                }
            }
            const float rendered = sample * gain;
            const float rendered_magnitude = Magnitude(rendered);
            if (rendered_magnitude > output_peak) {
                output_peak = rendered_magnitude;
            }
            out[frame * out_channels + channel] = rendered;
        }
    }

    RaisePeak(strip->input_peak, input_peak);
    RaisePeak(strip->output_peak, output_peak);
    if (guard_hits > 0) {
        strip->nan_guard_hits.fetch_add(guard_hits, std::memory_order_relaxed);
    }
    strip->frames.fetch_add(frames, std::memory_order_relaxed);
    strip->callbacks.fetch_add(1, std::memory_order_relaxed);
}

OSStatus sc_strip_ioproc(AudioObjectID, const AudioTimeStamp *,
                         const AudioBufferList *input, const AudioTimeStamp *,
                         AudioBufferList *output, const AudioTimeStamp *,
                         void *client) SC_REALTIME {
    auto *strip = static_cast<sc_strip *>(client);
    if (output == nullptr || output->mNumberBuffers == 0) {
        return 0;
    }

    const float *in = nullptr;
    uint32_t in_channels = 0;
    uint32_t in_frames = 0;
    if (input != nullptr && input->mNumberBuffers > 0) {
        const AudioBuffer &buffer = input->mBuffers[0];
        if (buffer.mData != nullptr && buffer.mNumberChannels > 0) {
            in = static_cast<const float *>(buffer.mData);
            in_channels = buffer.mNumberChannels;
            in_frames = buffer.mDataByteSize / (sizeof(float) * in_channels);
        }
    }

    AudioBuffer &main_out = output->mBuffers[0];
    if (main_out.mData != nullptr && main_out.mNumberChannels > 0) {
        auto *out = static_cast<float *>(main_out.mData);
        const uint32_t out_channels = main_out.mNumberChannels;
        const uint32_t out_frames = main_out.mDataByteSize / (sizeof(float) * out_channels);
        const uint32_t rendered = in != nullptr && in_frames < out_frames ? in_frames : out_frames;
        sc_strip_process(strip, in, in_channels, out, out_channels, rendered);
        for (uint32_t i = rendered * out_channels; i < out_frames * out_channels; ++i) {
            out[i] = 0.0f;
        }
    }

    // Any further output stream gets silence, never stale memory.
    for (uint32_t index = 1; index < output->mNumberBuffers; ++index) {
        AudioBuffer &buffer = output->mBuffers[index];
        if (buffer.mData == nullptr) {
            continue;
        }
        auto *samples = static_cast<float *>(buffer.mData);
        const uint32_t count = buffer.mDataByteSize / sizeof(float);
        for (uint32_t i = 0; i < count; ++i) {
            samples[i] = 0.0f;
        }
    }
    return 0;
}
