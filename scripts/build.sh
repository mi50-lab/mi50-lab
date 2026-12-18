#!/usr/bin/env bash
# Builds the split engine for two MI50 cards (gfx906) on a clean Ubuntu 24.04.
# CPU only: nothing here touches the graphics cards. Usage: build.sh <work-dir>
# Use a folder only for this. After a success it contains .engine-ok, and start.sh starts nothing without that file.
set -euo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd); WORK=${1:?usage: build.sh <work-dir>}; mkdir -p "$WORK"; cd "$WORK"
ROCM_VERSION=10.2.0a20261022
STRATA_COMMIT=5b5df5c206da229f3b68069034b8f85d7eff482b      # release 0.2.32
TARBALL=therock-dist-linux-gfx906-$ROCM_VERSION.tar.gz
PATCH=$HERE/patches/strata-0.2.32-mi50.patch
rm -f .engine-ok                                             # an older success no longer counts

# 1. ROCm: one of AMD's nightly TheRock builds that still contains gfx906
if [ ! -f rocm/.complete ]; then
  wget -nv -c "https://nightly.repo.amd.com/rocm/core/tarball/$TARBALL"      # -c resumes a partial download
  echo "$(cat "$HERE/scripts/therock.sha256")  $TARBALL" | sha256sum -c -
  mkdir -p rocm
  tar -xzf "$TARBALL" -C rocm
  touch rocm/.complete
fi
export ROCM_PATH=$PWD/rocm HIP_PATH=$PWD/rocm PATH=$PWD/rocm/llvm/bin:$PWD/rocm/bin:$PATH

# 2. Strata 0.2.32 plus our patch. It is prepared in strata.tmp and renamed at the end, so that an interrupted run
#    never leaves a half-patched strata/ behind.
#    One command per line on purpose: with "a && b", set -e would ignore a failing a and build WITHOUT the patch.
#    An unpatched engine can run a start-up test that reads from the other card, and that hangs an MI50.
if [ ! -d strata ]; then
  rm -rf strata.tmp
  git init -q strata.tmp
  git -C strata.tmp fetch -q --depth 1 https://github.com/Niko1221/Strata "$STRATA_COMMIT"
  git -C strata.tmp checkout -q -f FETCH_HEAD
  git -C strata.tmp apply --check "$PATCH"
  git -C strata.tmp apply "$PATCH"
  mv strata.tmp strata
fi
# Check the source in every run, also when strata/ was already there: right version, whole patch, dangerous test gone.
check_source() {
  [ "$(git -C strata rev-parse HEAD)" = "$STRATA_COMMIT" ] || return 1
  git -C strata apply --reverse --check "$PATCH" || return 1
  grep -Fq 'MI50 build requires FNX_PEER=0' strata/engine/src/split/src/engine.cu || return 1
  if grep -Fq 'peer_enable_and_probe' strata/engine/src/split/src/hip/peer.h; then return 1; fi
}
check_source || { echo "strata/ is not Strata 0.2.32 with our patch. Move $WORK/strata and $WORK/build away and run again." >&2; exit 1; }

# 3. Configure and build
cmake -S strata/engine -B build -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_COMPILER="$ROCM_PATH/llvm/bin/clang" -DCMAKE_CXX_COMPILER="$ROCM_PATH/llvm/bin/clang++" \
  -DCMAKE_HIP_COMPILER="$ROCM_PATH/llvm/bin/clang++" -DCMAKE_HIP_ARCHITECTURES=gfx906 -DGPU_TARGETS=gfx906 \
  -DCMAKE_HIP_COMPILER_ROCM_ROOT="$ROCM_PATH" -DCMAKE_PREFIX_PATH="$ROCM_PATH" \
  -DSTRATA_ENABLE_CUDA=ON -DSTRATA_ENABLE_HIP=OFF -DSTRATA_HIP_GFX906=ON -DSTRATA_PORTABLE=ON \
  -DSTRATA_BUILD_TESTS=OFF -DSTRATA_BUILD_CONVERSATION_TESTS=OFF -DSTRATA_BUILD_INKLING=OFF -DSTRATA_BUILD_INKLING2=OFF \
  -DSTRATA_BUILD_SPLIT=ON -DSTRATA_SPLIT_CARDS=2 -DSTRATA_GEOMETRY=flash_next \
  -DSTRATA_AMD_COMMUNITY_TUNING=ON -DSTRATA_OWN_CPU_QUANT=ON -DSTRATA_NATIVE_EXPERTS=ON -DSTRATA_Q6K_EXPERTS=ON
rm -f build/src/split/strata-split-2
ninja -C build -j "${JOBS:-4}" strata-split-2

# 4. Write down what was built, from which patch. start.sh checks both.
test -s build/src/split/strata-split-2
test -x build/src/split/strata-split-2
sha256sum build/src/split/strata-split-2 "$PATCH" > .engine-ok.tmp
mv .engine-ok.tmp .engine-ok
ls -l build/src/split/strata-split-2
echo BUILD-OK
