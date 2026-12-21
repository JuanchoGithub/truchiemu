#!/usr/bin/env python3
"""Generates the TV Mode interface sounds (Features/TVMode).

Everything is synthesized: short sine blips for the movement/confirm ticks,
filtered-noise whooshes for the +/-5 and +/-10 page flights. Output is
16-bit 44.1 kHz mono WAV written to TruchiEmu/Resources/Sounds/TVMode/.

The resources build phase flattens the bundle, so the `tvui_` filenames
must stay unique (see AGENTS.md). Rerun this script after tweaking the
parameters below, then rebuild the app — no project.yml change needed.

Playback levels are set per sound in TVModeSoundPlayer.swift, not here;
the files are normalized to a common peak.
"""

import math
import os
import random
import struct
import wave

SR = 44100
OUT_DIR = os.path.normpath(
    os.path.join(os.path.dirname(__file__), "..", "TruchiEmu", "Resources", "Sounds", "TVMode")
)


def blip(f_start, f_end, dur, harmonics=((2, 0.35),), decay=0.014, gain=0.8):
    """A short sine blip with a pitch sweep, optional harmonics and an
    exponential decay. 2 ms attack and a 3 ms tail fade keep it click-free."""
    n = int(dur * SR)
    out = []
    phase = 0.0
    for i in range(n):
        t = i / SR
        f = f_start + (f_end - f_start) * (t / dur)
        phase += 2.0 * math.pi * f / SR
        s = math.sin(phase)
        for mult, amp in harmonics:
            s += amp * math.sin(mult * phase)
        env = min(1.0, t / 0.002) * math.exp(-t / decay)
        env *= min(1.0, (n - i) / (0.003 * SR))
        out.append(s * env * gain)
    return out


def whoosh(dur, lp_start, lp_end, tone=(300.0, 700.0), noise_gain=0.5, tone_gain=0.22, seed=7):
    """Filtered-noise swell with a quiet rising sine underneath. The one-pole
    lowpass cutoff rises through the whoosh so it opens up as it plays."""
    n = int(dur * SR)
    rng = random.Random(seed)
    out = []
    lp = 0.0
    phase = 0.0
    for i in range(n):
        t = i / SR
        k = t / dur
        alpha = lp_start + (lp_end - lp_start) * k
        lp += alpha * (rng.uniform(-1.0, 1.0) - lp)
        amp = math.sin(math.pi * k) ** 1.4
        f = tone[0] + (tone[1] - tone[0]) * k
        phase += 2.0 * math.pi * f / SR
        s = lp * amp * noise_gain + math.sin(phase) * amp * tone_gain
        s *= min(1.0, (n - i) / (0.004 * SR))
        out.append(s)
    return out


def concat(*parts):
    out = []
    for p in parts:
        out.extend(p)
    return out


def write_wav(name, samples, gain=1.0):
    peak = max(1e-9, max(abs(s) for s in samples))
    norm = gain / peak
    path = os.path.join(OUT_DIR, name)
    with wave.open(path, "w") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes(
            b"".join(
                struct.pack("<h", int(max(-1.0, min(1.0, s * norm)) * 32767.0))
                for s in samples
            )
        )
    print("%s: %d ms, %d bytes" % (name, round(len(samples) / SR * 1000), os.path.getsize(path)))


def main():
    os.makedirs(OUT_DIR, exist_ok=True)

    # Systems rail: soft, woody tick.
    write_wav(
        "tvui_move_system.wav",
        blip(500, 440, 0.055, harmonics=((2, 0.4), (3, 0.12)), decay=0.013, gain=0.8),
    )
    # Games row: lighter, brighter tick.
    write_wav(
        "tvui_move_game.wav",
        blip(760, 690, 0.045, harmonics=((2, 0.3),), decay=0.010, gain=0.75),
    )
    # L1/R1 (+/-5): quick whoosh.
    write_wav(
        "tvui_page5.wav",
        whoosh(0.17, 0.03, 0.22, tone=(340, 640), noise_gain=0.55, tone_gain=0.20),
    )
    # L2/R2 (+/-10): low thump into a longer, bigger whoosh.
    write_wav(
        "tvui_page10.wav",
        concat(
            blip(150, 120, 0.05, harmonics=(), decay=0.02, gain=0.5),
            whoosh(0.26, 0.02, 0.30, tone=(280, 820), noise_gain=0.6, tone_gain=0.24, seed=11),
        ),
    )
    # A / Enter: rising two-tone confirm.
    write_wav(
        "tvui_select.wav",
        concat(
            blip(660, 660, 0.06, harmonics=((2, 0.25),), decay=0.02, gain=0.7),
            blip(990, 990, 0.12, harmonics=((2, 0.25),), decay=0.045, gain=0.8),
        ),
    )
    # B / Esc: falling two-tone.
    write_wav(
        "tvui_cancel.wav",
        concat(
            blip(990, 990, 0.055, harmonics=((2, 0.25),), decay=0.02, gain=0.7),
            blip(640, 600, 0.13, harmonics=((2, 0.25),), decay=0.05, gain=0.75),
        ),
    )


if __name__ == "__main__":
    main()
