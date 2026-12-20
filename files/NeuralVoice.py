"""Resident local Piper voice; receives bounded base64 UTF-8 text on stdin."""
import base64
import io
import json
import sys
import time
import wave
import winsound
from pathlib import Path
from piper_tts import PiperVoice, SynthesisConfig

def emit(state):
    print(json.dumps({"state":state}), flush=True)

def main():
    model = Path(r"C:\EMMA\Voice312\voices\en_GB-jenny_dioco-medium.onnx")
    if not model.is_file() or not Path(str(model) + ".json").is_file():
        raise FileNotFoundError("Installed Jenny voice was not found")
    voice = PiperVoice.load(str(model))
    # Pace is chosen in EMMA's Audio tab and arrives as --speed; lower is quicker.
    speed = 0.97
    args = sys.argv[1:]
    if "--speed" in args:
        position = args.index("--speed")
        if position + 1 < len(args):
            try:
                speed = float(args[position + 1])
            except ValueError:
                speed = 0.97
    speed = max(0.65, min(1.40, speed))
    config = SynthesisConfig(length_scale=speed)
    for raw in sys.stdin.buffer:
        if len(raw) > 12000:
            raise ValueError("Speech input too large")
        message = base64.b64decode(raw.strip(), validate=True).decode("utf-8").strip()
        if not message or len(message) > 2000:
            raise ValueError("Invalid speech input")
        began=time.perf_counter()
        first=True
        for chunk in voice.synthesize(message, syn_config=config):
            buffer = io.BytesIO()
            with wave.open(buffer,"wb") as wav_file:
                wav_file.setframerate(chunk.sample_rate)
                wav_file.setsampwidth(chunk.sample_width)
                wav_file.setnchannels(chunk.sample_channels)
                wav_file.writeframes(chunk.audio_int16_bytes)
            if first:
                print(json.dumps({"state":"started","synthesis_ms":round((time.perf_counter()-began)*1000)}),flush=True)
                first=False
            winsound.PlaySound(buffer.getvalue(), winsound.SND_MEMORY)
        emit("done")

if __name__ == "__main__":
    try:
        main()
    except Exception:
        emit("error")
        sys.exit(1)
