"""Decode a post's media inside the user's sandbox VM.

Reads JSON on stdin: {"urls": [...], "files": [...], "max_audio_s": 600, "max_frames": 12}.
Works in a private temporary directory, which it deletes when done. Prints one
JSON object, {"ocr": [...], "transcript": "...", "notes": [...]}, and nothing else.
Only text leaves the sandbox. Every tool is optional: a missing one becomes a note.
"""
import base64
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

MAX_VIDEO_BYTES = 200 * 1024 * 1024
WHISPER_MODEL = os.path.expanduser("~/.local/share/burrow/whisper/ggml-base.bin")


def plan_frames(duration, max_frames=12):
    """Evenly spaced timestamps (seconds), skipping the very start and end."""
    if not duration or duration <= 0:
        return [0.0]
    n = max(1, min(max_frames, int(duration // 3) or 1))
    step = duration / (n + 1)
    return [round(step * (i + 1), 2) for i in range(n)]


def clip_audio(duration, max_audio_s=600):
    """How many seconds of audio to transcribe."""
    if not duration or duration <= 0:
        return max_audio_s
    return min(duration, max_audio_s)


def have(tool):
    return shutil.which(tool) is not None


def run(cmd, timeout):
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)


def duration_of(path):
    if not have("ffprobe"):
        return 0.0
    r = run(["ffprobe", "-v", "error", "-protocol_whitelist", "file,pipe", "-show_entries", "format=duration", "-of", "csv=p=0", path], 30)
    try:
        return float(r.stdout.strip())
    except ValueError:
        return 0.0


def download(url, work, notes):
    if not have("yt-dlp"):
        notes.append("yt-dlp is not installed in the workspace, so the video could not be downloaded.")
        return None
    out = os.path.join(work, "media.%(ext)s")
    # Small is enough for frames and speech. Vertical videos (Shorts, Reels,
    # TikTok) are 720 wide, not 720 tall, and often only come as separate
    # video and audio streams, which ffmpeg merges.
    fmt = "b[width<=720]/b[height<=720]/bv*[width<=720]+ba/bv*[height<=720]+ba/b/bv*+ba"
    r = None
    # Sites and the egress proxy fail now and then: try twice.
    for attempt in range(2):
        r = run(["yt-dlp", "--no-playlist", "--no-progress", "--max-filesize", str(MAX_VIDEO_BYTES),
                 "--retries", "3", "--extractor-retries", "2",
                 "-f", fmt, "--merge-output-format", "mp4", "-o", out, "--", url], 100)
        for name in sorted(os.listdir(work)):
            if name.startswith("media.") and not name.endswith((".part", ".ytdl")) and not re.search(r"\.f\d+\.", name):
                return os.path.join(work, name)
        if attempt == 0:
            time.sleep(3)
    notes.append("The video could not be downloaded" + (": " + r.stderr.strip().splitlines()[-1][:160] if r.stderr.strip() else "."))
    return None


def ocr_image(path):
    if not have("tesseract"):
        return ""
    r = run(["tesseract", path, "-", "--psm", "6"], 60)
    return r.stdout.strip()


def frames_text(video, work, max_frames, notes):
    if not have("ffmpeg"):
        notes.append("ffmpeg is not installed in the workspace, so video frames were not read.")
        return []
    out = []
    seen = set()
    for i, t in enumerate(plan_frames(duration_of(video), max_frames)):
        frame = os.path.join(work, "f%02d.png" % i)
        run(["ffmpeg", "-loglevel", "error", "-ss", str(t), "-protocol_whitelist", "file,pipe", "-i", video, "-frames:v", "1", "-y", frame], 60)
        if os.path.exists(frame):
            text = ocr_image(frame)
            key = " ".join(text.split())[:200]
            if len(key) > 8 and key not in seen:
                seen.add(key)
                out.append(text)
    return out


def transcribe(media, work, max_audio_s, notes):
    if not have("ffmpeg"):
        return ""
    wav = os.path.join(work, "audio.wav")
    seconds = clip_audio(duration_of(media), max_audio_s)
    run(["ffmpeg", "-loglevel", "error", "-protocol_whitelist", "file,pipe", "-i", media, "-t", str(seconds), "-ac", "1", "-ar", "16000", "-y", wav], 120)
    if not os.path.exists(wav):
        return ""
    whisper = shutil.which("whisper-cli") or shutil.which("whisper-cpp")
    if not whisper or not os.path.exists(WHISPER_MODEL):
        notes.append("Speech-to-text is not installed in the workspace, so the audio was not transcribed.")
        return ""
    r = run([whisper, "-m", WHISPER_MODEL, "-f", wav, "-nt", "-l", "auto", "-t", str(os.cpu_count() or 2)], 240)
    return " ".join(line.strip() for line in r.stdout.splitlines() if line.strip())


IMAGE_EXT = (".png", ".jpg", ".jpeg", ".webp", ".heic", ".gif", ".bmp")


def main():
    req = json.loads(sys.stdin.read() or "{}")
    max_frames = int(req.get("max_frames", 12))
    max_audio_s = int(req.get("max_audio_s", 600))
    notes, ocr, transcript = [], [], ""
    frames = []
    work = tempfile.mkdtemp(prefix="burrow-import-")
    try:
        media = []
        for url in req.get("urls", [])[:1]:
            p = download(url, work, notes)
            if p:
                media.append(p)
        for f in req.get("files", []):
            if os.path.isfile(f):
                media.append(f)
        for m in media:
            if m.lower().endswith(IMAGE_EXT):
                t = ocr_image(m)
                if t:
                    ocr.append(t)
                elif not have("tesseract"):
                    notes.append("OCR is not installed in the workspace, so a screenshot was not read.")
                continue
            if req.get("include_frames") and have("ffmpeg"):
                for i,t in enumerate(plan_frames(duration_of(m), min(max_frames,4))):
                    frame = os.path.join(work,"vision-%s.jpg" % i)
                    run(["ffmpeg","-loglevel","error","-ss",str(t),"-protocol_whitelist","file,pipe","-i",m,"-frames:v","1","-vf","scale=768:768:force_original_aspect_ratio=decrease","-y",frame],30)
                    if os.path.isfile(frame) and os.path.getsize(frame)<=1024*1024:
                        with open(frame,"rb") as f:
                            frames.append({"seconds":t,"data":base64.b64encode(f.read()).decode()})
                if not frames:
                    notes.append("No video frames could be decoded.")
            else:
                ocr.extend(frames_text(m, work, max_frames, notes))
            if not transcript:
                transcript = transcribe(m, work, max_audio_s, notes)
    except subprocess.TimeoutExpired:
        notes.append("Decoding the media took too long and was stopped.")
    finally:
        shutil.rmtree(work, ignore_errors=True)
        for f in req.get("files", []):
            try:
                os.remove(f)
            except OSError:
                pass
    result={"ocr": ocr, "transcript": transcript, "notes": sorted(set(notes))}
    if req.get("include_frames"): result["frames"]=frames
    print(json.dumps(result))


if __name__ == "__main__":
    main()
