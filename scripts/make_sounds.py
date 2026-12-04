#!/usr/bin/env python3
"""Synthesizes Pluck's capture sounds (Resources/Sounds/*.caf). Every sound is made here from
oscillators and noise, nothing recorded, so they are all Pluck's own.

    python3 scripts/make_sounds.py [--out Resources/Sounds] [--plots DIR]

Needs numpy and scipy; afconvert (part of macOS) writes the .caf files. --plots also writes a
waveform + spectrogram PNG per sound (needs Pillow).

Each sound is under 0.4 s, is normalized to -3 dBFS peak, then trimmed so its loudness (RMS of its
loudest 50 ms) sits 3 dB under macOS's Pop, which is what Pluck played before; it fades in over
2 ms and out over 12 ms, so it never clicks at either end.
"""
import argparse
import os
import subprocess
import sys
import tempfile
import wave

import numpy as np
from scipy import signal

RATE = 44100
PEAK_DB = -3.0
SEED = 20261204  # the same sounds on every run


def seconds(n):
    return int(round(n * RATE))


def bandpass(x, low, high, order=2):
    sos = signal.butter(order, [low, high], btype="bandpass", fs=RATE, output="sos")
    return signal.sosfilt(sos, x)


def resonator(x, freq, q):
    """A two-pole peak filter at `freq`: rings like a small struck body."""
    b, a = signal.iirpeak(freq, q, fs=RATE)
    return signal.lfilter(b, a, x)


def fade(x, fade_in=0.002, fade_out=0.012):
    x = x.copy()
    n_in, n_out = seconds(fade_in), seconds(fade_out)
    x[:n_in] *= np.sin(np.linspace(0, np.pi / 2, n_in)) ** 2
    x[-n_out:] *= np.cos(np.linspace(0, np.pi / 2, n_out)) ** 2
    return x


def pink(n, rng):
    """Pink noise: white noise shaped to 1/f in the frequency domain."""
    spectrum = np.fft.rfft(rng.standard_normal(n))
    f = np.fft.rfftfreq(n, 1 / RATE)
    f[0] = f[1]
    return np.fft.irfft(spectrum / np.sqrt(f), n)


def one_cluck(f_start, f_end, length, level):
    """A glottal pulse train with a falling pitch through three formants (about 700, 1400, 2500 Hz)."""
    n = seconds(length)
    t = np.arange(n) / RATE
    f0 = np.geomspace(f_start, f_end, n)
    phase = np.cumsum(f0) / RATE
    # Narrow pulses once per period (the folds snapping shut), softened a little.
    pulses = np.maximum(0, np.cos(2 * np.pi * phase)) ** 12
    source = np.diff(pulses, prepend=0)
    voiced = (resonator(source, 700, 4) + 0.65 * resonator(source, 1400, 5) + 0.3 * resonator(source, 2500, 6))
    envelope = (1 - np.exp(-t / 0.004)) * np.exp(-t / (length * 0.38))
    # Each cluck ends at zero: the resonators are still ringing when the pulse train stops.
    return fade(level * voiced * envelope, fade_in=0.001, fade_out=0.02)


def cluck(rng):
    """Two short clucks, the second lower and softer."""
    out = np.zeros(seconds(0.3))
    first = one_cluck(430, 330, 0.085, 1.0)
    second = one_cluck(390, 290, 0.08, 0.7)
    out[: len(first)] += first
    start = seconds(0.125)
    out[start: start + len(second)] += second
    return out


def pluck(rng):
    """A quick "tk" of band-passed noise with a tiny pitched Karplus-Strong tail."""
    n = seconds(0.2)
    out = np.zeros(n)
    tick = bandpass(rng.standard_normal(seconds(0.006)), 2200, 6500) * np.hanning(seconds(0.006))
    out[: len(tick)] += 1.0 * tick
    # Karplus-Strong: a noise burst circulating through a delay line with a gentle low-pass.
    period = int(RATE / 1180)
    line = bandpass(rng.standard_normal(period), 800, 5000)
    tail = np.zeros(seconds(0.16))
    for i in range(len(tail)):
        tail[i] = line[i % period]
        line[i % period] = 0.5 * (line[i % period] + line[(i + 1) % period]) * 0.986
    tail *= np.exp(-np.arange(len(tail)) / RATE / 0.035)
    start = seconds(0.002)
    out[start: start + len(tail)] += 0.5 * tail
    return out


def feather(rng):
    """Soft, airy flutter: band-passed pink noise that swells and falls, fluttering at ~16 Hz."""
    n = seconds(0.3)
    t = np.arange(n) / RATE
    air = bandpass(pink(n, rng), 1200, 7000, order=3)
    swell = np.where(t < 0.09, np.sin(np.pi / 2 * t / 0.09) ** 2, np.exp(-(t - 0.09) / 0.06))
    flutter = 1 - 0.38 * (0.5 + 0.5 * np.sin(2 * np.pi * 16 * t + np.pi / 2))
    return air * swell * flutter


def peck(rng):
    """A light beak tap on wood: a click ringing two small body resonances, then a softer echo tap."""
    n = seconds(0.18)
    out = np.zeros(n)

    def tap(level):
        click = np.zeros(seconds(0.06))
        click[: seconds(0.0012)] = rng.standard_normal(seconds(0.0012)) * np.hanning(seconds(0.0012))
        body = resonator(click, 2300, 14) + 0.6 * resonator(click, 3400, 10) + 0.25 * resonator(click, 1150, 6)
        return level * body * np.exp(-np.arange(len(click)) / RATE / 0.012)

    first, second = tap(1.0), tap(0.42)
    out[: len(first)] += first
    start = seconds(0.075)
    out[start: start + len(second)] += second
    return out


SOUNDS = {"cluck": cluck, "pluck": pluck, "feather": feather, "peck": peck}


def rms_db(x):
    """Loudness: the RMS of the loudest 50 ms (Pop's file is mostly silence, so a whole-file RMS
    would say little)."""
    n = seconds(0.05)
    windows = [x[i: i + n] for i in range(0, max(1, len(x) - n), n // 4)]
    return 20 * np.log10(max(np.sqrt(np.mean(w ** 2)) for w in windows) + 1e-12)


def pop_rms_db():
    """Loudness of macOS's Pop, read through afconvert. None when it isn't there."""
    source = "/System/Library/Sounds/Pop.aiff"
    if not os.path.exists(source):
        return None
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, "pop.wav")
        subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16", source, path], check=True)
        data, rate = read_wav(path)
        return rms_db(data) if rate == RATE else rms_db_at(data, rate)


def rms_db_at(x, rate):
    n = int(rate * 0.05)
    windows = [x[i: i + n] for i in range(0, max(1, len(x) - n), n // 4)]
    return 20 * np.log10(max(np.sqrt(np.mean(w ** 2)) for w in windows) + 1e-12)


def read_wav(path):
    with wave.open(path) as w:
        data = np.frombuffer(w.readframes(w.getnframes()), dtype="<i2").astype(float) / 32768
        if w.getnchannels() > 1:
            data = data.reshape(-1, w.getnchannels()).mean(axis=1)
        return data, w.getframerate()


def write_caf(x, path):
    pcm = np.clip(np.round(x * 32767), -32768, 32767).astype("<i2")
    with tempfile.TemporaryDirectory() as tmp:
        wav = os.path.join(tmp, "sound.wav")
        with wave.open(wav, "wb") as w:
            w.setnchannels(1)
            w.setsampwidth(2)
            w.setframerate(RATE)
            w.writeframes(pcm.tobytes())
        subprocess.run(["afconvert", "-f", "caff", "-d", "LEI16", wav, path], check=True)


def plot(name, x, path):
    from PIL import Image, ImageDraw

    width, wave_h, spec_h = 900, 160, 260
    image = Image.new("RGB", (width, wave_h + spec_h + 30), (250, 250, 250))
    draw = ImageDraw.Draw(image)
    draw.text((8, 4), f"{name}  {len(x) / RATE * 1000:.0f} ms  peak {20 * np.log10(np.abs(x).max()):.1f} dBFS  rms {rms_db(x):.1f} dB", fill=(0, 0, 0))
    mid = 20 + wave_h // 2
    columns = np.array_split(x, width)
    for i, column in enumerate(columns):
        top, bottom = column.max(), column.min()
        draw.line([(i, mid - top * wave_h / 2), (i, mid - bottom * wave_h / 2)], fill=(229, 83, 26))
    draw.line([(0, mid + wave_h // 2 * 0.708), (width, mid + wave_h // 2 * 0.708)], fill=(200, 200, 200))
    f, _, s = signal.spectrogram(x, RATE, nperseg=512, noverlap=448)
    keep = f <= 10000
    s = 10 * np.log10(s[keep] + 1e-12)
    s = np.clip((s - (s.max() - 70)) / 70, 0, 1)
    spec = Image.fromarray(np.uint8(255 * (1 - s[::-1]))).resize((width, spec_h))
    image.paste(spec.convert("RGB"), (0, wave_h + 30))
    draw.text((8, wave_h + 32), "0–10 kHz", fill=(0, 0, 0))
    image.save(path)


def main():
    parser = argparse.ArgumentParser()
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    parser.add_argument("--out", default=os.path.join(root, "Resources", "Sounds"))
    parser.add_argument("--plots")
    args = parser.parse_args()
    os.makedirs(args.out, exist_ok=True)
    pop = pop_rms_db()
    for name, make in SOUNDS.items():
        rng = np.random.default_rng(SEED + sum(map(ord, name)))
        x = fade(make(rng))
        assert len(x) / RATE < 0.4, name
        x *= 10 ** (PEAK_DB / 20) / np.abs(x).max()
        # Never louder than Pop: 3 dB under its RMS, or quieter.
        if pop is not None and rms_db(x) > pop - 3:
            x *= 10 ** ((pop - 3 - rms_db(x)) / 20)
        path = os.path.join(args.out, f"{name}.caf")
        write_caf(x, path)
        print(f"{path}  {len(x) / RATE * 1000:.0f} ms  peak {20 * np.log10(np.abs(x).max()):.1f} dBFS  rms {rms_db(x):.1f} dB"
              + (f"  (Pop {pop:.1f} dB)" if pop is not None else ""))
        if args.plots:
            os.makedirs(args.plots, exist_ok=True)
            plot(name, x, os.path.join(args.plots, f"sound-{name}.png"))


if __name__ == "__main__":
    sys.exit(main())
