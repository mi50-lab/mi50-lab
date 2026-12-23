#!/usr/bin/env bash
# Fills the paths into a config and starts the server. Usage: start.sh <work-dir> <model-dir> [safe|full]
# safe: both cards over host memory, stock VBIOS and kernel. full: direct card-to-card writes, needs docs part 2 and 3.
# From outside you can set HOST, PORT, STRATA_API_KEY and STRATA_GPU_BUSY_FILE. Engine switches belong into config/*.json.
set -euo pipefail
USAGE="usage: start.sh <work-dir> <model-dir> [safe|full]"
REPO=$(cd "$(dirname "$0")/.." && pwd); WORK=$(cd "${1:?$USAGE}" && pwd); MODELS=$(cd "${2:?$USAGE}" && pwd); MODE=${3:-safe}
case "$MODE" in safe|full) ;; *) echo "unknown mode '$MODE'. $USAGE" >&2; exit 2 ;; esac
PY=$WORK/venv/bin/python
CONFIG=$WORK/config.$MODE.json

# Only start an engine that build.sh has finished and checked: same program, same patch.
verify_build() (
    cd "$WORK" || exit 1
    stamp=$1
    shift
    sha256sum -- "$@" | cmp -s - "$stamp"
)
engine=build/src/split/strata-split-2
reader=build-vision/bin/strata-vision-hip
if [[ $MODE == full && -e "$WORK/$reader" ]]; then
    verify_build .vision-ok "$reader" "$REPO/patches/vision-main.patch" "$REPO/patches/vision-clip.patch" ||
        { echo "Unverified picture reader. Rebuild it or move it aside for text only." >&2; exit 1; }
fi
verify_build .engine-ok "$engine" "$REPO/patches/strata-0.2.32-mi50.patch" || { echo "The engine in $WORK is not a finished build of this repository. Run build.sh until it says BUILD-OK." >&2; exit 1; }
test -x "$PY" || { echo "no Python environment in $WORK, run prepare-drafter.sh first" >&2; exit 1; }

# Fill in the paths and check that everything is there. The old file is only replaced when all is well.
"$PY" - "$REPO/config/$MODE.json" "$CONFIG" "$WORK" "$MODELS" "$REPO" <<'PY'
import json, os, sys

template, target, work, models, repo = sys.argv[1:]

def fill(x):
    if isinstance(x, dict):
        return {k: fill(v) for k, v in x.items()}
    if isinstance(x, list):
        return [fill(v) for v in x]
    if isinstance(x, str):
        for mark, path in (("@WORK@", work), ("@MODELS@", models), ("@REPO@", repo)):
            if x.startswith(mark):                        # a mark is always at the beginning
                return path + x[len(mark):]
    return x

with open(template) as f:
    c = fill(json.load(f))
if c["exe"] != os.path.join(work, "build/src/split/strata-split-2"):
    sys.exit("Unexpected engine path")
if "vision" in c and c["vision"]["exe"] != os.path.join(work, "build-vision/bin/strata-vision-hip"):
    sys.exit("Unexpected picture reader path")
args = c["args"]
value = lambda name: args[args.index(name) + 1]

if "vision" in c and not os.path.exists(c["vision"]["exe"]):     # picture reader not built: start as text-only
    print("no picture reader found, starting without pictures", flush=True)
    del c["vision"]
    args.remove("--vision")

first, rt = value("--native"), value("--mtp")
programs = [c["exe"]]
folder, shard = os.path.split(first)
if not shard.endswith("-00001-of-00002.gguf"):
    sys.exit("Expected the first of two shards")
second = os.path.join(folder, shard.removesuffix("-00001-of-00002.gguf") + "-00002-of-00002.gguf")
files = [first, second, value("--draft-vocab"),
         os.path.join(c["tokenizer"], "tokenizer.json")]
files += [os.path.join(rt, name) for name in ("dense.bin", "dense.txt", "experts.bin")]
if "vision" in c:
    programs.append(c["vision"]["exe"])
    files.append(c["vision"]["mmproj"])
bad = [p for p in programs if not (os.path.isfile(p) and os.access(p, os.X_OK))]
bad += [p for p in files if not (os.path.isfile(p) and os.access(p, os.R_OK) and os.path.getsize(p) > 0)]
if not os.path.isdir(c["cwd"]):
    bad.append(c["cwd"])
if bad:
    sys.exit("missing, empty or not readable:\n  " + "\n  ".join(bad))

with open(target + ".tmp", "w") as f:
    json.dump(c, f, indent=2)
os.replace(target + ".tmp", target)
PY

# Nothing from this terminal may change the mode: forget all inherited engine switches. The config sets what is needed.
for name in $(compgen -e FNX_ || true); do unset "$name"; done
# Never set these: HSA_ENABLE_SDMA changes the copy path, GGML_CUDA_P2P would enable peer reads, which hang an MI50
# (even GGML_CUDA_P2P=0 does). HSA_REV_COPY_DIR lets the receiving card do the copy, which is a peer read as well.
# HSA_FORCE_FINE_GRAIN_PCIE and the two copy sizes belong to mode full, whose config sets them.
unset HSA_ENABLE_SDMA GGML_CUDA_P2P HSA_FORCE_FINE_GRAIN_PCIE HSA_REV_COPY_DIR ROC_P2P_SDMA_SIZE GPU_FORCE_BLIT_COPY_SIZE
export FNX_PEER=0 FNX_PEER_PROBE_FAIL=1 FNX_PF_PEER=0 FNX_PF_RCCL=0
# The server asks its own environment, not the config: do not read the cards' sensors a second time.
export STRATA_NO_HW_SAMPLER=1
cd "$WORK/strata/terminal"
exec "$PY" serve/server.py --engine strata --config "$CONFIG" --host "${HOST:-127.0.0.1}" --port "${PORT:-8080}"
