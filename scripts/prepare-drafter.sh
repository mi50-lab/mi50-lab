#!/usr/bin/env bash
# Fetches and converts the draft layer (MTP), which the model files do not contain. CPU and network only, about 5.2 GB.
# Only the 31 mtp.* tensors of Qwen/Qwen3.8-Flash-Next are downloaded. Run build.sh first. Usage: prepare-drafter.sh <work-dir>
set -euo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd); WORK=${1:?usage: prepare-drafter.sh <work-dir>}; cd "$WORK"
T=$PWD/strata/terminal
PY=$PWD/venv/bin/python
RT=data/mtp/rt
test -f "$T/requirements.txt" || { echo "no Strata in $WORK, run build.sh first" >&2; exit 1; }

# Python packages. pip runs every time: after an interrupted run it installs what is missing, otherwise it does nothing.
if [ ! -x "$PY" ] || ! "$PY" -m pip --version >/dev/null 2>&1; then python3 -m venv venv; fi
"$PY" -m pip install -q -r "$T/requirements.txt"

mkdir -p data
"$PY" "$T/tools/mtp_fetch.py" fetch --out data/mtp
"$PY" "$T/tools/mtp_fetch.py" verify --out data/mtp
"$PY" "$T/tools/mtp_pack.py" --src data/mtp --experts q2_0 --out data/mtp/mtp-q2_0.gguf
"$PY" "$T/tools/mtp_rt.py" --gguf data/mtp/mtp-q2_0.gguf --out "$RT"
cp "$T/data/draft_vocab.bin" "$RT/draft_vocab.bin.tmp"
mv "$RT/draft_vocab.bin.tmp" "$RT/draft_vocab.bin"          # replaces an older one

# Compare with our files. A build in an empty Ubuntu 24.04 gave exactly these.
(cd "$RT" && sha256sum -c -) <<'HASHES'
c724dc0b0822ada5d2977bf5bde821605feabaa64ea2e0045b67ca656329070a  dense.bin
09398406be61f1f54c93861f449e48b8df0bfccbc9ec9b2b7636775a6ea9244f  experts.bin
991456cf4eb266eb8a888c349e548d11bc640f5dbd9149439aa9786af0f732fd  dense.txt
b1e1d3a7a9e4bf862dcd5923ce661fb59bbd07907e594df5cf86a62ac235cb91  draft_vocab.bin
HASHES
# The word list that our configurations really use. It comes with this repository.
(cd "$HERE" && sha256sum -c -) <<'HASHES'
7f3eb55505f667e2333b6e2142001d19d774bfa3f3d1eb3da874ba9471b217e1  data/draft_vocab_de_en.bin
HASHES
echo DRAFTER-OK
