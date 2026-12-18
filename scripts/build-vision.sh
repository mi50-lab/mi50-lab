#!/usr/bin/env bash
# Optional: builds the picture reader for gfx906. Run build.sh first (it installs ROCm into <work-dir>). CPU only.
# Strata 0.2.32 has no gfx906 picture reader, so this one comes from pfandl's fork plus two small patches of ours.
set -euo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd); WORK=${1:?usage: build-vision.sh <work-dir>}; cd "$WORK"
FORK_COMMIT=412660ff5255c97f4c9e85854e576cf051c82892        # pfandl/strata-gfx906
LLAMA_COMMIT=3cf03257f219afbe7334045ff7c6a06ac68c627d       # the llama.cpp commit that fork pins
MAIN=$HERE/patches/vision-main.patch
CLIP=$HERE/patches/vision-clip.patch
READER=build-vision/bin/strata-vision-hip
export ROCM_PATH=$PWD/rocm HIP_PATH=$PWD/rocm PATH=$PWD/rocm/llvm/bin:$PWD/rocm/bin:$PATH
rm -f .vision-ok
test -f rocm/.complete || { echo "no ROCm in $WORK, run build.sh first" >&2; exit 1; }
rm -f "$READER"                                             # start.sh must not find an old reader if this build fails

fetch() {                                                   # folder, repository, commit
  if [ ! -d "$1" ]; then                                    # prepared under another name, so that no half copy stays
    rm -rf "$1.tmp"
    git init -q "$1.tmp"
    git -C "$1.tmp" fetch -q --depth 1 "$2" "$3"
    git -C "$1.tmp" checkout -q -f FETCH_HEAD
    mv "$1.tmp" "$1"
  fi
  test "$(git -C "$1" rev-parse HEAD)" = "$3" || { echo "$1/ is not version $3. Move it away and run again." >&2; exit 1; }
}
fetch fork https://github.com/pfandl/strata-gfx906 "$FORK_COMMIT"
fetch llama.cpp https://github.com/ggml-org/llama.cpp "$LLAMA_COMMIT"

# First patch: put it in if it is not there yet, then require all of it.
if git -C fork apply --check "$MAIN" 2>/dev/null; then git -C fork apply "$MAIN"; fi
git -C fork apply --reverse --check "$MAIN" || { echo "vision-main.patch is not complete in fork/. Move fork/ away and run again." >&2; exit 1; }

cfg() { cmake -S fork/tools/vision -B build-vision -G Ninja -DCMAKE_BUILD_TYPE=Release -DLLAMA_DIR="$PWD/llama.cpp" \
  -DSTRATA_VISION_HIP=ON -DSTRATA_VISION_HIP_ARCHS=gfx906 -DSTRATA_VISION_CUDA=OFF -DCMAKE_HIP_ARCHITECTURES=gfx906 \
  -DCMAKE_HIP_COMPILER="$ROCM_PATH/llvm/bin/clang++" -DCMAKE_HIP_COMPILER_ROCM_ROOT="$ROCM_PATH" -DCMAKE_PREFIX_PATH="$ROCM_PATH" -DSTRATA_PORTABLE=ON; }
cfg

# Second patch: configuring writes a gfx906 copy of llama.cpp's clip.cpp into the build directory, and the patch changes
# that copy. A trial run backwards shows whether the whole patch is in.
check_clip() {
  patch -d build-vision -p1 --dry-run -sfR < "$CLIP" >/dev/null || { echo "vision-clip.patch is not complete. Move build-vision/ away and run again." >&2; exit 1; }
}
if patch -d build-vision -p1 --dry-run -sfN < "$CLIP" >/dev/null; then patch -d build-vision -p1 -sN < "$CLIP"; fi
check_clip
ninja -C build-vision -j "${JOBS:-4}" strata-vision
# The build must not have written the file again without the patch.
if ! patch -d build-vision -p1 --dry-run -sfR < "$CLIP" >/dev/null; then rm -f "$READER"; fi
check_clip
test -s "$READER"
test -x "$READER"
sha256sum "$READER" "$MAIN" "$CLIP" > .vision-ok.tmp
mv .vision-ok.tmp .vision-ok
ls -l "$READER"
echo VISION-OK
