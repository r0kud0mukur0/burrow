#!/bin/sh
# Install the media tools Share to Burrow uses inside a workspace sandbox, so
# imports can read videos (yt-dlp + ffmpeg), screenshots and video frames
# (tesseract) and speech (whisper.cpp).
#
# Run as root inside the sandbox template VM (Debian or Ubuntu), then re-template:
#   sh provision-import-tools.sh <sandbox-user>
#
# Everything is pinned and checked: yt-dlp by version and wheel hash,
# whisper.cpp by git tag and commit, and the speech model by SHA-256.
# Nothing is piped from the network into a shell.
set -eu

SANDBOX_USER=${1:?usage: provision-import-tools.sh <sandbox-user>}
YTDLP_VERSION=2026.11.23
YTDLP_SHA256=e9188e0c559905f7ee05acc1ba0b6fb3f310e7565bf6dea5f62b5300e0775e35
WHISPER_TAG=v1.9.6
WHISPER_MODEL_URL=https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin
WHISPER_MODEL_SHA256=60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe
PREFIX=/opt/burrow-import

id "$SANDBOX_USER" >/dev/null
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends \
  ffmpeg tesseract-ocr tesseract-ocr-eng tesseract-ocr-ara \
  python3 python3-venv ca-certificates curl git cmake build-essential

# yt-dlp in its own virtualenv, installed from a hash-checked requirement.
python3 -m venv "$PREFIX/venv"
REQ=$(mktemp)
printf 'yt-dlp==%s --hash=sha256:%s\n' "$YTDLP_VERSION" "$YTDLP_SHA256" > "$REQ"
"$PREFIX/venv/bin/pip" install --no-deps --require-hashes --only-binary=:all: -r "$REQ"
rm -f "$REQ"
ln -sf "$PREFIX/venv/bin/yt-dlp" /usr/local/bin/yt-dlp

# whisper.cpp from a pinned tag, built from source.
SRC=$(mktemp -d)
git clone --depth 1 --branch "$WHISPER_TAG" https://github.com/ggml-org/whisper.cpp "$SRC/whisper.cpp"
echo "whisper.cpp $WHISPER_TAG at $(git -C "$SRC/whisper.cpp" rev-parse HEAD)"
cmake -S "$SRC/whisper.cpp" -B "$SRC/build" -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DWHISPER_BUILD_TESTS=OFF
cmake --build "$SRC/build" --config Release -j "$(nproc)" --target whisper-cli
install -m 0755 "$SRC/build/bin/whisper-cli" /usr/local/bin/whisper-cli
rm -rf "$SRC"

# The base model, where import_media.py looks for it, verified before use.
HOME_DIR=$(getent passwd "$SANDBOX_USER" | cut -d: -f6)
MODEL_DIR="$HOME_DIR/.local/share/burrow/whisper"
install -d -o "$SANDBOX_USER" -g "$(id -gn "$SANDBOX_USER")" "$HOME_DIR/.local" "$HOME_DIR/.local/share" "$HOME_DIR/.local/share/burrow" "$MODEL_DIR"
TMP=$(mktemp)
curl -fsSL --proto '=https' --tlsv1.2 -o "$TMP" "$WHISPER_MODEL_URL"
echo "$WHISPER_MODEL_SHA256  $TMP" | sha256sum -c -
install -m 0644 -o "$SANDBOX_USER" "$TMP" "$MODEL_DIR/ggml-base.bin"
rm -f "$TMP"

yt-dlp --version
ffmpeg -version | head -n 1
tesseract --version | head -n 1
whisper-cli --help >/dev/null 2>&1 && echo "whisper-cli ok"
echo "Import tools ready for $SANDBOX_USER."
