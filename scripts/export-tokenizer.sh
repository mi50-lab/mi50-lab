#!/usr/bin/env bash
# Writes the tokenizer folder from the header of the first model file. Usage: export-tokenizer.sh <work-dir> <model-dir>
set -euo pipefail
WORK=${1:?usage: export-tokenizer.sh <work-dir> <model-dir>}; MODELS=$(cd "${2:?usage: export-tokenizer.sh <work-dir> <model-dir>}" && pwd); cd "$WORK"
OUT=data/pack/tokenizer/tokenizer.json
test -x venv/bin/python || { echo "no Python environment in $WORK, run prepare-drafter.sh first" >&2; exit 1; }
rm -f "$OUT"                                                 # an old file must not look like a success
# --check lets Strata's tool test its own result: text to tokens and back
venv/bin/python strata/terminal/tools/strata_tokenizer.py --gguf "$MODELS/Swift-Qwen3.8-Flash-Next-GSQ-RCO-abliterated-IQ3_S-00001-of-00002.gguf" --out data/pack --check
test -s "$OUT" || { echo "$OUT was not written" >&2; exit 1; }
ls data/pack/tokenizer
echo TOKENIZER-OK
