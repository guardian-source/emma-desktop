"""Emma Local 6.4.2: audio-driven Wav2Lip ONNX portrait renderer.
Private personal use only; optional one-time setup downloads a data model and
binary dependencies. Normal rendering uses no network, camera or microphone.
Actual Python model runtime is isolated from the installed Piper/Whisper envs.
"""
from __future__ import annotations
import argparse
import base64
import hashlib
import io
import json
import math
import mmap
import os
from pathlib import Path
import queue
import re
import statistics
import struct
import subprocess
import sys
import threading
import time
import urllib.request
import urllib.parse
import wave

MODEL_URL = "https://huggingface.co/bluefoxcreation/Wav2lip-Onnx/resolve/main/wav2lip_gan.onnx"
MODEL_HASH = "4e67552e9bb8f981eab6d8a03ab3436fa57c3c450704512969bf51f88ccb2d28"
MODEL_NAME = "wav2lip_gan.onnx"
MAP_SIZE = 1024 * 1024
HEADER = struct.Struct("<qI")
FACE_RECT = (181, 91, 465, 455)  # calibrated for the bundled 640x640 fictional portrait
SR = 16000
MAX_SECONDS = 80
VOICE_ENV = Path(r"C:\EMMA\Voice312\Scripts\python.exe")
PORTRAIT = Path(__file__).with_name("AvatarPortrait.jpg")
BLINK = Path(__file__).with_name("AvatarBlink.jpg")
# Optional expression frames. Missing files simply mean the resting face, so an
# install without them still renders normally.
EXPRESSIONS = (
    ("warm", "AvatarWarm.jpg"),
    ("concern", "AvatarConcern.jpg"),
    ("bright", "AvatarBright.jpg"),
)
# Held just short of full for the stronger looks, so a lifted brow reads as
# interest rather than surprise.
EXPRESSION_STRENGTH = {"warm": 1.0, "concern": 0.95, "bright": 0.8}
EXPRESSION_TONES = tuple((name, re.compile(pattern, re.I)) for name, pattern in (
    ("concern", r"\b(sorry|sympath\w*|sad|unfortunately|afraid|worr\w*|concern\w*|difficult|tough|struggl\w*|"
                r"take care|careful|upset|frustrat\w*|bad news|condol\w*|painful|stress\w*|overwhelm\w*|"
                r"anxious|anxiety|grief|griev\w*|loss|lonely|exhaust\w*|burnout|unwell|ill|hurt|risk\w*|danger\w*)"),
    ("warm", r"\b(well done|congratulat\w*|thank you|thanks|glad|delight\w*|pleased|lovely|wonderful|brilliant|"
             r"excellent|fantastic|marvelous|superb|great news|great job|great work|that's great|proud|"
             r"enjoy\w*|love|perfect|happy|relief|relieved|reassur\w*|accomplish\w*|achievement|achieved|"
             r"satisf\w*|rewarding|celebrat\w*|well deserved|good news)\b"),
    ("bright", r"\b(would you like|would you prefer|shall i|shall we|want me to|how about|curious|"
               r"let me check|let me look|let's|i can|i could)\b"),
))


def choose_expression(text):
    """Pick a look from the words of a reply. Blank means the resting face.

    Every tone is scored by how many distinct cues it finds, and the strongest
    wins, so one stray word cannot override a plainly sympathetic answer. Ties
    go to concern, because being sympathetic when unsure is the safer mistake.
    """
    scores = {}
    for name, pattern in EXPRESSION_TONES:
        hits = len({match.group(0).lower() for match in pattern.finditer(text or "")})
        if hits:
            scores[name] = hits
    if not scores:
        return ""
    best = max(scores.values())
    for name, _ in EXPRESSION_TONES:
        if scores.get(name) == best:
            return name
    return ""


def expression_mask(mouth_mask):
    """Feathered brow-and-eye band, softened away from the neural mouth patch."""
    from PIL import Image, ImageDraw, ImageFilter
    import numpy as np
    band = Image.new("L", (640, 640), 0)
    ImageDraw.Draw(band).ellipse((182, 154, 472, 310), fill=255)
    band = band.filter(ImageFilter.GaussianBlur(10))
    mouth = Image.new("L", (640, 640), 0)
    mouth.paste(mouth_mask, FACE_RECT[:2])
    keep = (255.0 - np.asarray(mouth, dtype=np.float32)) / 255.0
    alpha = np.asarray(band, dtype=np.float32) * keep
    return Image.fromarray(alpha.clip(0, 255).astype(np.uint8), "L")
LOCK = threading.Lock()


def emit(state, **values):
    print(json.dumps({"state": state, **values}, ensure_ascii=True), flush=True)


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def safe_dir(path):
    path = Path(path)
    if not path.is_absolute():
        raise ValueError("Use an absolute local avatar data folder.")
    for parent in (path, *path.parents):
        if parent.exists() and (parent.is_symlink() or getattr(parent.stat(follow_symlinks=False), "st_file_attributes", 0) & 0x400):
            raise ValueError("Linked runtime folders are not supported.")
    path.mkdir(parents=True, exist_ok=True)
    return path


def safe_file(path, max_size=None):
    path = Path(path)
    if not path.is_file() or path.is_symlink() or getattr(path.stat(follow_symlinks=False), "st_file_attributes", 0) & 0x400:
        raise ValueError("A required regular local file is missing: " + path.name)
    if max_size is not None and path.stat().st_size > max_size:
        raise ValueError("A required file exceeds its limit: " + path.name)
    return path


def atomic_json(path, data):
    path = Path(path)
    tmp = path.with_name(path.name + ".new")
    tmp.write_text(json.dumps(data, indent=2), encoding="utf-8")
    os.replace(tmp, path)


def status(home, state, message, **extra):
    atomic_json(home / "setup-status.json", {"state": state, "message": message[:300], **extra})
    print(message, flush=True)


class ModelRedirect(urllib.request.HTTPRedirectHandler):
    # Allow only HTTPS redirects used by the model host/CDN; verify final bytes.
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        u = urllib.parse.urlsplit(newurl)
        allowed = (
            u.hostname == "huggingface.co"
            or (u.hostname or "").endswith(".huggingface.co")
            or (u.hostname or "").endswith(".hf.co")
            or (u.hostname or "").endswith(".xethub.hf.co")
        )
        if u.scheme != "https" or not allowed or u.username or u.password or u.port not in (None, 443):
            raise ValueError("Unexpected model download redirect.")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def get_model(home):
    path = home / MODEL_NAME
    if path.exists():
        safe_file(path, 200_000_000)
        if sha256(path) == MODEL_HASH:
            return path
        raise ValueError("Existing avatar model has a different hash. Remove or rename it, then retry setup.")
    part = home / (MODEL_NAME + ".download")
    if part.exists():
        safe_file(part, 200_000_000)
        part.unlink()
    opener = urllib.request.build_opener(ModelRedirect())
    req = urllib.request.Request(MODEL_URL, headers={"User-Agent": "EmmaLocal-VisualSetup/6.4"})
    count = 0
    digest = hashlib.sha256()
    try:
        with opener.open(req, timeout=35) as response, part.open("xb") as out:
            while True:
                block = response.read(1024 * 1024)
                if not block:
                    break
                count += len(block)
                if count > 200_000_000:
                    raise ValueError("Avatar model download exceeded its size limit.")
                digest.update(block)
                out.write(block)
                if count % (20 * 1024 * 1024) == 0:
                    print("Model download: %d MB" % (count // (1024 * 1024)), flush=True)
        if digest.hexdigest() != MODEL_HASH:
            raise ValueError("Downloaded model SHA-256 does not match the pinned model.")
        os.replace(part, path)
        return path
    finally:
        if part.exists():
            part.unlink()


def resolve_voice(path):
    p = Path(path)
    if not p.is_absolute() or p.suffix.lower() != ".onnx" or not re.search("jenny", p.name, re.I):
        raise ValueError("Select the installed Jenny Piper .onnx voice model.")
    p = safe_file(p, 800_000_000)
    safe_file(Path(str(p) + ".json"), 2_000_000)
    return p


def discover_voice():
    candidates = []
    for root in (Path(r"C:\EMMA\Voice"), Path(r"C:\EMMA\Voice312"), Path(r"C:\EMMA\Models")):
        if not root.is_dir():
            continue
        for current, dirs, files in os.walk(root, followlinks=False):
            depth = len(Path(current).relative_to(root).parts)
            dirs[:] = [d for d in dirs if d.lower() not in {"lib", "scripts", "include", "site-packages", "__pycache__", ".git", "share"} and depth < 5 and not (Path(current) / d).is_symlink()]
            for file in files:
                if file.lower().endswith(".onnx") and "jenny" in file.lower():
                    try:
                        candidates.append(resolve_voice(Path(current) / file))
                    except Exception:
                        pass
    candidates = list(dict.fromkeys(candidates))
    return candidates[0] if len(candidates) == 1 else None


def setup(home, voice):
    home = safe_dir(home)
    # No downloads, package installs or changes unless the explicit Setup button
    # has confirmed the third-party model and dependency installation.
    if sys.platform != "win32" or sys.version_info[:2] != (3, 12) or struct.calcsize("P") != 8:
        raise RuntimeError("Visual setup requires the existing 64-bit Windows Python 3.12 voice environment.")
    if not VOICE_ENV.is_file():
        raise RuntimeError("The existing Jenny voice environment is missing.")
    try:
        voice = resolve_voice(voice) if voice else discover_voice()
        if voice is None:
            raise RuntimeError("No single Jenny model found; use Select Jenny voice in Emma, then retry.")
        # A failed repair must not leave an old success marker for a partly
        # replaced runtime.
        ready=home/"ready.json"
        if ready.exists():
            safe_file(ready, 10000)
            ready.unlink()
        status(home, "installing", "Preparing a separate visual Python environment...")
        runtime = home / "runtime"
        safe_dir(runtime)
        py = runtime / "Scripts" / "python.exe"
        if not py.is_file():
            subprocess.run([sys.executable, "-m", "venv", str(runtime)], check=True, timeout=180)
        # Explicit official index, binary wheels only, fixed main packages.
        status(home, "installing", "Installing DirectML, NumPy and Pillow into the visual environment...")
        with (home / "setup.log").open("w", encoding="utf-8") as log:
            subprocess.run([str(py), "-m", "pip", "--isolated", "install",
                            "--disable-pip-version-check", "--no-input", "--only-binary=:all:",
                            "--index-url", "https://pypi.org/simple",
                            "onnxruntime-directml==1.24.2", "numpy==2.2.6", "Pillow==12.1.1"],
                           check=True, timeout=600, stdout=log, stderr=subprocess.STDOUT)
        status(home, "installing", "Downloading and verifying the 145 MB personal-use lip-sync model...")
        get_model(home)
        status(home, "installing", "Testing Jenny speech synthesis and measuring the visual renderer on this PC...")
        audio = synthesize_with_piper(voice, "Emma visual system ready.")
        read_audio(audio)
        result = subprocess.run([str(py), str(Path(__file__).resolve()), "--probe", "--home", str(home)],
                                capture_output=True, text=True, timeout=180, check=False)
        if result.returncode:
            raise RuntimeError("Neural model benchmark failed: " + (result.stderr or result.stdout)[-250:])
        report = json.loads(result.stdout.strip().splitlines()[-1])
        if not report.get("ok") or report.get("target_fps", 0) < 10:
            raise RuntimeError("This renderer did not meet the minimum benchmark. The normal voice still works.")
        atomic_json(home / "ready.json", {"version": 64, "voice": str(voice), "model_sha256": MODEL_HASH,
                                         "provider": report["provider"], "target_fps": report["target_fps"],
                                         "measured_fps": report["measured_fps"]})
        status(home, "ready", "Visual model benchmark passed. Turn on Neural visual replies.", **report)
    except Exception as exc:
        status(home, "failed", str(exc))
        raise


def read_audio(blob):
    """Accept exactly the generated mono, 16-bit Piper PCM. No input capture."""
    import numpy as np
    if len(blob) > 12_000_000:
        raise ValueError("Generated audio exceeds the bounded reply size.")
    with wave.open(io.BytesIO(blob), "rb") as w:
        rate, channels, width, frames = w.getframerate(), w.getnchannels(), w.getsampwidth(), w.getnframes()
        if channels != 1 or width != 2 or not (8000 <= rate <= 48000) or not (0 < frames <= rate * MAX_SECONDS):
            raise ValueError("Generated WAV has an unsupported format or length.")
        samples = np.frombuffer(w.readframes(frames), dtype="<i2").astype(np.float32) / 32768.0
    if len(samples) != frames:
        raise ValueError("Generated WAV was incomplete.")
    if rate != SR:
        # Bounded polyphase-like low-pass before downsampling, then linear interpolation.
        if rate > SR:
            width = max(3, int(math.ceil(rate / SR)) * 2 + 1)
            taps = np.sinc((np.arange(width) - width // 2) * SR / rate) * np.hanning(width)
            taps /= taps.sum()
            samples = np.convolve(samples, taps, mode="same").astype(np.float32)
        pos = np.arange(max(1, round(len(samples) * SR / rate))) * (rate / SR)
        samples = np.interp(pos, np.arange(len(samples)), samples).astype(np.float32)
    return samples, frames / rate


def hz_to_mel(f):
    import numpy as np
    f = np.asarray(f, dtype=np.float64)
    return np.where(f < 1000, f / (200.0 / 3), 15 + np.log(np.maximum(f, 1) / 1000) / (math.log(6.4) / 27))


def mel_to_hz(m):
    import numpy as np
    m = np.asarray(m, dtype=np.float64)
    return np.where(m < 15, m * (200.0 / 3), 1000 * np.exp((m - 15) * (math.log(6.4) / 27)))


def mel_filter():
    import numpy as np
    edges = mel_to_hz(np.linspace(hz_to_mel(55), hz_to_mel(7600), 82))
    freq = np.linspace(0, SR / 2, 401)
    lo = (freq[None, :] - edges[:-2, None]) / (edges[1:-1] - edges[:-2])[:, None]
    hi = (edges[2:, None] - freq[None, :]) / (edges[2:] - edges[1:-1])[:, None]
    return (np.maximum(0, np.minimum(lo, hi)) * (2 / (edges[2:] - edges[:-2]))[:, None]).astype(np.float32)


def mel_spectrogram(samples):
    """80-band, 80Hz, normalized mel magnitude for the Wav2Lip model."""
    import numpy as np
    samples = np.asarray(samples, dtype=np.float32)
    if not samples.size or not np.isfinite(samples).all():
        raise ValueError("Invalid speech samples.")
    emphasized = np.concatenate((samples[:1], samples[1:] - 0.97 * samples[:-1]))
    pad_mode = "reflect" if len(emphasized) > 400 else "constant"
    padded = np.pad(emphasized, (400, 400), mode=pad_mode)
    windows = np.lib.stride_tricks.sliding_window_view(padded, 800)[::200]
    window = np.hanning(801)[:-1]
    mag = np.abs(np.fft.rfft(windows * window[None, :], n=800, axis=1)).astype(np.float32)
    mel = mel_filter() @ mag.T
    db = 20 * np.log10(np.maximum(1e-5, mel)) - 20
    return np.clip(8 * (db + 100) / 100 - 4, -4, 4).astype(np.float32)


def mel_at(mel, seconds):
    import numpy as np
    index = max(0, int(seconds * 80))
    # Pad only the end with the last real mel column.
    indices = np.minimum(np.arange(index, index + 16), mel.shape[1] - 1)
    return np.ascontiguousarray(mel[:, indices][None, None, :, :], dtype=np.float32)


def target_fps(ms):
    # Headroom for compositing/IPC and simultaneous Ollama use; no promised rate.
    available = 800.0 / max(1.0, ms)
    return next((fps for fps in (25, 24, 20, 18, 15, 12, 10) if fps <= available), 0)


def infer_shapes(session):
    inputs = session.get_inputs()
    if len(inputs) != 2 or len(session.get_outputs()) != 1:
        raise ValueError("Unexpected neural model input/output count.")
    mel = face = None
    for item in inputs:
        shape = list(item.shape)
        if item.type != "tensor(float)" or len(shape) != 4:
            raise ValueError("Unexpected neural model tensor type.")
        if shape[1:] == [1, 80, 16]:
            mel = item.name
        elif shape[1] == 6 and shape[2] == shape[3] and shape[2] in (96, 128, 192, 256):
            face = (item.name, shape[2])
    if mel is None or face is None:
        raise ValueError("The model does not expose the expected Wav2Lip tensor shapes.")
    return mel, face[0], face[1]


def face_tensor(image, size):
    import numpy as np
    from PIL import Image
    crop = image.crop(FACE_RECT).resize((size, size), Image.Resampling.BICUBIC)
    # Model's training format is BGR; lower half of the first copy is masked.
    bgr = np.asarray(crop, dtype=np.float32)[:, :, ::-1] / 255.0
    masked = bgr.copy()
    masked[size // 2:, :, :] = 0
    return np.ascontiguousarray(np.concatenate([masked, bgr], axis=2).transpose(2, 0, 1)[None], dtype=np.float32)


def _unit(index, salt):
    """A stable value in [0,1) from an index, so animation needs no state."""
    digest = hashlib.sha256(("%s:%d" % (salt, index)).encode("ascii")).digest()
    return int.from_bytes(digest[:4], "big") / 4294967296.0


def gaze_offset(t):
    """Small irregular saccades.

    A photograph's eyes stay fixed, which is the strongest remaining cue that
    she is a picture with moving lips. Real eyes dart a little and then hold.
    The dwell varies per look and the targets are small, so the movement reads
    as glancing rather than as the face sliding.
    """
    total = 0.0
    n = 0
    while True:
        dwell = 0.5 + 2.4 * _unit(n, "dwell")
        if total + dwell > t:
            break
        total += dwell
        n += 1

    def target(i):
        if i <= 0:
            return (0.0, 0.0)
        dx = (_unit(i, "gx") - 0.5) * 3.6
        dy = (_unit(i, "gy") - 0.5) * 1.2
        if abs(dx) < 0.35:
            dx = 0.0
        if abs(dy) < 0.20:
            dy = 0.0
        return (dx, dy)

    px, py = target(n - 1)
    cx, cy = target(n)
    span = 0.07
    s = min(1.0, max(0.0, (t - total) / span))
    s = s * s * (3 - 2 * s)
    return (px + (cx - px) * s, py + (cy - py) * s)


class Renderer:
    def __init__(self, home, session=None):
        import numpy as np
        from PIL import Image, ImageDraw, ImageFilter
        self.np = np
        self.Image = Image
        self.portrait = Image.open(safe_file(PORTRAIT, 1_000_000)).convert("RGB")
        self.blink = Image.open(safe_file(BLINK, 1_000_000)).convert("RGB")
        if self.portrait.size != (640, 640) or self.blink.size != (640, 640):
            raise ValueError("Bundled portrait dimensions invalid.")
        # Smooth mask limits the neural patch to the articulators and lower jaw.
        x1, y1, x2, y2 = FACE_RECT
        w, h = x2-x1, y2-y1
        yy, xx = np.mgrid[:h, :w]
        mx, my = w*0.51, h*0.72
        ellipse = ((xx-mx)/(w*0.47))**2 + ((yy-my)/(h*0.31))**2
        mask = np.clip((1-ellipse)*4, 0, 1)
        fade = np.clip((yy-h*0.49)/(h*0.12), 0, 1)
        self.mouth_mask = Image.fromarray((255*mask*fade).astype(np.uint8), "L").filter(ImageFilter.GaussianBlur(3))
        eye_mask=Image.new("L",(640,640),0)
        draw=ImageDraw.Draw(eye_mask)
        draw.ellipse((222,221,313,268), fill=255)
        draw.ellipse((346,210,429,258), fill=255)
        self.eye_mask=eye_mask.filter(ImageFilter.GaussianBlur(5))
        # Only the eye strip is re-sampled for gaze, so the cost stays negligible
        # and nothing outside the feathered eye mask can change.
        eye_pixels=np.array(self.eye_mask)
        rows=np.nonzero(eye_pixels.max(axis=1) > 1)[0]
        cols=np.nonzero(eye_pixels.max(axis=0) > 1)[0]
        self.gaze_box=(int(cols.min())-4,int(rows.min())-4,int(cols.max())+5,int(rows.max())+5)
        self.gaze_mask=self.eye_mask.crop(self.gaze_box)
        self.expression = ""
        self.expressions = {}
        for name, filename in EXPRESSIONS:
            path = Path(__file__).with_name(filename)
            try:
                if path.is_file() and not path.is_symlink():
                    picture = Image.open(path).convert("RGB")
                    if picture.size == (640, 640):
                        self.expressions[name] = picture
            except Exception:
                pass
        self.expr_mask = expression_mask(self.mouth_mask) if self.expressions else None
        self.provider = "Fixture"
        if session is None:
            import onnxruntime as ort
            model = safe_file(home / MODEL_NAME, 200_000_000)
            if sha256(model) != MODEL_HASH:
                raise ValueError("Avatar model SHA-256 mismatch.")
            opts = ort.SessionOptions()
            opts.enable_mem_pattern = False
            opts.execution_mode = ort.ExecutionMode.ORT_SEQUENTIAL
            opts.intra_op_num_threads = max(1, min(4, (os.cpu_count() or 4)//2))
            opts.log_severity_level = 3
            available = ort.get_available_providers()
            if "DmlExecutionProvider" in available:
                try:
                    session = ort.InferenceSession(str(model), sess_options=opts, providers=["DmlExecutionProvider","CPUExecutionProvider"])
                except Exception:
                    session = None
            if session is None:
                session = ort.InferenceSession(str(model), sess_options=opts, providers=["CPUExecutionProvider"])
            self.provider = session.get_providers()[0]
        self.session = session
        self.mel_name, self.face_name, self.size = infer_shapes(session)
        self.face = face_tensor(self.portrait, self.size)

    def infer(self, audio_features):
        np=self.np
        result = self.session.run(None, {self.mel_name: audio_features, self.face_name: self.face})[0]
        if result.shape != (1,3,self.size,self.size) or not np.isfinite(result).all():
            raise ValueError("Neural renderer returned an invalid frame.")
        rgb = (np.clip(result[0],0,1).transpose(1,2,0)[:,:,::-1]*255).astype(np.uint8)
        return self.Image.fromarray(rgb, "RGB")

    def frame(self, mel, t, blink_offset=0.0):
        from PIL import Image
        x1,y1,x2,y2=FACE_RECT
        mouth = self.infer(mel_at(mel,t)).resize((x2-x1,y2-y1), Image.Resampling.BICUBIC)
        out = self.portrait.copy()
        # Expression sits above the mouth so the neural lips stay in charge of the
        # articulators, and eases in rather than snapping on at the first syllable.
        picture = self.expressions.get(self.expression) if self.expression else None
        if picture is not None and self.expr_mask is not None:
            strength = min(EXPRESSION_STRENGTH.get(self.expression, 1.0), max(0.0, (t - 0.12) / 0.30))
            if strength > 0:
                blended = Image.composite(picture, out, self.expr_mask)
                out = blended if strength >= 1 else Image.blend(out, blended, strength)
        out.paste(mouth, (x1,y1), self.mouth_mask)
        # A brief continuous eyelid blend, not an alternating full-screen photo.
        # Two rhythms whose periods share no common multiple, so blinks fall at
        # irregular intervals like a person's rather than like a metronome, and
        # occasionally land close enough together to read as a double blink.
        blink_strength=0.0
        for period,at,half in ((5.3,3.9,0.085),(7.9,1.4,0.11)):
            phase=(t+blink_offset)%period
            gap=abs(phase-at)
            if gap>period/2: gap=period-gap
            blink_strength=max(blink_strength,max(0.0,1-gap/half))
        if blink_strength > 0:
            blink_mask=self.eye_mask.point(lambda a:int(a*blink_strength))
            out=Image.composite(self.blink,out,blink_mask)
        # Gaze is applied after the blink so a blink and a glance stay consistent.
        # Sub-pixel offsets are deliberate; rounding would make the eye jump.
        gx,gy=gaze_offset(t)
        if abs(gx)>0.05 or abs(gy)>0.05:
            eye_crop=out.crop(self.gaze_box)
            eye_moved=eye_crop.transform(eye_crop.size,Image.AFFINE,(1,0,-gx,0,1,-gy),Image.Resampling.BICUBIC)
            out.paste(Image.composite(eye_moved,eye_crop,self.gaze_mask),self.gaze_box)
        # Very small 2D pose movement. This is not a full 3D head model.
        # The sway is scaled by how loudly she is speaking, so it grows with
        # emphasis and settles during pauses instead of rocking at one constant
        # rate through a whisper and a shout alike. The loudness range is taken
        # from this utterance, so it needs no calibration and holds at any volume.
        motion=0.6
        if mel is not None and mel.size:
            np=self.np
            bands=mel[1:48,:].mean(axis=0)
            if bands.size:
                low,high=np.percentile(bands,(20,85))
                if float(high)-float(low)>0.25:
                    i=min(bands.size-1,max(0,int(t*80)))
                    here=float(bands[max(0,i-10):i+1].mean())
                    motion=min(1.0,max(0.25,(here-float(low))/(float(high)-float(low))))
        # 1.030 rather than 1.023: at the smaller zoom the rotation used for head
        # tilt leaves a thin wedge of empty pixels in two corners at the edges of
        # the sway, which showed up as dark specks. This clears them entirely.
        s=1.030
        zoom=out.resize((round(640*s),round(640*s)),Image.Resampling.BICUBIC)
        # Two rhythms per axis instead of one. A single sine is visibly periodic
        # after a minute of watching; adding a slow second term with no common
        # multiple hides the repeat. The weights keep the peak exactly where it
        # was measured to be safe: three pixels of travel and nine tenths of a
        # degree, so no black corner can appear.
        cx=(zoom.width-640)//2+round(motion*3*(0.72*math.sin(t*1.07)+0.28*math.sin(t*0.31+1.7)))
        # Breathing is scaled by the stillness instead of added on top. Adding it
        # would push the quiet-speech peak to 4.1 pixels, which is far enough to
        # expose a dark corner; blended this way the total never exceeds the three
        # pixels measured safe, and the slow drift only appears while she is silent.
        breathe=(1.0-motion)*1.1*math.sin(t*1.38)
        cy=(zoom.height-640)//2+round(motion*3*(0.70*math.sin(t*1.43)+0.30*math.sin(t*0.41+0.6))+breathe)
        zoom=zoom.rotate(motion*0.9*(0.75*math.sin(t*0.72)+0.25*math.sin(t*0.23+2.2)),Image.Resampling.BICUBIC)
        out=zoom.crop((cx,cy,cx+640,cy+640))
        buf=io.BytesIO()
        out.save(buf,"JPEG",quality=88)
        return buf.getvalue()

    def benchmark(self):
        flat=self.np.full((1,1,80,16),-4,dtype=self.np.float32)
        for _ in range(3):
            self.infer(flat)
        mel=self.np.full((80,32),-4,dtype=self.np.float32)
        times=[]
        for i in range(8):
            start=time.perf_counter()
            self.frame(mel,i/25)
            times.append((time.perf_counter()-start)*1000)
        ms=statistics.median(times)
        return {"ok":True,"provider":self.provider,"measured_fps":round(1000/ms,1),"target_fps":target_fps(ms)}


def write_frame(mapping, jpeg, sequence):
    if len(jpeg) < 4 or len(jpeg) > MAP_SIZE - HEADER.size:
        raise ValueError("Visual frame exceeds the shared-memory size limit.")
    # One writer. The reader accepts a frame only if the two sequence reads
    # agree and are even. Older frames are replaced, not queued indefinitely.
    mapping.seek(0)
    mapping.write(HEADER.pack(sequence*2+1, len(jpeg)))
    mapping.write(jpeg)
    mapping.seek(0)
    mapping.write(struct.pack("<q",sequence*2+2))


def piper_synth(voice):
    # Runs inside the original Voice312 env; only the WAV bytes leave via stdin/stdout.
    try:
        from piper_tts import PiperVoice
    except ImportError:
        from piper import PiperVoice
    text=sys.stdin.buffer.read(16001).decode("utf-8")
    if not text.strip() or len(text)>4000:
        raise ValueError("Invalid bounded speech text.")
    import contextlib
    binary_stdout=sys.stdout.buffer
    buf=io.BytesIO()
    with contextlib.redirect_stdout(sys.stderr):
        model=PiperVoice.load(str(resolve_voice(voice)))
        with wave.open(buf,"wb") as out:
            model.synthesize_wav(text,out)
    binary_stdout.write(buf.getvalue())
    binary_stdout.flush()


def synthesize_with_piper(voice, text):
    result=subprocess.run([str(VOICE_ENV),str(Path(__file__).resolve()),"--synth","--voice",str(voice)],
                          input=text.encode("utf-8"),capture_output=True,timeout=65,check=False,
                          creationflags=getattr(subprocess,"CREATE_NO_WINDOW",0))
    if result.returncode:
        raise RuntimeError("Local Jenny voice generation failed.")
    if not result.stdout.startswith(b"RIFF"):
        raise RuntimeError("Jenny did not return a PCM WAV.")
    return result.stdout


def resample_pcm(samples, source_rate, target_rate, half_width=16):
    """Band-limited (windowed-sinc) resampling of mono int16 PCM.
    Replaces plain linear interpolation, which dulls speech and aliases.
    Kernel is widened when reducing the rate so frequencies above the new
    Nyquist limit are filtered out instead of folding back into the sound."""
    import numpy as np
    if source_rate == target_rate:
        return samples
    x = samples.astype(np.float64)
    cutoff = min(1.0, target_rate / source_rate)
    taps = int(math.ceil(half_width / cutoff))
    count = max(1, round(len(x) * target_rate / source_rate))
    divisor = math.gcd(int(source_rate), int(target_rate))
    up, down = int(target_rate) // divisor, int(source_rate) // divisor
    offsets = np.arange(-taps + 1, taps + 1)
    beta = 8.6
    padded = np.concatenate((np.zeros(taps), x, np.zeros(taps + 2)))

    def kernel(frac):
        distance = offsets[None, :] - frac[:, None]
        window = np.i0(beta * np.sqrt(np.clip(1.0 - (distance / taps) ** 2, 0.0, None))) / np.i0(beta)
        return cutoff * np.sinc(cutoff * distance) * window

    table = kernel(np.arange(up) / up) if up <= 4096 else None
    out = np.empty(count, dtype=np.float64)
    for first in range(0, count, 8192):
        n = np.arange(first, min(count, first + 8192), dtype=np.int64)
        scaled = n * down
        base = scaled // up
        weights = table[scaled % up] if table is not None else kernel((scaled % up) / up)
        out[first:first + len(n)] = (padded[base[:, None] + offsets[None, :] + taps] * weights).sum(axis=1)
    return np.clip(np.rint(out), -32768, 32767).astype("<i2")


def pcm_for_output(wav, requested_rate, channels):
    """Preserve the synthesized waveform, adapting only the device format."""
    import numpy as np
    with wave.open(io.BytesIO(wav), "rb") as w:
        source_rate = w.getframerate()
        if w.getnchannels() != 1 or w.getsampwidth() != 2:
            raise ValueError("Unsupported Jenny PCM format.")
        samples = np.frombuffer(w.readframes(w.getnframes()), dtype="<i2")
    if not len(samples) or not 8000 <= requested_rate <= 192000 or channels not in (1, 2):
        raise ValueError("Unsupported audio output format.")
    samples = resample_pcm(samples, source_rate, requested_rate)
    if channels == 2:
        samples = np.repeat(samples, 2)
    return samples.tobytes()


def load_sounddevice():
    """Use the already-installed PortAudio library; no additional downloads."""
    try:
        import sounddevice as sd
        return sd
    except ImportError:
        pass
    listen_site = Path(r"C:\EMMA\Listen312\Lib\site-packages")
    if not listen_site.is_dir():
        raise RuntimeError("Existing Listen312 audio environment is missing.")
    # Both environments are the installed 64-bit Python 3.12. Keep the visual
    # environment first and only reuse already-installed audio modules.
    if str(listen_site) not in sys.path:
        sys.path.append(str(listen_site))
    import sounddevice as sd
    return sd


def open_audio(wav, sd=None):
    """Open the default speaker, trying the voice's own rate then the device rate."""
    if sd is None:
        sd = load_sounddevice()
    device = sd.query_devices(kind="output")
    channels_max = int(device["max_output_channels"])
    native_rate = round(float(device["default_samplerate"]))
    with wave.open(io.BytesIO(wav), "rb") as w:
        original_rate = w.getframerate()
    failures = []
    for rate in dict.fromkeys((original_rate, native_rate)):
        for channels in (1, 2):
            if channels > channels_max:
                continue
            stream = None
            try:
                sd.check_output_settings(channels=channels, dtype="int16", samplerate=rate)
                pcm = pcm_for_output(wav, rate, channels)
                stream = sd.RawOutputStream(samplerate=rate, channels=channels,
                                            dtype="int16", latency="high")
                return stream, pcm, rate, channels
            except Exception as exc:
                failures.append(str(exc))
                if stream is not None:
                    stream.close()
    raise RuntimeError("No compatible default speaker format: " + ("; ".join(failures)[-220:] or "no output channels"))


def audio_diagnostics(play_tone=False, sd=None):
    """Report what Windows audio offers and (optionally) play a short test tone
    through exactly the code path Emma uses. Never needs the GPU or the model."""
    import numpy as np
    report = {"emma_audio_check": "6.4.2", "python": sys.version.split()[0], "platform": sys.platform}
    try:
        sd = sd or load_sounddevice()
        report["sounddevice"] = str(getattr(sd, "__version__", "unknown"))
        try:
            report["portaudio"] = str(sd.get_portaudio_version()[1])
        except Exception:
            pass
        default = sd.query_devices(kind="output")
        report["default_output"] = {"name": str(default["name"]), "channels": int(default["max_output_channels"]),
                                    "rate": round(float(default["default_samplerate"]))}
        apis = sd.query_hostapis()
        devices = []
        for index, item in enumerate(sd.query_devices()):
            if int(item["max_output_channels"]) > 0:
                api = str(apis[int(item["hostapi"])]["name"]) if apis else "?"
                devices.append({"index": index, "name": str(item["name"]), "api": api,
                                "channels": int(item["max_output_channels"]),
                                "rate": round(float(item["default_samplerate"]))})
        report["output_devices"] = devices[:30]
        trials = []
        for rate in dict.fromkeys((22050, 24000, 44100, 48000, report["default_output"]["rate"])):
            for channels in (1, 2):
                if channels > report["default_output"]["channels"]:
                    continue
                try:
                    sd.check_output_settings(channels=channels, dtype="int16", samplerate=rate)
                    trials.append({"rate": rate, "channels": channels, "ok": True})
                except Exception as exc:
                    trials.append({"rate": rate, "channels": channels, "ok": False, "error": str(exc)[:160]})
        report["format_checks"] = trials
        if not any(t["ok"] for t in trials):
            raise RuntimeError("The default speaker accepted none of the tested formats.")
        if play_tone:
            tone = (np.sin(np.arange(int(22050 * 0.8)) * 2 * np.pi * 440 / 22050) * 6000).astype("<i2")
            fade = np.minimum(1.0, np.minimum(np.arange(len(tone)), np.arange(len(tone))[::-1]) / 1500.0)
            tone = (tone * fade).astype("<i2")
            blob = io.BytesIO()
            with wave.open(blob, "wb") as w:
                w.setparams((1, 2, 22050, 0, "NONE", "not compressed"))
                w.writeframes(tone.tobytes())
            stream, pcm, rate, channels = open_audio(blob.getvalue(), sd)
            try:
                stream.start()
                block = max(1, rate // 20) * channels * 2
                for i in range(0, len(pcm), block):
                    stream.write(pcm[i:i + block])
                stream.stop()
            finally:
                stream.close()
            report["tone"] = {"played": True, "rate": rate, "channels": channels}
        report["verdict"] = "PASS"
    except Exception as exc:
        report["verdict"] = "FAIL"
        report["error"] = str(exc)[:300]
    print(json.dumps(report, indent=2, ensure_ascii=True), flush=True)
    return report


def play_video(renderer, mapping, wav, mel, duration, fps, sequence, synthesis_ms):
    """Buffer a small lead then synchronize neural JPEGs to the local WAV clock.
    The audio is never slowed by a late video frame. Late video frames are skipped.
    """
    total=max(1,math.ceil(duration*fps))
    buffer=queue.Queue(maxsize=max(4,int(fps*.95)))
    halt=threading.Event()
    playback=[None]
    errors=[]
    blink_offset=time.perf_counter()%4.7
    def produce():
        idx=0
        try:
            while idx<total and not halt.is_set():
                if playback[0] is not None:
                    # Do not waste inference on frames whose audio has passed.
                    idx=max(idx,min(total-1,int((time.perf_counter()-playback[0])*fps)-1))
                frame=renderer.frame(mel,idx/fps,blink_offset)
                while not halt.is_set():
                    try:
                        buffer.put((idx,frame),timeout=.08)
                        break
                    except queue.Full:
                        if playback[0] is not None and idx < int((time.perf_counter()-playback[0])*fps)-2:
                            break
                idx+=1
        except Exception as exc:
            errors.append(str(exc))
    producer=threading.Thread(target=produce,daemon=True)
    producer.start()
    wanted=min(total,max(2,int(fps*.4)))
    deadline=time.perf_counter()+15
    while buffer.qsize()<wanted and producer.is_alive() and time.perf_counter()<deadline:
        time.sleep(.02)
    if buffer.empty() or errors:
        halt.set()
        producer.join(timeout=5)
        if producer.is_alive():
            emit("error",message="Initial visual inference did not finish.",played=False)
            os._exit(1)
        raise RuntimeError("The visual renderer did not produce the initial buffer.")
    # Open the device before announcing playback. If opening fails, the
    # original Jenny voice can safely retry the whole reply.
    try:
        stream, pcm, output_rate, output_channels = open_audio(wav)
    except Exception:
        halt.set()
        producer.join(timeout=5)
        if producer.is_alive():
            emit("error",message="Renderer stalled while opening audio.",played=False)
            os._exit(1)
        raise
    audio_error=[]
    output_latency=max(0.0,float(stream.latency))
    submitted=[False]
    underflows=[0]
    completed=threading.Event()
    def audio_play():
        try:
            stream.start()
            # Estimate the speaker clock from the negotiated output latency.
            playback[0]=time.perf_counter()+output_latency
            emit("started",synthesis_ms=synthesis_ms,provider=renderer.provider,
                 target_fps=fps,audio_backend="PortAudio",audio_rate=output_rate,
                 audio_channels=output_channels)
            block=max(1,output_rate//20)*output_channels*2
            for i in range(0,len(pcm),block):
                submitted[0]=True # conservative: never repeat partially queued audio
                if stream.write(pcm[i:i+block]):
                    underflows[0]+=1
            stream.stop()  # drain the speaker buffer before ending the reply
        except Exception as exc:
            audio_error.append(str(exc))
        finally:
            try:
                stream.close()
            except Exception as exc:
                audio_error.append(str(exc))
            completed.set()
    audio=threading.Thread(target=audio_play,daemon=True)
    audio.start()
    pending=None
    shown=0
    try:
        start_deadline=time.perf_counter()+10
        while playback[0] is None and not completed.is_set() and time.perf_counter()<start_deadline:
            time.sleep(.001)
        if playback[0] is None and not completed.is_set():
            emit("error",message="Audio device did not start in time.",played=False)
            os._exit(1)
        while playback[0] is not None and not completed.is_set() and time.perf_counter()-playback[0]<duration+max(3.0,output_latency+2):
            elapsed=time.perf_counter()-playback[0]
            desired=int(elapsed*fps)
            candidate=None
            if pending is not None and pending[0]<=desired:
                candidate=pending
                pending=None
            while pending is None:
                try:
                    item=buffer.get_nowait()
                except queue.Empty:
                    break
                if item[0]<=desired:
                    candidate=item
                else:
                    pending=item
            if candidate is not None:
                write_frame(mapping,candidate[1],sequence)
                sequence+=1
                shown+=1
            time.sleep(.006)
    finally:
        halt.set()
        producer.join(timeout=5)
        audio.join(timeout=3)
    if audio.is_alive() or producer.is_alive():
        # Never loop into a second overlapping reply.
        emit("error",message="Audio or visual worker did not finish cleanly.",played=submitted[0])
        os._exit(1)
    if audio_error:
        emit("error",message=("PortAudio playback failed: " + "; ".join(audio_error))[:250],played=submitted[0])
    elif errors:
        emit("done",warning="Neural frames stopped early; audio was allowed to finish.",shown_fps=round(shown/max(duration,.01),1))
    else:
        emit("done",shown_fps=round(shown/max(duration,.01),1),audio_backend="PortAudio",audio_underflows=underflows[0])
    return sequence


def serve(home, map_name, voice):
    if sys.platform!="win32" or not re.fullmatch(r"Local\\EmmaAvatar64-[a-f0-9]{32}",map_name):
        raise ValueError("Invalid local frame mailbox.")
    voice=resolve_voice(voice)
    renderer=Renderer(home)
    probe=renderer.benchmark()
    fps=probe["target_fps"]
    if fps<10:
        raise RuntimeError("Visual renderer too slow with the current GPU load; use the normal voice.")
    with mmap.mmap(-1,MAP_SIZE,tagname=map_name,access=mmap.ACCESS_WRITE) as mapping:
        sequence=0
        for line in sys.stdin:
            try:
                if len(line)>22000:
                    raise ValueError("Speech message too large.")
                text=base64.b64decode(line.strip(),validate=True).decode("utf-8")
                if not text.strip() or len(text)>4000:
                    raise ValueError("Invalid speech message.")
                renderer.expression=choose_expression(text)
                began=time.perf_counter()
                wav=synthesize_with_piper(voice,text)
                synthesis_ms=round((time.perf_counter()-began)*1000)
                samples,duration=read_audio(wav)
                mel=mel_spectrogram(samples)
                sequence=play_video(renderer,mapping,wav,mel,duration,fps,sequence,synthesis_ms)
            except Exception as exc:
                emit("error",message=str(exc)[:200],played=False)


def self_test(full=False):
    import numpy as np
    # Deterministic audio feature, tensor-shape and frame mailbox tests.
    b=io.BytesIO()
    a=(np.sin(np.arange(22050)*2*np.pi*220/22050)*10000).astype("<i2")
    with wave.open(b,"wb") as w:
        w.setparams((1,2,22050,0,"NONE","not compressed"))
        w.writeframes(a.tobytes())
    samples,duration=read_audio(b.getvalue())
    assert len(samples)==16000 and abs(duration-1)<1e-6
    mel=mel_spectrogram(samples)
    silence=mel_spectrogram(np.zeros(16000,dtype=np.float32))
    assert mel.shape[0]==80 and mel.dtype==np.float32 and np.isfinite(mel).all()
    assert np.min(mel)>=-4 and np.max(mel)<=4 and np.all(silence==-4)
    assert mel_at(mel,0).shape==(1,1,80,16) and mel_at(mel,1.5).shape==(1,1,80,16)
    assert target_fps(20)==25 and target_fps(45)==15 and target_fps(99)==0
    with mmap.mmap(-1,MAP_SIZE) as mapping:
        write_frame(mapping,b"JPEG placeholder",7)
        mapping.seek(0)
        seq,length=HEADER.unpack(mapping.read(HEADER.size))
        assert seq==16 and mapping.read(length)==b"JPEG placeholder"
    assert len(pcm_for_output(b.getvalue(),22050,1)) == 44100
    stereo = np.frombuffer(pcm_for_output(b.getvalue(),48000,2), dtype="<i2").reshape(-1,2)
    assert stereo.shape == (48000,2) and np.array_equal(stereo[:,0],stereo[:,1])
    class FakeAudio:
        def query_devices(self,**kw):
            return {"max_output_channels":2,"default_samplerate":48000}
        def check_output_settings(self,**kw):
            if kw["samplerate"] != 48000 or kw["channels"] != 2:
                raise RuntimeError("unsupported fixture format")
        def RawOutputStream(self,**kw):
            return kw
    fake, payload, rate, channels = open_audio(b.getvalue(),FakeAudio())
    assert (rate,channels,len(payload)) == (48000,2,192000)
    assert fake["dtype"] == "int16"
    # Band-limited resampling: accuracy, unity gain, edge handling and anti-aliasing.
    t_in = np.arange(22050)
    tone_in = (np.sin(2 * np.pi * 1000 * t_in / 22050) * 10000).astype("<i2")
    up = resample_pcm(tone_in, 22050, 48000)
    assert len(up) == 48000
    t_out = np.arange(len(up)) * 22050 / 48000
    ideal = np.sin(2 * np.pi * 1000 * t_out / 22050) * 10000
    assert np.max(np.abs(up[200:-200] - ideal[200:-200])) < 30, "upsampled tone inaccurate"
    linear = np.interp(t_out, t_in, tone_in.astype(float))
    hi_in = (np.sin(2 * np.pi * 8000 * t_in / 22050) * 10000).astype("<i2")
    hi_ideal = np.sin(2 * np.pi * 8000 * t_out / 22050) * 10000
    sinc_err = np.max(np.abs(resample_pcm(hi_in, 22050, 48000)[200:-200] - hi_ideal[200:-200]))
    lin_err = np.max(np.abs(np.interp(t_out, t_in, hi_in.astype(float))[200:-200] - hi_ideal[200:-200]))
    assert sinc_err < 60 and lin_err > 10 * sinc_err, "sinc should beat linear interpolation on high frequencies"
    flat = resample_pcm(np.full(5000, 12345, dtype="<i2"), 22050, 44100)
    assert np.all(np.abs(flat[100:-100].astype(int) - 12345) <= 2), "DC gain must be unity"
    t48 = np.arange(48000)
    alias = (np.sin(2 * np.pi * 15000 * t48 / 48000) * 10000).astype("<i2")  # above the 22050 Hz Nyquist limit
    down = resample_pcm(alias, 48000, 22050)
    assert len(down) == 22050 and np.max(np.abs(down[200:-200])) < 200, "tone above new Nyquist limit must be removed"
    assert resample_pcm(tone_in, 22050, 22050) is tone_in
    assert len(resample_pcm(tone_in[:1], 22050, 48000)) >= 1
    assert resample_pcm(np.zeros(100, dtype="<i2"), 22050, 96000).max() == 0
    # Diagnostics with a fake speaker: success, tone playback and failure reporting.
    class Stream:
        latency = 0.1
        def __init__(self): self.written = 0; self.state = []
        def start(self): self.state.append("start")
        def write(self, data): self.written += len(data); return False
        def stop(self): self.state.append("stop")
        def close(self): self.state.append("close")
    class Speaker:
        def __init__(self, accept=True): self.accept = accept; self.streams = []
        def query_devices(self, **kw):
            info = {"name": "Fake speakers", "max_output_channels": 2, "default_samplerate": 48000, "hostapi": 0}
            return info if kw else [info, {"name": "Microphone", "max_output_channels": 0, "default_samplerate": 44100, "hostapi": 0}]
        def query_hostapis(self): return [{"name": "Fake API"}]
        def get_portaudio_version(self): return (1, "Fake PortAudio")
        def check_output_settings(self, **kw):
            if not self.accept: raise RuntimeError("Invalid sample rate [PaErrorCode -9997]")
        def RawOutputStream(self, **kw):
            self.streams.append(Stream()); return self.streams[-1]
    import contextlib
    good = Speaker()
    with contextlib.redirect_stdout(io.StringIO()):
        ok = audio_diagnostics(True, good)
        bad = audio_diagnostics(True, Speaker(False))
    assert ok["verdict"] == "PASS" and ok["tone"]["played"] and len(ok["output_devices"]) == 1
    assert good.streams[0].state == ["start", "stop", "close"] and good.streams[0].written == 17640 * 2
    assert bad["verdict"] == "FAIL" and "none of the tested formats" in bad["error"]
    if full:
        # Use the real image composition path with a deterministic fake tensor model.
        from types import SimpleNamespace
        class Fixture:
            def get_inputs(self):
                return [SimpleNamespace(name="audio",shape=[1,1,80,16],type="tensor(float)"),SimpleNamespace(name="face",shape=[1,6,96,96],type="tensor(float)")]
            def get_outputs(self): return [object()]
            def run(self,outs,inputs):
                assert inputs["audio"].shape==(1,1,80,16)
                assert inputs["face"].shape==(1,6,96,96)
                assert np.max(np.abs(inputs["face"][0,:3,48:]))==0
                return [inputs["face"][:,3:].copy()]
        from PIL import Image
        renderer=Renderer(Path.cwd(),Fixture())
        frame=renderer.frame(mel,0.1)
        img=Image.open(io.BytesIO(frame))
        assert img.size==(640,640)
        img.verify()
        assert len(renderer.frame(mel,3.7))>1000
    print("PASS: PCM input, mel features, bounded tensor shape, rate selection, sequence mailbox, speaker PCM conversion, band-limited resampling, audio diagnostics and output format fallback"+(", portrait compositing" if full else ""))


def main():
    parser=argparse.ArgumentParser()
    group=parser.add_mutually_exclusive_group(required=True)
    for option in ("setup","probe","serve","synth","self-test","full-test","find-voice","audio-diagnostics"):
        group.add_argument("--"+option,action="store_true")
    parser.add_argument("--home",type=Path)
    parser.add_argument("--voice",type=Path)
    parser.add_argument("--map",default="")
    parser.add_argument("--tone",action="store_true")
    args=parser.parse_args()
    if args.self_test or args.full_test:
        self_test(args.full_test)
    elif args.audio_diagnostics:
        sys.exit(0 if audio_diagnostics(args.tone)["verdict"]=="PASS" else 2)
    elif args.find_voice:
        print(str(discover_voice() or ""))
    elif args.synth:
        piper_synth(args.voice)
    elif args.setup:
        setup(args.home,args.voice)
    elif args.probe:
        print(json.dumps(Renderer(args.home).benchmark()))
    else:
        serve(args.home,args.map,args.voice)

if __name__=="__main__":
    try:
        main()
    except Exception as exc:
        if "--serve" in sys.argv:
            emit("error",message=str(exc)[:200],played=False)
        else:
            print(str(exc)[:300],file=sys.stderr)
        sys.exit(1)
