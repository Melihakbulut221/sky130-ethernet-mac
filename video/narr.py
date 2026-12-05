"""Narration of the SKY130 Ethernet MAC video: pronunciation, Kokoro synthesis (cached per sentence), timing.

Voice: Kokoro am_puck, speed 1.04 (the user's choice since 2026-11-28). Every sentence is
synthesised on its own, so each sentence start is known exactly and drives the animation cues. The text and its numbers
live in script.py.
env: TTS_PY = a Python >= 3.10 with kokoro-onnx and soundfile; KOKORO_DIR = folder with the model files.
"""
import hashlib
import json
import os
import re
import subprocess
import wave

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)                       # mpfic_u_28/
TOP = os.path.dirname(ROOT)                        # the projects folder
CACHE = os.path.join(HERE, "tts_cache")
VOICE, SPEED, SR = "am_puck", 1.04, 24000
GAP, SCENE_GAP = 0.30, 0.60
TTS_PY = os.environ.get("TTS_PY", os.path.join(TOP, "pll_sky130", "tools", "tts_venv", "bin", "python"))
KOKORO_DIR = os.environ.get("KOKORO_DIR", os.path.join(TOP, "pll_sky130", "tools", "kokoro"))
TTS_SCRIPT = os.path.join(TOP, "dc_power", "video", "tts_kokoro.py")


import sys  # noqa: E402
sys.path.insert(0, HERE)
from script import FULL, SHORT  # noqa: E402,F401

SAY = [
    (r"(?<=\d),(?=\d{3})", ""),
    (r"\bSRAM\b", "S ram"), (r"\bMII\b", "M I I"), (r"\bMDIO\b", "M D I O"), (r"\bPHY\b", "fie"), (r"\bFIFOs\b", "fie foes"),
    (r"\bFIFO\b", "fie foe"), (r"\bCRC\b", "C R C"), (r"\bGDS\b", "G D S"), (r"\bLibreLane\b", "libre lane"),
    (r"\bGitHub\b", "git hub"), (r"(?<=\d) MHz\b", " megahertz"), (r"(?<=\d) ns\b", " nanoseconds"),
    (r"(?<=\d) nm\b", " nanometer"), (r"\bVerilog\b", "vera log"),
]


def speech(text):
    for pat, rep in SAY:
        text = re.sub(pat, rep, text)
    return re.sub(r"\s+", " ", text).strip()


def sentences(text):
    return [p.strip() for p in re.split(r"(?<=[.!?])\s+(?=[A-Z0-9])", text.strip()) if p.strip()]


def wav_path(sentence):
    key = hashlib.sha1(f"{VOICE}|{SPEED}|{speech(sentence)}".encode()).hexdigest()[:16]
    return os.path.join(CACHE, key + ".wav")


def synthesize(all_sentences, workers=4):
    os.makedirs(CACHE, exist_ok=True)
    jobs, seen = [], set()
    for sen in all_sentences:
        out = wav_path(sen)
        if out not in seen and not os.path.exists(out):
            jobs.append({"text": speech(sen), "out": out, "speed": SPEED})
        seen.add(out)
    procs = []
    for w in range(workers):
        chunk = jobs[w::workers]
        if chunk:
            jpath = os.path.join(CACHE, f"jobs_{w}.json")
            json.dump(chunk, open(jpath, "w"))
            procs.append(subprocess.Popen([TTS_PY, TTS_SCRIPT, KOKORO_DIR, jpath], env=dict(os.environ, KOKORO_VOICE=VOICE)))
    for p in procs:
        assert p.wait() == 0, "Kokoro TTS failed"
    return len(jobs)


def tts(sentence):
    with wave.open(wav_path(sentence)) as w:
        assert w.getframerate() == SR and w.getnchannels() == 1
        return np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16)


class Timing:
    """Sentence times of a script (list of (key, section, text)); lead = seconds of cover before the narration."""

    def __init__(self, script, lead=2.0):
        self.script = script
        synthesize([sen for _, _, txt in script for sen in sentences(txt)])
        audio, t = [np.zeros(int(SR * (lead + 0.5)), dtype=np.int16)], lead + 0.5
        self.st, self.items = {}, []
        for k, (key, sec, txt) in enumerate(script):
            if k:
                pad = np.zeros(int(SR * SCENE_GAP), dtype=np.int16)
                audio.append(pad)
                t += len(pad) / SR
            for sen in sentences(txt):
                a = tts(sen)
                sp = len(a) / SR
                a = np.concatenate([a, np.zeros(int(SR * GAP), dtype=np.int16)])
                self.st.setdefault(key, []).append((t, len(a) / SR, sen, sp))
                self.items.append([key, sen, t, len(a) / SR])
                audio.append(a)
                t += len(a) / SR
        audio.append(np.zeros(int(SR * 1.6), dtype=np.int16))
        self.audio = np.concatenate(audio)
        self.total = len(self.audio) / SR
        self.lead = lead

    def has(self, key):
        return key in self.st

    def s(self, key, j=0):
        st = self.st[key]
        return st[min(j, len(st) - 1)][0]

    def e(self, key, j=-1):
        t, _, _, sp = self.st[key][j]
        return t + sp

    def at(self, key, phrase, shift=0.0, frac=None):
        """Moment at which `phrase` is spoken. If the phrase is not in this cut of the script, fall back to a
        fraction of the scene's narration (frac), so the same scene code serves the short cut."""
        for t, d, sen, sp in self.st[key]:
            k = sen.find(phrase)
            if k >= 0:
                return t + sp * len(speech(sen[:k])) / max(1, len(speech(sen))) + shift
        if frac is None:                                  # short cut: spread the cues through the scene
            frac = 0.15 + 0.7 * (sum(map(ord, phrase)) % 100) / 100
        a, b = self.s(key, 0), self.e(key, -1)
        return a + (b - a) * frac + shift


if __name__ == "__main__":
    tm = Timing(FULL)
    words = sum(len(t.split()) for _, _, t in FULL)
    print(f"{words} words, {len(tm.items)} sentences, {tm.total:.1f} s")
    for key, _, _ in FULL:
        print(f"  {key:8s} {tm.s(key):7.2f} - {tm.e(key):7.2f}")
