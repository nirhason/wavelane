// sc_core.h — the C ABI between the Swift control plane and the realtime core.
//
// Rules for everything declared SC_REALTIME:
//   no locks, no allocation, no Swift/Objective-C, no logging, no syscalls.
#ifndef SC_CORE_H
#define SC_CORE_H

#include <CoreAudio/AudioHardware.h>
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
#define SC_REALTIME [[clang::nonblocking]]
extern "C" {
#else
#define SC_REALTIME
#endif

// Pointers are non-null unless marked otherwise.
#pragma clang assume_nonnull begin

/// Bumped whenever the ABI below changes incompatibly.
uint32_t sc_core_abi_version(void);

/// A gain that glides linearly to its target so volume changes never click.
typedef struct sc_gain_ramp {
    float current;
    float target;
    float step;      // per-frame increment while ramping
    uint32_t remaining; // frames left in the current ramp
} sc_gain_ramp;

/// Not realtime: call from the control side before IO starts.
void sc_gain_ramp_init(sc_gain_ramp *ramp, float initial_gain);

/// Realtime-safe: retarget the ramp over `ramp_frames` frames (0 = jump).
void sc_gain_ramp_set_target(sc_gain_ramp *ramp, float target_gain,
                             uint32_t ramp_frames) SC_REALTIME;

/// Realtime-safe: apply the ramp in place to an interleaved buffer.
void sc_gain_ramp_process(sc_gain_ramp *ramp, float *interleaved,
                          uint32_t frames, uint32_t channels) SC_REALTIME;

// ---------------------------------------------------------------------------
// Strip: one stream of audio with a gain, a limiter for gains above 1, a NaN
// guard and meters. It is the whole realtime path of a session: tap in,
// device out.

typedef struct sc_strip sc_strip;

/// The largest gain a strip takes: 400%.
#define SC_STRIP_MAX_GAIN 4.0f

/// With a gain above 1 no sample leaves the strip louder than this.
#define SC_LIMITER_CEILING 0.98f

typedef struct sc_strip_stats {
    uint64_t callbacks;      // IO cycles processed; the watchdog's heartbeat
    uint64_t frames;
    float input_peak;        // peak since the previous read, then reset
    float output_peak;
    uint32_t nan_guard_hits; // samples replaced because they were NaN or Inf
    float limiter_reduction; // lowest limiter gain since the previous read; 1 = it never acted
} sc_strip_stats;

/// What a level meter draws. Kept apart from the stats so that the meter's
/// reader and the watchdog never take each other's peaks.
typedef struct sc_strip_meter {
    float input_peak;        // what came in, before the gain; peak since the previous read
    float output_peak;       // what went out; 0 for a strip that renders nothing
    float limiter_reduction; // lowest limiter gain since the previous read
} sc_strip_meter;

/// Not realtime. A new strip has gain 1.0.
sc_strip *_Nullable sc_strip_create(double sample_rate);

/// Not realtime. Call only after the IOProc using this strip has been stopped
/// and destroyed.
void sc_strip_destroy(sc_strip *strip);

/// The most channels a matrix takes in, and gives out.
#define SC_MATRIX_CHANNELS 64

/// Not realtime, before IO starts. Which of the device's input streams are
/// the strip's own: `count` of them from `first` on. A new strip reads the
/// first one. Without a matrix only the first of them is read.
void sc_strip_set_input_streams(sc_strip *strip, uint32_t first, uint32_t count);

/// Not realtime, before IO starts. Puts a matrix of connections in front of
/// the strip: what comes in on its streams, all their channels counted
/// through, goes to the output channels it is connected to. Nothing is
/// connected yet. False when there is no memory for it.
bool sc_strip_use_matrix(sc_strip *strip);

/// Any one control thread. For each output channel, which input channels go
/// to it: bit n for channel n. Channels that meet are added. Rows beyond
/// `count` are not connected. Before the first cycle it counts at once;
/// after that a connection is made or broken over 10 ms.
void sc_strip_set_matrix(sc_strip *strip, const uint64_t *inputs_of_channel, uint32_t count);

/// Any thread. Takes effect on the next IO cycle, with a 10 ms ramp. The gain
/// is held to 0...SC_STRIP_MAX_GAIN; a value that is not a number means 0.
void sc_strip_set_gain(sc_strip *strip, float gain);

/// Not realtime. Call only while no IOProc is running on this strip. Sets the
/// gain at once, with no ramp: reset to 0 before starting IO and the first
/// audible cycle fades in from silence.
void sc_strip_reset_gain(sc_strip *strip, float gain);

// --- Equaliser and balance -------------------------------------------------

/// Ten bands, an octave apart, from 31.25 Hz to 16 kHz.
#define SC_EQ_BANDS 10

/// The most a band, or the preamp, raises or lowers: 12 dB either way.
#define SC_EQ_MAX_DB 12.0f

/// The centre frequency of a band in Hz; 0 for a band that does not exist.
float sc_eq_band_frequency(uint32_t band);

/// Any non-realtime thread, one caller at a time. Sets every band's gain in
/// dB, and a plain gain in dB before them. Values are held to
/// ±SC_EQ_MAX_DB; one that is not a number means 0. With everything at 0
/// the equaliser is out of the path altogether and the strip is bit-exact.
/// A change comes in over 10 ms. While the equaliser is in the path the
/// limiter guards the output at any gain, since a boosted band can pass
/// full scale by itself. A band at or above 45% of the sample rate is left
/// out. What the filters remember is dropped when the sound is interrupted:
/// on a cycle with no input, and on a cycle of sc_strip_ioproc that does not
/// follow the one before on the device's clock.
void sc_strip_set_eq(sc_strip *strip, const float gains_db[_Nonnull SC_EQ_BANDS], float preamp_db);

/// The same again, for the output the strip plays to: a second equaliser
/// after the first, with the same bands and the same limits. A strip that
/// stands for one app carries the app's own setting in the first and its
/// output's in the second; a strip that stands for a whole output uses the
/// second alone. Both travel to the audio thread together, so the two
/// setters share the rule of one caller at a time between them.
void sc_strip_set_output_eq(sc_strip *strip, const float gains_db[_Nonnull SC_EQ_BANDS], float preamp_db);

/// The most filters a correction holds.
#define SC_CORRECTION_FILTERS 20

/// The most a filter of a correction, or its preamp, raises or lowers.
#define SC_CORRECTION_MAX_DB 24.0f

typedef enum sc_filter_kind {
    SC_FILTER_PEAK = 0,       // a bump or a dip around the frequency
    SC_FILTER_LOW_SHELF = 1,  // everything below the frequency
    SC_FILTER_HIGH_SHELF = 2, // everything above it
} sc_filter_kind;

/// One filter of a correction, as the Audio EQ Cookbook defines it. A shelf
/// has half its gain at its frequency.
typedef struct sc_filter {
    sc_filter_kind kind;
    float frequency; // Hz
    float gain_db;
    float q;
} sc_filter;

/// A third equaliser after the other two, made of filters placed anywhere:
/// what evens out one model of headphones. It belongs to the output, like
/// the second. Filters beyond SC_CORRECTION_FILTERS are ignored, and so is
/// one that does nothing, has no sense, or sits at or above 45% of the
/// sample rate. Zero filters and a preamp of 0 take it out of the path.
/// Shares the rule of one caller at a time with the two setters above.
void sc_strip_set_correction(sc_strip *strip, const sc_filter *_Nullable filters, uint32_t count, float preamp_db);

/// Pure. What sc_eq_response is for the equaliser, for a correction.
float sc_correction_response(const sc_filter *_Nullable filters, uint32_t count, float preamp_db,
                             double sample_rate, double frequency);

/// Pure. How much the equaliser, set like this, raises or lowers a steady
/// tone of this frequency: 1 means not at all. For drawing the curve.
float sc_eq_response(const float gains_db[_Nonnull SC_EQ_BANDS], float preamp_db,
                     double sample_rate, double frequency);

/// Any thread. -1 is left only, 0 the middle, +1 right only: the other side
/// is turned down in proportion, the side leaned to is left as it is. Acts
/// on the first two channels of an output that has at least two. Takes
/// effect with a 10 ms ramp. A value that is not a number means 0.
void sc_strip_set_balance(sc_strip *strip, float balance);

/// The output's own balance, after the app's: each turns its other side
/// down, and together they multiply.
void sc_strip_set_output_balance(sc_strip *strip, float balance);

/// Any non-realtime thread; lock-free. Peaks reset on read.
void sc_strip_read_stats(sc_strip *strip, sc_strip_stats *out);

/// Any thread; lock-free. How many cycles of sc_strip_ioproc, since the
/// strip was made, did not follow on from the one before by the device's
/// clock. Each one empties the equaliser's filters; while sound plays
/// without a break this stays where it is.
uint32_t sc_strip_gaps(sc_strip *strip);

/// Any non-realtime thread; lock-free. Resets what it read.
void sc_strip_read_meter(sc_strip *strip, sc_strip_meter *out);

/// Realtime-safe. Interleaved buffers. A mono input feeds every output
/// channel; a one-channel output gets the average of the first two input
/// channels; otherwise output channel c takes input channel c, and output
/// channels beyond the input's get silence. A NULL input or zero input
/// channels writes silence.
void sc_strip_process(sc_strip *strip, const float *_Nullable in,
                      uint32_t in_channels,
                      float *out, uint32_t out_channels,
                      uint32_t frames) SC_REALTIME;

/// Realtime-safe. An AudioDeviceIOProc: pass it to AudioDeviceCreateIOProcID
/// with the sc_strip* as client data. Renders the strip's own input streams
/// (the first one, unless told otherwise) into output buffer 0, all of them
/// interleaved Float32, and silences any other output buffer.
/// On a device with no output it only counts and meters the input.
OSStatus sc_strip_ioproc(AudioObjectID device, const AudioTimeStamp *now,
                         const AudioBufferList *input,
                         const AudioTimeStamp *input_time,
                         AudioBufferList *output,
                         const AudioTimeStamp *output_time,
                         void *_Nullable strip) SC_REALTIME;

#pragma clang assume_nonnull end

#ifdef __cplusplus
}
#endif

#endif // SC_CORE_H
