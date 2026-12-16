#include "AudioCore/sc_core.h"
#include "Matrix.h"

#include <atomic>
#include <cmath>
#include <new>

namespace {

// The equaliser filters this many channels; any beyond pass as they are.
constexpr uint32_t kEqChannels = 8;

// A strip carries three equalisers, one after the other: the app's own, that
// of the output it plays to, and the output's correction. The first two are
// the same ten bands each; the third is any filters at all. They are kept in
// one row of slots, in that order.
constexpr uint32_t kEqStages = 3;
constexpr uint32_t kEqSlots = 2 * SC_EQ_BANDS + SC_CORRECTION_FILTERS;
constexpr uint32_t kEqOwnStage = 0;
constexpr uint32_t kEqOutputStage = 1;
constexpr uint32_t kEqCorrectionStage = 2;
static_assert(kEqSlots <= 64, "one bit per slot");

// One band, as the five numbers of its filter.
struct EqBand {
    double b0, b1, b2, a1, a2;
};

// One setting of the equaliser with the memory of its filters. There are two
// in a strip: the one in use, and the one it is fading from.
struct EqBank {
    bool active = false;   // false: the sound passes untouched
    double preamp = 1.0;
    uint32_t count = 0;    // filters in use
    uint32_t band_of[kEqSlots] = {};  // which slot each filter in use is
    EqBand bands[kEqSlots] = {};
    double z1[kEqChannels][kEqSlots] = {};
    double z2[kEqChannels][kEqSlots] = {};
};

} // namespace

// Everything the IO thread touches is either owned by it (ramp, limiter,
// equaliser banks) or an atomic.
struct sc_strip {
    double sample_rate;
    sc_gain_ramp ramp;                       // IO thread only
    float limiter_gain = 1.0f;               // IO thread only; 1 = not limiting
    uint32_t limiter_hold = 0;               // IO thread only; frames left before release
    uint32_t limiter_hold_frames = 0;        // set once at creation
    float limiter_release = 0.0f;            // set once at creation; per-frame factor
    sc_gain_ramp balance;                    // IO thread only; -1 left ... +1 right
    sc_gain_ramp output_balance;             // IO thread only; the output's own, after the app's
    EqBank eq[2];                            // IO thread only
    uint32_t eq_current = 0;                 // IO thread only; the bank in use
    sc_gain_ramp eq_mix;                     // IO thread only; 0 = the other bank, 1 = the one in use
    uint32_t eq_seen = 0;                    // IO thread only; the setting last taken
    double next_sample_time = 0.0;           // IO thread only; where the next cycle should begin
    bool has_sample_time = false;            // IO thread only
    // The setting on its way to the IO thread. The sequence number is odd
    // while it is being written, and the IO thread takes a setting only if
    // the number was even and the same before and after reading it.
    std::atomic<uint32_t> eq_seq{0};
    std::atomic<uint64_t> eq_mask{0};        // one bit per slot that does anything
    std::atomic<double> eq_preamp[kEqStages];
    std::atomic<double> eq_coefficients[kEqSlots][5];
    std::atomic<float> target_balance{0.0f}; // control → IO
    std::atomic<float> target_output_balance{0.0f}; // control → IO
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
    std::atomic<uint32_t> gaps{0};           // IO → control; cycles that did not follow on
    uint32_t first_stream = 0;               // set before IO starts
    uint32_t stream_count = 1;               // set before IO starts
    sc::Matrix *matrix = nullptr;            // set before IO starts; null for a plain strip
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

// A band is as wide as the gap to the next one: an octave.
constexpr double kEqQ = 1.4142135623730951;
// A band at or above this share of the sample rate is left out: that close
// to the highest frequency the rate can carry, the filter is no longer the
// shape the user asked for.
constexpr double kEqHighestBand = 0.45;
// A filter's memory smaller than this is silence, and is made exactly that.
constexpr double kEqQuiet = 1.0e-15;
constexpr double kPi = 3.14159265358979323846;
// Two cycles further apart than this on the device's clock are not one
// stretch of sound.
constexpr double kGapSeconds = 0.05;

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

// A gain in dB as the equaliser takes it: in range, and 0 for no number.
inline double CleanDecibels(float db, float most = SC_EQ_MAX_DB) {
    if (!(db == db)) {
        return 0.0;
    }
    if (db > most) {
        return most;
    }
    return db < -most ? -most : db;
}

// One filter of the Audio EQ Cookbook. False for one that does nothing: at
// 0 dB, or one this sample rate cannot carry. A peak's cut is the exact
// opposite of its boost.
bool MakeFilter(sc_filter_kind kind, double centre, double db, double q, double sample_rate, EqBand &out) {
    if (db == 0.0 || !(centre > 0.0) || !(q > 0.0) || !(sample_rate >= 1.0)
        || centre >= sample_rate * kEqHighestBand) {
        return false;
    }
    const double a = std::pow(10.0, db / 40.0);
    const double w = 2.0 * kPi * centre / sample_rate;
    const double cosine = std::cos(w);
    const double alpha = std::sin(w) / (2.0 * q);
    if (kind == SC_FILTER_PEAK) {
        const double a0 = 1.0 + alpha / a;
        out.b0 = (1.0 + alpha * a) / a0;
        out.b1 = -2.0 * cosine / a0;
        out.b2 = (1.0 - alpha * a) / a0;
        out.a1 = out.b1;
        out.a2 = (1.0 - alpha / a) / a0;
        return true;
    }
    if (kind != SC_FILTER_LOW_SHELF && kind != SC_FILTER_HIGH_SHELF) {
        return false;
    }
    // The two shelves are each other's mirror image.
    const double side = kind == SC_FILTER_LOW_SHELF ? 1.0 : -1.0;
    const double slope = 2.0 * std::sqrt(a) * alpha;
    const double up = a + 1.0;
    const double down = (a - 1.0) * side;
    const double a0 = up + down * cosine + slope;
    out.b0 = a * (up - down * cosine + slope) / a0;
    out.b1 = 2.0 * a * side * ((a - 1.0) - side * up * cosine) / a0;
    out.b2 = a * (up - down * cosine - slope) / a0;
    out.a1 = -2.0 * side * ((a - 1.0) + side * up * cosine) / a0;
    out.a2 = (up + down * cosine - slope) / a0;
    return true;
}

// The filter of one band of the equaliser at one gain.
bool BandFilter(uint32_t band, double db, double sample_rate, EqBand &out) {
    return MakeFilter(SC_FILTER_PEAK, sc_eq_band_frequency(band), db, kEqQ, sample_rate, out);
}

bool CorrectionFilter(const sc_filter &filter, double sample_rate, EqBand &out) {
    return MakeFilter(filter.kind, filter.frequency, CleanDecibels(filter.gain_db, SC_CORRECTION_MAX_DB),
                      filter.q, sample_rate, out);
}

// How much a filter raises or lowers a steady tone, as a factor.
double FilterResponse(const EqBand &f, double w) {
    const double c1 = std::cos(w);
    const double c2 = std::cos(2.0 * w);
    const double above = f.b0 * f.b0 + f.b1 * f.b1 + f.b2 * f.b2
        + 2.0 * (f.b0 * f.b1 + f.b1 * f.b2) * c1 + 2.0 * f.b0 * f.b2 * c2;
    const double below = 1.0 + f.a1 * f.a1 + f.a2 * f.a2
        + 2.0 * (f.a1 + f.a1 * f.a2) * c1 + 2.0 * f.a2 * c2;
    return above > 0.0 && below > 0.0 ? std::sqrt(above / below) : 1.0;
}

// One sample of one channel through every band of a bank.
inline float RunBank(EqBank &bank, uint32_t channel, float sample) SC_REALTIME {
    double x = static_cast<double>(sample) * bank.preamp;
    double *z1 = bank.z1[channel];
    double *z2 = bank.z2[channel];
    for (uint32_t index = 0; index < bank.count; ++index) {
        const EqBand &band = bank.bands[index];
        const double y = band.b0 * x + z1[index];
        z1[index] = band.b1 * x - band.a1 * y + z2[index];
        z2[index] = band.b2 * x - band.a2 * y;
        x = y;
    }
    const float result = static_cast<float>(x);
    if (IsNotFinite(result)) {
        // Cannot happen with a stable filter and a clean input. If it ever
        // does, forget what the filter remembers so that it cannot go on.
        for (uint32_t index = 0; index < kEqSlots; ++index) {
            z1[index] = 0.0;
            z2[index] = 0.0;
        }
        return 0.0f;
    }
    return result;
}

// Takes a new equaliser setting, if one is waiting, into the bank that is
// not in use, and starts the fade to it. Only called between fades.
void AdoptEq(sc_strip *strip, uint32_t fade_frames) SC_REALTIME {
    const uint32_t sequence = strip->eq_seq.load();
    if (sequence == strip->eq_seen || (sequence & 1u) != 0) {
        return;
    }
    EqBank &next = strip->eq[1 - strip->eq_current];
    const uint64_t mask = strip->eq_mask.load();
    double preamp = 1.0;
    for (uint32_t stage = 0; stage < kEqStages; ++stage) {
        preamp *= strip->eq_preamp[stage].load();
    }
    uint32_t count = 0;
    for (uint32_t slot = 0; slot < kEqSlots; ++slot) {
        if ((mask & (uint64_t{1} << slot)) == 0) {
            continue;
        }
        next.band_of[count] = slot;
        EqBand &into = next.bands[count++];
        into.b0 = strip->eq_coefficients[slot][0].load();
        into.b1 = strip->eq_coefficients[slot][1].load();
        into.b2 = strip->eq_coefficients[slot][2].load();
        into.a1 = strip->eq_coefficients[slot][3].load();
        into.a2 = strip->eq_coefficients[slot][4].load();
    }
    if (strip->eq_seq.load() != sequence) {
        return; // rewritten while it was read: take it on the next cycle
    }
    strip->eq_seen = sequence;
    const bool was_active = strip->eq[strip->eq_current].active;
    next.count = count;
    next.preamp = preamp;
    next.active = count > 0 || preamp != 1.0;
    if (!next.active && !was_active) {
        return; // from nothing to nothing
    }
    // Each band starts from what the same band holds in the setting in use.
    // A band that did not change then carries on exactly as it was: a
    // boosted bass band takes tens of milliseconds to build up, far longer
    // than the fade, and must not start from nothing because another band
    // moved. A band that did change starts close to where it will settle.
    const EqBank &now = strip->eq[strip->eq_current];
    for (uint32_t index = 0; index < count; ++index) {
        uint32_t from = kEqSlots;
        if (was_active) {
            for (uint32_t other = 0; other < now.count; ++other) {
                if (now.band_of[other] == next.band_of[index]) {
                    from = other;
                }
            }
        }
        for (uint32_t channel = 0; channel < kEqChannels; ++channel) {
            next.z1[channel][index] = from < kEqSlots ? now.z1[channel][from] : 0.0;
            next.z2[channel][index] = from < kEqSlots ? now.z2[channel][from] : 0.0;
        }
    }
    strip->eq_current = 1 - strip->eq_current;
    strip->eq_mix.current = 0.0f;
    sc_gain_ramp_set_target(&strip->eq_mix, 1.0f, fade_frames);
}

// Forgets what the filters remember. For when the sound was interrupted:
// what they hold then is the tail of something that ended a while ago, and
// would come out at the start of whatever plays next.
void ForgetEq(sc_strip *strip) SC_REALTIME {
    for (EqBank &bank : strip->eq) {
        if (!bank.active) {
            continue;
        }
        for (uint32_t channel = 0; channel < kEqChannels; ++channel) {
            for (uint32_t index = 0; index < kEqSlots; ++index) {
                bank.z1[channel][index] = 0.0;
                bank.z2[channel][index] = 0.0;
            }
        }
    }
}

// Once a sound has died away, makes what the filters remember of it exactly
// nothing, so that silence in is silence out.
void SettleEq(sc_strip *strip) SC_REALTIME {
    for (EqBank &bank : strip->eq) {
        if (!bank.active) {
            continue;
        }
        for (uint32_t channel = 0; channel < kEqChannels; ++channel) {
            for (uint32_t index = 0; index < bank.count; ++index) {
                double &z1 = bank.z1[channel][index];
                double &z2 = bank.z2[channel][index];
                if (z1 < kEqQuiet && z1 > -kEqQuiet && z2 < kEqQuiet && z2 > -kEqQuiet) {
                    z1 = 0.0;
                    z2 = 0.0;
                }
            }
        }
    }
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
    sc_gain_ramp_init(&strip->balance, 0.0f);
    sc_gain_ramp_init(&strip->output_balance, 0.0f);
    sc_gain_ramp_init(&strip->eq_mix, 1.0f);
    for (auto &preamp : strip->eq_preamp) {
        preamp.store(1.0);
    }
    for (auto &band : strip->eq_coefficients) {
        for (auto &value : band) {
            value.store(0.0);
        }
    }
    return strip;
}

void sc_strip_destroy(sc_strip *strip) {
    delete strip->matrix;
    delete strip;
}

void sc_strip_set_input_streams(sc_strip *strip, uint32_t first, uint32_t count) {
    strip->first_stream = first;
    strip->stream_count = count;
}

bool sc_strip_use_matrix(sc_strip *strip) {
    if (strip->matrix == nullptr) {
        strip->matrix = new (std::nothrow) sc::Matrix();
    }
    return strip->matrix != nullptr;
}

void sc_strip_set_matrix(sc_strip *strip, const uint64_t *inputs_of_channel, uint32_t count) {
    if (strip->matrix != nullptr) {
        strip->matrix->Connect(inputs_of_channel, count);
    }
}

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

uint32_t sc_strip_gaps(sc_strip *strip) {
    return strip->gaps.load(std::memory_order_relaxed);
}

void sc_strip_read_meter(sc_strip *strip, sc_strip_meter *out) {
    out->input_peak = strip->meter_input_peak.exchange(0.0f, std::memory_order_relaxed);
    out->output_peak = strip->meter_output_peak.exchange(0.0f, std::memory_order_relaxed);
    out->limiter_reduction = strip->meter_limiter_low.exchange(1.0f, std::memory_order_relaxed);
}

void sc_strip_process(sc_strip *strip, const float *in, uint32_t in_channels,
                      float *out, uint32_t out_channels,
                      uint32_t frames) SC_REALTIME {
    const auto ramp_frames = static_cast<uint32_t>(strip->sample_rate * kRampSeconds);
    const float wanted = strip->target_gain.load(std::memory_order_relaxed);
    if (wanted != strip->ramp.target) {
        sc_gain_ramp_set_target(&strip->ramp, wanted, ramp_frames);
    }
    const float wanted_balance = strip->target_balance.load(std::memory_order_relaxed);
    if (wanted_balance != strip->balance.target) {
        sc_gain_ramp_set_target(&strip->balance, wanted_balance, ramp_frames);
    }
    const float wanted_output_balance = strip->target_output_balance.load(std::memory_order_relaxed);
    if (wanted_output_balance != strip->output_balance.target) {
        sc_gain_ramp_set_target(&strip->output_balance, wanted_output_balance, ramp_frames);
    }
    if (strip->eq_mix.remaining == 0) {
        AdoptEq(strip, ramp_frames);
    }

    const bool has_input = in != nullptr && in_channels > 0;
    if (!has_input) {
        ForgetEq(strip);
    }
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

        sc_gain_ramp &balance = strip->balance;
        if (balance.remaining > 0) {
            balance.current += balance.step;
            if (--balance.remaining == 0) {
                balance.current = balance.target;
            }
        }
        sc_gain_ramp &output_balance = strip->output_balance;
        if (output_balance.remaining > 0) {
            output_balance.current += output_balance.step;
            if (--output_balance.remaining == 0) {
                output_balance.current = output_balance.target;
            }
        }
        // Leaning to one side turns the other side down and nothing up. The
        // app's own balance and its output's each do that; together they
        // multiply.
        const bool balanced = out_channels >= 2 && (balance.current != 0.0f || output_balance.current != 0.0f);
        const float left = (balance.current > 0.0f ? 1.0f - balance.current : 1.0f)
            * (output_balance.current > 0.0f ? 1.0f - output_balance.current : 1.0f);
        const float right = (balance.current < 0.0f ? 1.0f + balance.current : 1.0f)
            * (output_balance.current < 0.0f ? 1.0f + output_balance.current : 1.0f);

        sc_gain_ramp &mix = strip->eq_mix;
        const bool fading = mix.remaining > 0;
        if (fading) {
            mix.current += mix.step;
            if (--mix.remaining == 0) {
                mix.current = mix.target;
            }
        }
        EqBank &bank = strip->eq[strip->eq_current];
        EqBank &previous = strip->eq[1 - strip->eq_current];
        const bool equalized = bank.active || fading;

        // First what each channel sounds like before the volume, written
        // straight to the output; then the volume over all of them.
        float frame_peak = 0.0f;
        for (uint32_t channel = 0; channel < out_channels; ++channel) {
            float sample = 0.0f;
            if (has_input) {
                sample = InputSample(in, in_channels, out_channels, frame, channel, guard_hits);
                const float magnitude = Magnitude(sample);
                if (magnitude > input_peak) {
                    input_peak = magnitude;
                }
                if (equalized && channel < kEqChannels) {
                    float shaped = bank.active ? RunBank(bank, channel, sample) : sample;
                    if (fading) {
                        const float before = previous.active ? RunBank(previous, channel, sample) : sample;
                        shaped = before + (shaped - before) * mix.current;
                    }
                    sample = shaped;
                }
                if (balanced && channel < 2) {
                    sample *= channel == 0 ? left : right;
                }
            }
            const float magnitude = Magnitude(sample);
            if (magnitude > frame_peak) {
                frame_peak = magnitude;
            }
            out[frame * out_channels + channel] = sample;
        }

        // At or below unity with no equaliser, and with the limiter at rest,
        // this whole block is skipped and the strip is the plain gain it
        // always was. A boosted band can pass full scale at any volume, so
        // with the equaliser in the path the limiter always looks.
        // Channels that meet in a matrix can pass it as well; what is below
        // full scale anyway is left exactly as it is.
        const bool guarding = gain > 1.0f || equalized
            || (strip->matrix != nullptr && frame_peak * gain > 1.0f);
        if (guarding || strip->limiter_gain < 1.0f) {
            const float loudest = guarding ? frame_peak * gain : 0.0f;
            const float needed = loudest > SC_LIMITER_CEILING ? SC_LIMITER_CEILING / loudest : 1.0f;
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
            float &sample = out[frame * out_channels + channel];
            sample *= gain;
            const float magnitude = Magnitude(sample);
            if (magnitude > output_peak) {
                output_peak = magnitude;
            }
        }
    }
    SettleEq(strip);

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

namespace {

// A cycle of a strip with a matrix: piece by piece through the matrix, and
// each piece through the strip.
void ProcessMatrix(sc_strip *strip, const AudioBufferList *input, float *out, uint32_t out_channels,
                   uint32_t out_frames) SC_REALTIME {
    sc::Matrix &matrix = *strip->matrix;
    const uint32_t in_frames = matrix.Take(input, strip->first_stream, strip->stream_count);
    matrix.Adopt(static_cast<uint32_t>(strip->sample_rate * kRampSeconds));
    const uint32_t used = out_channels < SC_MATRIX_CHANNELS ? out_channels : SC_MATRIX_CHANNELS;
    const uint32_t rendered = in_frames < out_frames ? in_frames : out_frames;
    float peak = 0.0f;
    uint32_t guard_hits = 0;
    for (uint32_t done = 0; done < rendered;) {
        const uint32_t left = rendered - done;
        const uint32_t piece = left < sc::Matrix::kPiece ? left : sc::Matrix::kPiece;
        const float *mixed = matrix.Render(done, piece, used, peak, guard_hits);
        sc_strip_process(strip, mixed, used, out + done * out_channels, out_channels, piece);
        done += piece;
    }
    if (rendered < out_frames) {
        sc_strip_process(strip, nullptr, 0, out + rendered * out_channels, out_channels, out_frames - rendered);
    }
    RaisePeak(strip->input_peak, peak);
    RaisePeak(strip->meter_input_peak, peak);
    if (guard_hits > 0) {
        strip->nan_guard_hits.fetch_add(guard_hits, std::memory_order_relaxed);
    }
}

} // namespace

OSStatus sc_strip_ioproc(AudioObjectID, const AudioTimeStamp *,
                         const AudioBufferList *input, const AudioTimeStamp *,
                         AudioBufferList *output, const AudioTimeStamp *output_time,
                         void *client) SC_REALTIME {
    auto *strip = static_cast<sc_strip *>(client);
    if (strip == nullptr) {
        return 0;
    }

    const float *in = nullptr;
    uint32_t in_channels = 0;
    uint32_t in_frames = 0;
    if (strip->matrix == nullptr && input != nullptr && input->mNumberBuffers > strip->first_stream) {
        const AudioBuffer &buffer = input->mBuffers[strip->first_stream];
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
        // While nothing plays the system stops calling. A cycle that does
        // not follow on from the one before, by the device's own clock,
        // starts with the filters empty.
        if (output_time != nullptr && (output_time->mFlags & kAudioTimeStampSampleTimeValid) != 0) {
            const double began = output_time->mSampleTime;
            const double late = began - strip->next_sample_time;
            if (strip->has_sample_time && !(late < kGapSeconds * strip->sample_rate && late > -kGapSeconds * strip->sample_rate)) {
                ForgetEq(strip);
                strip->gaps.fetch_add(1, std::memory_order_relaxed);
            }
            strip->next_sample_time = began + static_cast<double>(out_frames);
            strip->has_sample_time = true;
        }
        if (strip->matrix != nullptr) {
            ProcessMatrix(strip, input, out, out_channels, out_frames);
        } else {
            const uint32_t rendered = in != nullptr && in_frames < out_frames ? in_frames : out_frames;
            sc_strip_process(strip, in, in_channels, out, out_channels, rendered);
            for (uint32_t i = rendered * out_channels; i < out_frames * out_channels; ++i) {
                out[i] = 0.0f;
            }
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

float sc_eq_band_frequency(uint32_t band) {
    return band < SC_EQ_BANDS ? 31.25f * static_cast<float>(1u << band) : 0.0f;
}

namespace {

// One stage's filters and preamp, handed to the IO thread together with the
// other stages', which stay as they are. `filter(index, out)` makes the
// stage's filter of that index, or says that there is none.
template <typename Filter>
void SetStage(sc_strip *strip, uint32_t stage, uint32_t first, uint32_t slots, double preamp, Filter filter) {
    const uint32_t sequence = strip->eq_seq.load();
    strip->eq_seq.store(sequence + 1); // odd: being written
    uint64_t mask = strip->eq_mask.load() & ~(((uint64_t{1} << slots) - 1) << first);
    for (uint32_t index = 0; index < slots; ++index) {
        EqBand made;
        if (!filter(index, made)) {
            continue;
        }
        const uint32_t slot = first + index;
        mask |= uint64_t{1} << slot;
        strip->eq_coefficients[slot][0].store(made.b0);
        strip->eq_coefficients[slot][1].store(made.b1);
        strip->eq_coefficients[slot][2].store(made.b2);
        strip->eq_coefficients[slot][3].store(made.a1);
        strip->eq_coefficients[slot][4].store(made.a2);
    }
    strip->eq_mask.store(mask);
    strip->eq_preamp[stage].store(preamp);
    strip->eq_seq.store(sequence + 2);
}

void SetEqStage(sc_strip *strip, uint32_t stage, const float gains_db[SC_EQ_BANDS], float preamp_db) {
    SetStage(strip, stage, stage * SC_EQ_BANDS, SC_EQ_BANDS, std::pow(10.0, CleanDecibels(preamp_db) / 20.0),
             [&](uint32_t band, EqBand &out) {
                 return BandFilter(band, CleanDecibels(gains_db[band]), strip->sample_rate, out);
             });
}

float CleanBalance(float balance) {
    if (!(balance == balance)) {
        return 0.0f;
    }
    if (balance > 1.0f) {
        return 1.0f;
    }
    return balance < -1.0f ? -1.0f : balance;
}

} // namespace

void sc_strip_set_eq(sc_strip *strip, const float gains_db[SC_EQ_BANDS], float preamp_db) {
    SetEqStage(strip, kEqOwnStage, gains_db, preamp_db);
}

void sc_strip_set_output_eq(sc_strip *strip, const float gains_db[SC_EQ_BANDS], float preamp_db) {
    SetEqStage(strip, kEqOutputStage, gains_db, preamp_db);
}

void sc_strip_set_correction(sc_strip *strip, const sc_filter *filters, uint32_t count, float preamp_db) {
    SetStage(strip, kEqCorrectionStage, 2 * SC_EQ_BANDS, SC_CORRECTION_FILTERS,
             std::pow(10.0, CleanDecibels(preamp_db, SC_CORRECTION_MAX_DB) / 20.0),
             [&](uint32_t index, EqBand &out) {
                 return filters != nullptr && index < count && CorrectionFilter(filters[index], strip->sample_rate, out);
             });
}

float sc_correction_response(const sc_filter *filters, uint32_t count, float preamp_db,
                             double sample_rate, double frequency) {
    double response = std::pow(10.0, CleanDecibels(preamp_db, SC_CORRECTION_MAX_DB) / 20.0);
    if (!(sample_rate >= 1.0) || !(frequency > 0.0) || frequency >= sample_rate / 2.0 || filters == nullptr) {
        return static_cast<float>(response);
    }
    for (uint32_t index = 0; index < count && index < SC_CORRECTION_FILTERS; ++index) {
        EqBand filter;
        if (CorrectionFilter(filters[index], sample_rate, filter)) {
            response *= FilterResponse(filter, 2.0 * kPi * frequency / sample_rate);
        }
    }
    return static_cast<float>(response);
}

float sc_eq_response(const float gains_db[SC_EQ_BANDS], float preamp_db,
                     double sample_rate, double frequency) {
    double response = std::pow(10.0, CleanDecibels(preamp_db) / 20.0);
    if (!(sample_rate >= 1.0) || !(frequency > 0.0) || frequency >= sample_rate / 2.0) {
        return static_cast<float>(response);
    }
    for (uint32_t band = 0; band < SC_EQ_BANDS; ++band) {
        EqBand filter;
        if (BandFilter(band, CleanDecibels(gains_db[band]), sample_rate, filter)) {
            response *= FilterResponse(filter, 2.0 * kPi * frequency / sample_rate);
        }
    }
    return static_cast<float>(response);
}

void sc_strip_set_balance(sc_strip *strip, float balance) {
    strip->target_balance.store(CleanBalance(balance), std::memory_order_relaxed);
}

void sc_strip_set_output_balance(sc_strip *strip, float balance) {
    strip->target_output_balance.store(CleanBalance(balance), std::memory_order_relaxed);
}
