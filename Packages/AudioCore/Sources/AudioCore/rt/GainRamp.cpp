#include "AudioCore/sc_core.h"

uint32_t sc_core_abi_version(void) { return 4; }

void sc_gain_ramp_init(sc_gain_ramp *ramp, float initial_gain) {
    ramp->current = initial_gain;
    ramp->target = initial_gain;
    ramp->step = 0.0f;
    ramp->remaining = 0;
}

void sc_gain_ramp_set_target(sc_gain_ramp *ramp, float target_gain,
                             uint32_t ramp_frames) SC_REALTIME {
    ramp->target = target_gain;
    if (ramp_frames == 0) {
        ramp->current = target_gain;
        ramp->step = 0.0f;
        ramp->remaining = 0;
        return;
    }
    ramp->step = (target_gain - ramp->current) / static_cast<float>(ramp_frames);
    ramp->remaining = ramp_frames;
}

void sc_gain_ramp_process(sc_gain_ramp *ramp, float *interleaved,
                          uint32_t frames, uint32_t channels) SC_REALTIME {
    float *sample = interleaved;
    for (uint32_t frame = 0; frame < frames; ++frame) {
        if (ramp->remaining > 0) {
            ramp->current += ramp->step;
            if (--ramp->remaining == 0) {
                // Land exactly on the target so unity gain is bit-exact.
                ramp->current = ramp->target;
            }
        }
        const float gain = ramp->current;
        for (uint32_t channel = 0; channel < channels; ++channel) {
            *sample++ *= gain;
        }
    }
}
