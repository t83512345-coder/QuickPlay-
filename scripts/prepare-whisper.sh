#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WHISPER_TAG="${WHISPER_TAG:-v1.8.3}"
SRC_DIR="$ROOT/Vendor/whisper.cpp"
BUILD_DIR="$ROOT/Vendor/whisper-build"
OUT_DIR="$ROOT/Vendor/whisper-ios"
MODEL_DIR="$ROOT/QuickPlay/Resources"
MODEL_PATH="$MODEL_DIR/ggml-base-q5_1.bin"
MODEL_URL="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base-q5_1.bin"

mkdir -p "$ROOT/Vendor" "$MODEL_DIR" "$OUT_DIR/lib" "$OUT_DIR/include"

if [ ! -f "$MODEL_PATH" ] || [ "$(wc -c < "$MODEL_PATH" | tr -d ' ')" -lt 50000000 ]; then
  echo "Downloading bundled Whisper model ggml-base-q5_1.bin..."
  curl -L --fail --retry 4 --retry-delay 3 -o "$MODEL_PATH" "$MODEL_URL"
fi
MODEL_SIZE="$(wc -c < "$MODEL_PATH" | tr -d ' ')"
if [ "$MODEL_SIZE" -lt 50000000 ]; then
  echo "Whisper model is too small: $MODEL_SIZE bytes"
  exit 1
fi
echo "Bundled model ready: $MODEL_PATH ($MODEL_SIZE bytes)"

if [ ! -d "$SRC_DIR/.git" ]; then
  echo "Cloning whisper.cpp ${WHISPER_TAG}..."
  rm -rf "$SRC_DIR"
  git clone --depth 1 --branch "$WHISPER_TAG" https://github.com/ggml-org/whisper.cpp.git "$SRC_DIR"
fi

echo "Building whisper.cpp static libraries for iphoneos arm64..."
rm -rf "$BUILD_DIR"
cmake -S "$SRC_DIR" -B "$BUILD_DIR" \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_OSX_SYSROOT=iphoneos \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0 \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_XCODE_ATTRIBUTE_CODE_SIGNING_ALLOWED=NO \
  -DBUILD_SHARED_LIBS=OFF \
  -DWHISPER_BUILD_TESTS=OFF \
  -DWHISPER_BUILD_EXAMPLES=OFF \
  -DWHISPER_BUILD_SERVER=OFF \
  -DGGML_METAL=OFF \
  -DGGML_ACCELERATE=ON \
  -DGGML_NATIVE=OFF

cmake --build "$BUILD_DIR" --config Release -j"$(sysctl -n hw.ncpu 2>/dev/null || echo 3)"

find_lib() {
  local name="$1"
  local found
  found="$(find "$BUILD_DIR" -name "$name" | head -n 1 || true)"
  if [ -z "$found" ]; then
    echo "Missing library $name"
    find "$BUILD_DIR" -name "*.a" -print
    exit 1
  fi
  cp "$found" "$OUT_DIR/lib/$name"
}

find_lib libwhisper.a
find_lib libggml.a
find_lib libggml-base.a
find_lib libggml-cpu.a
if find "$BUILD_DIR" -name "libggml-blas.a" | grep -q .; then
  find_lib libggml-blas.a
fi

cp "$SRC_DIR/include/whisper.h" "$OUT_DIR/include/"
cp "$SRC_DIR/ggml/include/"*.h "$OUT_DIR/include/"
echo "whisper.cpp static libraries installed into $OUT_DIR"
ls -lh "$OUT_DIR/lib"
