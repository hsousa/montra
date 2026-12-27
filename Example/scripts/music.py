#!/usr/bin/env python3
"""Makes screenshots/assets/garden.m4a, the music of the example's video. Written for montra, so it is free to use like the rest.
Plucked notes over a soft chord, 12 seconds. Needs only Python and macOS' afconvert."""
import array, math, os, subprocess, sys, tempfile, wave

RATE, BEAT = 44100, 60 / 100
CHORDS = [(48, 55, 64, 67, 71), (45, 52, 60, 64, 67), (41, 48, 57, 60, 64), (43, 50, 59, 62, 69), (48, 55, 64, 67, 72)]
PATTERN = [0, 2, 3, 4, 3, 2, 4, 3]
left, right = array.array("d", bytes(8 * RATE * 12)), array.array("d", bytes(8 * RATE * 12))


def play(note, start, length, level, side, attack, decay, tones):
    pitch = 440 * 2 ** ((note - 69) / 12)
    first = int(start * RATE)
    for index in range(min(int(length * RATE), len(left) - first)):
        time = index / RATE
        shape = min(1, time / attack) * math.exp(-time * decay) * min(1, (length - time) / 0.05)
        value = level * shape * sum(share * math.exp(-time * decay * (n - 1)) * math.sin(2 * math.pi * pitch * n * time) for n, share in tones)
        left[first + index] += value * (1 - side)
        right[first + index] += value * (1 + side)


for bar, chord in enumerate(CHORDS):
    start = bar * 4 * BEAT
    for number, note in enumerate(chord[:4]):
        play(note, start, 4 * BEAT + 0.4, 0.035, (number - 1.5) * 0.3, 0.5, 0.25, [(1, 1), (2, 0.25)])
    last = bar == len(CHORDS) - 1
    for step, tone in enumerate(PATTERN[:1] if last else PATTERN):
        play(chord[tone] + 12, start + step * BEAT / 2, 1.8, 0.16, 0.35 * (-1) ** step, 0.004, 3.2, [(1, 1), (2, 0.35), (3, 0.12)])

peak = max(max(map(abs, left)), max(map(abs, right)))
data = array.array("h", (int(side[index] / peak * 0.8 * 32767) for index in range(len(left)) for side in (left, right)))
target = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../screenshots/assets/garden.m4a")
with tempfile.TemporaryDirectory() as folder:
    path = os.path.join(folder, "garden.wav")
    with wave.open(path, "wb") as file:
        file.setnchannels(2); file.setsampwidth(2); file.setframerate(RATE)
        file.writeframes((data if sys.byteorder == "little" else data.byteswap() or data).tobytes())
    subprocess.run(["afconvert", "-f", "m4af", "-d", "aac", "-b", "128000", path, target], check=True)
