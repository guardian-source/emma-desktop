"""Capture one utterance and transcribe with an already-downloaded local model."""
import os
os.environ["HF_HUB_OFFLINE"] = "1"
os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"
import json
import sys
import time
from collections import deque
from pathlib import Path


# The accuracy limit was the model itself: base.en is the smallest English model. Each
# directory is tried in order, so a machine with only the original download still works
# and a larger model is picked up as soon as it is installed.
MODEL_DIRS = [
    Path(r"C:\EMMA\Listen312\model-medium.en"),
    Path(r"C:\EMMA\Listen312\model-small.en"),
    Path(r"C:\EMMA\Listen312\model"),
]
TARGET = 16000
FRAME_MS = 30
TARGET_FRAME = TARGET * FRAME_MS // 1000

def emit(state, **kwargs):
    print(json.dumps({"state": state, **kwargs}, ensure_ascii=True), flush=True)

DEVICE = None

def enable_cuda_libraries():
    """Make CUDA libraries installed as Python wheels visible to CTranslate2.

    Windows does not search site-packages for DLLs, so a GPU build fails to start with
    "cublas64_12.dll is not found" unless these folders are on the search path. Doing it
    here keeps the GPU optional: without the wheels the attempt fails and the CPU is used.
    """
    if os.name != "nt":
        return
    base = Path(sys.prefix) / "Lib" / "site-packages" / "nvidia"
    for part in ("cuda_runtime", "cublas", "cudnn"):
        folder = base / part / "bin"
        if folder.is_dir():
            os.environ["PATH"] = str(folder) + os.pathsep + os.environ.get("PATH", "")
            try:
                os.add_dll_directory(str(folder))
            except (AttributeError, OSError):
                pass


def load_model():
    """Load the largest installed model on the GPU, falling back until something works.

    Speech recognition is the part the person hears as wrong, so a GPU that cannot start
    must never leave her deaf: every combination is tried and the first that loads wins.
    """
    from faster_whisper import WhisperModel
    enable_cuda_libraries()
    attempts = (("cuda", "float16"), ("cuda", "int8_float16"), ("cpu", "int8"))
    problems = []
    for directory in MODEL_DIRS:
        if not all((directory / name).is_file() for name in ("model.bin", "config.json", "tokenizer.json")):
            continue
        for device, compute_type in attempts:
            try:
                model = WhisperModel(str(directory), device=device, compute_type=compute_type, local_files_only=True)
                return model, directory.name + " on " + device + "/" + compute_type
            except Exception as exc:
                problems.append(directory.name + " " + device + ": " + str(exc)[:160])
    detail = "; ".join(problems) if problems else "No model files found; install the base.en model first."
    raise RuntimeError("No usable Whisper model. " + detail)


def open_microphone():
    # A chosen microphone beats whichever device Windows calls default, because
    # virtual devices are common and they capture silence.
    index = DEVICE
    try:
        device = sd.query_devices(index, kind="input") if index is not None else sd.query_devices(kind="input")
    except Exception:
        index = None
        device = sd.query_devices(kind="input")
    rates = [TARGET, int(device["default_samplerate"]), 48000, 44100]
    errors = []
    for rate in dict.fromkeys(rates):
        size = rate * FRAME_MS // 1000
        try:
            stream = sd.RawInputStream(samplerate=rate, blocksize=size, channels=1, dtype="int16", device=index)
            stream.start()
            return stream, rate, size
        except Exception as exc:
            errors.append(str(exc))
            try:
                stream.close()
            except Exception:
                pass
    raise RuntimeError("Cannot open the default microphone: " + (errors[-1] if errors else "Unknown error"))

def frame_to_16k(raw, rate, gain=1.0):
    frame = np.frombuffer(raw, dtype="<i2")
    if rate == TARGET and len(frame) == TARGET_FRAME:
        return np.clip(frame.astype(np.float32) * gain, -32768, 32767).astype("<i2").tobytes()
    # Per-frame conversion for devices that do not accept 16 kHz.
    if not len(frame):
        return bytes(TARGET_FRAME * 2)
    positions = np.arange(TARGET_FRAME, dtype=np.float64) * len(frame) / TARGET_FRAME
    converted = np.interp(positions, np.arange(len(frame)), frame)
    return np.clip(converted * gain, -32768, 32767).astype("<i2").tobytes()

class SpeechOnset:
    """Short speech detection for headset interruption; normal capture unchanged."""
    def __init__(self, interrupt=False):
        self.interrupt = interrupt
        self.votes = deque(maxlen=8)

    def reset(self):
        self.votes.clear()

    def push(self, speech, rms):
        # For interruptions rms is the raw, pre-gain microphone RMS.
        # 0.4% is >30 times the measured quiet RMS (0.013%), but
        # comfortably below previously observed normal speaking RMS (~1.9-2.6%).
        self.votes.append(bool(speech) and (not self.interrupt or rms >= 0.004))
        return sum(self.votes) >= 5

def clarity_boost(audio):
    """Boost a quiet, already-detected utterance, not silence. Never clip."""
    if not len(audio):
        return audio
    audio = np.asarray(audio, dtype=np.float32)
    clean = audio - float(np.mean(audio))
    count = len(clean) // TARGET_FRAME
    if not count:
        return audio
    rms = np.sqrt(np.mean(clean[:count * TARGET_FRAME].reshape(count, TARGET_FRAME) ** 2, axis=1))
    active = rms[rms >= 0.008]
    if len(active) < 4:
        return audio
    level = float(np.percentile(active, 75))
    peak = float(np.max(np.abs(clean)))
    if peak <= 0 or peak >= 0.97:
        return audio
    gain = max(1.0, min(3.0, 0.085 / max(level, 0.008), 0.94 / peak))
    return (clean * gain).astype(np.float32)

def self_test():
    global np
    import numpy as np
    normal = SpeechOnset()
    assert not any(normal.push(True, 0.03) for _ in range(4))
    assert normal.push(True, 0.03)
    speech = SpeechOnset(True)
    assert not any(speech.push(True, 0.0187) for _ in range(4))
    assert speech.push(True, 0.0187)
    quiet = SpeechOnset(True)
    assert not any(quiet.push(True, 0.00013) for _ in range(100))
    playback = SpeechOnset(True)
    assert not any(playback.push(True, 0.00006) for _ in range(100))
    noise = SpeechOnset(True)
    assert not any(noise.push(False, 0.12) for _ in range(100))
    burst = SpeechOnset(True)
    for _ in range(4):
        assert not burst.push(True, 0.02)
    for _ in range(8):
        assert not burst.push(False, 0.00013)
    quiet_audio = (0.012 * np.sin(2 * np.pi * 220 * np.arange(TARGET) / TARGET)).astype(np.float32)
    better = clarity_boost(quiet_audio)
    assert np.max(np.abs(better)) > np.max(np.abs(quiet_audio)) * 1.5
    assert np.max(np.abs(better)) <= 0.94
    assert np.array_equal(clarity_boost(np.zeros(TARGET, dtype=np.float32)), np.zeros(TARGET, dtype=np.float32))
    loud = np.full(TARGET, 0.99, dtype=np.float32)
    assert np.max(np.abs(clarity_boost(loud))) <= 0.99 + 1e-6
    assert recommend_gain(0.008,0.04) >= 4
    assert recommend_gain(0.08,0.7) == 1.0
    assert recommend_gain(0.02,0.5) <= 1.5
    print("PASS: normal speech, interruption, silence/playback, non-speech, short bursts, bounded quiet-speech boost and gain suggestions")

def recommend_gain(level, peak):
    if level <= 0 or peak <= 0:
        return 2.0
    target = min(6.0, 0.055 / level, 0.86 / peak)
    return min((1.0,1.5,2.0,2.5,3.0,4.0,6.0), key=lambda g: (g > target, abs(g-target))) if target >= 1 else 1.0

def capture(gain=2.0, pause_ms=750, interrupt=False, wait_seconds=90, max_speech=60):
    vad = webrtcvad.Vad(1)
    stream, rate, frame_size = open_microphone()
    pre = deque(maxlen=16)  # 480 ms of pre-roll
    onset = SpeechOnset(interrupt)
    frames = []
    started = False
    silent = 0
    voiced = 0
    begin = time.monotonic()
    utterance_start = None
    voice_levels = []
    peaks = []
    try:
        emit("listening")
        while True:
            raw, overflow = stream.read(frame_size)
            if overflow:
                pre.clear()
                onset.reset()
            raw_samples = np.frombuffer(bytes(raw), dtype="<i2").astype(np.float32) / 32768.0
            raw_rms = float(np.sqrt(np.mean(raw_samples ** 2)))
            raw_peak = float(np.max(np.abs(raw_samples))) if len(raw_samples) else 0.0
            frame = frame_to_16k(bytes(raw), rate, gain)
            speech = vad.is_speech(frame, TARGET)
            rms = float(np.sqrt(np.mean((np.frombuffer(frame, dtype="<i2").astype(np.float32) / 32768.0) ** 2)))
            speech = speech and rms >= 0.006
            if speech and (not interrupt or raw_rms >= 0.004):
                voice_levels.append(raw_rms)
                peaks.append(raw_peak)
            if not started:
                pre.append(frame)
                if onset.push(speech, raw_rms if interrupt else rms):
                    started = True
                    emit("speech_start")
                    utterance_start = time.monotonic()
                    voiced = sum(onset.votes)
                    frames.extend(pre)
                elif time.monotonic() - begin >= wait_seconds:
                    return None
            else:
                frames.append(frame)
                active = speech and (not interrupt or raw_rms >= 0.004)
                voiced += int(active)
                silent = 0 if active else silent + 1
                # Adjustable end-of-turn silence; cap an utterance at the selected duration.
                if silent >= max(20, round(pause_ms / FRAME_MS)) or time.monotonic() - utterance_start >= max_speech:
                    break
    finally:
        stream.stop()
        stream.close()
    if voiced < (5 if interrupt else 8) or not frames:
        return None
    audio = np.frombuffer(b"".join(frames), dtype="<i2").astype(np.float32) / 32768.0
    level = float(np.median(voice_levels)) if voice_levels else 0.0
    peak = max(peaks) if peaks else 0.0
    return audio, level, peak

def main():
    global np, sd, webrtcvad, DEVICE
    import numpy as np
    import sounddevice as sd
    import webrtcvad
    model, model_note = load_model()
    # Keep weights in RAM, but only open the microphone on an explicit
    # request from the dashboard. The process goes idle between turns.
    for command in sys.stdin:
        parts = command.strip().split()
        flags = parts[3:]
        waits = [f for f in flags if f.startswith("wait=")]
        limits = [f for f in flags if f.startswith("limit=")]
        allowed = ("interrupt","clarity","wait=45","wait=90","wait=180","limit=30","limit=60","limit=90")
        devices = [f for f in flags if f.startswith("device=")]
        plain = [f for f in flags if not f.startswith("device=")]
        bad_device = bool(devices) and (len(devices) > 1 or not devices[0].split("=",1)[1].isdigit())
        if bad_device or len(parts) not in (3,4,5,6,7,8) or len(set(flags)) != len(flags) or len(waits)>1 or len(limits)>1 or any(f not in allowed for f in plain) or parts[0] != "listen" or parts[1] not in ("1.0","1.5","2.0","2.5","3.0","4.0","6.0") or parts[2] not in ("600","750","900","1200","1600","2000","2500","3500","5000"):
            raise ValueError("Unexpected listening request")
        DEVICE = int(devices[0].split("=",1)[1]) if devices else None
        wait = int(waits[0].split("=")[1]) if waits else 90
        limit = int(limits[0].split("=")[1]) if limits else 60
        captured = capture(float(parts[1]), int(parts[2]), "interrupt" in flags, wait, limit)
        if captured is None:
            emit("empty")
            continue
        audio, raw_rms, raw_peak = captured
        if "clarity" in flags:
            audio = clarity_boost(audio)
        emit("transcribing")
        began=time.perf_counter()
        segments, _ = model.transcribe(audio, language="en", beam_size=2,
                                       condition_on_previous_text=False, vad_filter=True)
        parts = [segment.text.strip() for segment in segments
                 if segment.no_speech_prob < 0.55 and segment.avg_logprob > -0.85 and segment.compression_ratio < 2.4]
        text = " ".join(parts).strip()[:2000]
        if text:
            emit("result", text=text, recognition_ms=round((time.perf_counter()-began)*1000), raw_rms=raw_rms, raw_peak=raw_peak, recommended_gain=recommend_gain(raw_rms, raw_peak))
        else:
            emit("empty")

if __name__ == "__main__":
    try:
        if sys.argv[1:] == ["--self-test"]:
            self_test()
        elif sys.argv[1:] == ["--model-info"]:
            # A diagnostic the person runs by hand, so it says plainly what loaded and where.
            try:
                _, note = load_model()
                print("model: " + note)
            except Exception as exc:
                print("model: unavailable - " + str(exc)[:300])
        else:
            main()
    except Exception as exc:
        emit("error", message=str(exc)[:400])
        sys.exit(1)
