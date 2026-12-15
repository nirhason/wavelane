#include "AudioCore/sc_core.h"

#include <atomic>
#include <cmath>
#include <new>

// Everything the IO thread touches is either owned by it (ramp, limiter) or
// an atomic.
struct sc_strip {
    double sample_rate;
    sc_gain_ramp ramp;                       // IO thread only
    float limiter_gain = 1.0f;               // IO thread only; 1 = not limiting
    uint32_t limiter_hold = 0;               // IO thread only; frames left before release
    uint32_t limiter_hold_frames = 0;        // set once at creation
    float limiter_release = 0.0f;            // set once at creation; per-frame factor
    std::atomic<float> target_gain{1.0f};    // control → IO
    std::atomic<uint64_t> callbacks{0};      // IO → control
    std::atomic<uint64_t> frames{0};
    std::atomic<float> input_peak{0.0f};
    std::atomic<float> output_peak{0.0f};
    std::atomic<float> limiter_low{1.0f};
    std::atomic<float> meter_input_peak{0.0f};
    std::atomic<float> meter_output_peak{0.0f};
    std::atomic<float> meter_limiter_low{1.0f};
    std::atomic<uint32_t> nan_guard_hits{0};
};

namespace {

constexpr double kRampSeconds = 0.010;

// The limiter turns down at once, so nothing ever passes the ceiling. It then
// holds for 10 ms, long enough to span the gap between two peaks of any tone
// down to 50 Hz, so a steady tone gets one steady gain and is not reshaped
// wave by wave. After that it lets go slowly enough not to be heard working.
constexpr double kLimiterHoldSeconds = 0.010;
constexpr double kLimiterReleaseSeconds = 0.150;
// Close enough to "not limiting" to stop: lands the gain on exactly 1.
constexpr float kLimiterDone = 0.9999f;

inline float Magnitude(float x) SC_REALTIME { return x < 0.0f ? -x : x; }

// True for NaN and ±Inf without calling into libm.
inline bool IsNotFinite(float x) SC_REALTIME { return !(x - x == 0.0f); }

inline float ClampGain(float gain) {
    if (!(gain > 0.0f)) {
        return 0.0f; // negative, zero and NaN
    }
    return gain > SC_STRIP_MAX_GAIN ? SC_STRIP_MAX_GAIN : gain;
}

inline void RaisePeak(std::atomic<float> &peak, float value) SC_REALTIME {
    if (value > peak.load(std::memory_order_relaxed)) {
        peak.store(value, std::memory_order_relaxed);
    }
}

inline void LowerFloor(std::atomic<float> &floor, float value) SC_REALTIME {
    if (value < floor.load(std::memory_order_relaxed)) {
        floor.store(value, std::memory_order_relaxed);
    }
}

// One input sample, with NaN and Inf replaced by silence.
inline float CleanSample(const float *in, uint32_t index, uint32_t &guard_hits) SC_REALTIME {
    const float sample = in[index];
    if (IsNotFinite(sample)) {
        ++guard_hits;
        return 0.0f;
    }
    return sample;
}

// The sample an output channel takes from this input frame. A mono input
// feeds every output channel. A one-channel output gets the average of the
// first two input channels, so that neither side of a stereo sound is lost.
// Otherwise channel c takes input channel c, and an output with more
// channels than the input (stereo into surround) gets silence in the rest.
inline float InputSample(const float *in, uint32_t in_channels, uint32_t out_channels,
                         uint32_t frame, uint32_t channel, uint32_t &guard_hits) SC_REALTIME {
    const uint32_t base = frame * in_channels;
    if (in_channels == 1) {
        return CleanSample(in, base, guard_hits);
    }
    if (out_channels == 1) {
        return 0.5f * (CleanSample(in, base, guard_hits) + CleanSample(in, base + 1, guard_hits));
    }
    if (channel >= in_channels) {
        return 0.0f;
    }
    return CleanSample(in, base + channel, guard_hits);
}

// Counts and meters a cycle that has nothing to render to.
void MeterInput(sc_strip *strip, const float *in, uint32_t in_channels,
                uint32_t frames) SC_REALTIME {
    float peak = 0.0f;
    uint32_t guard_hits = 0;
    if (in != nullptr && in_channels > 0) {
        for (uint32_t frame = 0; frame < frames; ++frame) {
            for (uint32_t channel = 0; channel < in_channels; ++channel) {
                const float magnitude = Magnitude(InputSample(in, in_channels, in_channels, frame, channel, guard_hits));
                if (magnitude > peak) {
                    peak = magnitude;
                }
            }
        }
    }
    RaisePeak(strip->input_peak, peak);
    RaisePeak(strip->meter_input_peak, peak);
    if (guard_hits > 0) {
        strip->nan_guard_hits.fetch_add(guard_hits, std::memory_order_relaxed);
    }
    strip->frames.fetch_add(frames, std::memory_order_relaxed);
    strip->callbacks.fetch_add(1, std::memory_order_relaxed);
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
    strip->limiter_hold_frames = static_cast<uint32_t>(sample_rate * kLimiterHoldSeconds);
    strip->limiter_release = static_cast<float>(std::exp(-1.0 / (sample_rate * kLimiterReleaseSeconds)));
    sc_gain_ramp_init(&strip->ramp, 1.0f);
    return strip;
}

void sc_strip_destroy(sc_strip *strip) { delete strip; }

void sc_strip_set_gain(sc_strip *strip, float gain) {
    strip->target_gain.store(ClampGain(gain), std::memory_order_relaxed);
}

void sc_strip_reset_gain(sc_strip *strip, float gain) {
    const float clamped = ClampGain(gain);
    sc_gain_ramp_init(&strip->ramp, clamped);
    strip->limiter_gain = 1.0f;
    strip->limiter_hold = 0;
    strip->target_gain.store(clamped, std::memory_order_relaxed);
}

void sc_strip_read_stats(sc_strip *strip, sc_strip_stats *out) {
    out->callbacks = strip->callbacks.load(std::memory_order_relaxed);
    out->frames = strip->frames.load(std::memory_order_relaxed);
    out->input_peak = strip->input_peak.exchange(0.0f, std::memory_order_relaxed);
    out->output_peak = strip->output_peak.exchange(0.0f, std::memory_order_relaxed);
    out->nan_guard_hits = strip->nan_guard_hits.load(std::memory_order_relaxed);
    out->limiter_reduction = strip->limiter_low.exchange(1.0f, std::memory_order_relaxed);
}

void sc_strip_read_meter(sc_strip *strip, sc_strip_meter *out) {
    out->input_peak = strip->meter_input_peak.exchange(0.0f, std::memory_order_relaxed);
    out->output_peak = strip->meter_output_peak.exchange(0.0f, std::memory_order_relaxed);
    out->limiter_reduction = strip->meter_limiter_low.exchange(1.0f, std::memory_order_relaxed);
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
    float limiter_low = 1.0f;
    uint32_t guard_hits = 0;

    for (uint32_t frame = 0; frame < frames; ++frame) {
        sc_gain_ramp &ramp = strip->ramp;
        if (ramp.remaining > 0) {
            ramp.current += ramp.step;
            if (--ramp.remaining == 0) {
                ramp.current = ramp.target;
            }
        }
        float gain = ramp.current;

        // At or below unity, with the limiter at rest, this whole block is
        // skipped and the strip is the plain gain it always was.
        if (gain > 1.0f || strip->limiter_gain < 1.0f) {
            float frame_peak = 0.0f;
            if (has_input && gain > 1.0f) {
                uint32_t ignored = 0;
                for (uint32_t channel = 0; channel < out_channels; ++channel) {
                    const float magnitude =
                        Magnitude(InputSample(in, in_channels, out_channels, frame, channel, ignored)) * gain;
                    if (magnitude > frame_peak) {
                        frame_peak = magnitude;
                    }
                }
            }
            const float needed = frame_peak > SC_LIMITER_CEILING ? SC_LIMITER_CEILING / frame_peak : 1.0f;
            if (needed <= strip->limiter_gain) {
                // One gain for every channel, so the stereo picture stays put.
                if (needed < strip->limiter_gain) {
                    strip->limiter_gain = needed;
                }
                if (needed < 1.0f) {
                    strip->limiter_hold = strip->limiter_hold_frames;
                }
            } else if (strip->limiter_hold > 0) {
                --strip->limiter_hold;
            } else {
                float released = 1.0f - (1.0f - strip->limiter_gain) * strip->limiter_release;
                if (released > kLimiterDone) {
                    released = 1.0f;
                }
                strip->limiter_gain = released < needed ? released : needed;
            }
            if (strip->limiter_gain < limiter_low) {
                limiter_low = strip->limiter_gain;
            }
            gain *= strip->limiter_gain;
        }

        for (uint32_t channel = 0; channel < out_channels; ++channel) {
            float sample = 0.0f;
            if (has_input) {
                sample = InputSample(in, in_channels, out_channels, frame, channel, guard_hits);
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
    RaisePeak(strip->meter_input_peak, input_peak);
    RaisePeak(strip->meter_output_peak, output_peak);
    if (limiter_low < 1.0f) {
        LowerFloor(strip->limiter_low, limiter_low);
        LowerFloor(strip->meter_limiter_low, limiter_low);
    }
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
    if (strip == nullptr) {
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

    // A meter-only session: a tap to read and no device to render to.
    if (output == nullptr || output->mNumberBuffers == 0) {
        MeterInput(strip, in, in_channels, in_frames);
        return 0;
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
