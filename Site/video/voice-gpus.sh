#!/bin/bash
# Records a film's voice-over on every GPU of the machine at once: one voice.py per GPU, each with its share of
# the lines, then one cues.json and one heard.txt. Arguments as voice.py's; run where the model is installed.
#   PYTHON=.venv-ru/bin/python voice-gpus.sh narration-FILM.json ru ref-eugene.wav "REF TEXT" OUT/
#   PYTHON=.venv/bin/python voice-gpus.sh narration-FILM.json en ref-echo.wav "" OUT/
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd); py=${PYTHON:-python}; out=$5; mkdir -p "$out"
n=$(nvidia-smi --query-gpu=index --format=csv,noheader | wc -l)
for ((k = 0; k < n; k++)); do CUDA_VISIBLE_DEVICES=$k SHARD=$k/$n "$py" "$here/voice.py" "$@" > "$out/log-$k.txt" 2>&1 & done
wait
"$py" - "$out" "$n" <<'PY'
import json, sys, os
out, n = sys.argv[1], int(sys.argv[2]); old = os.path.join(out, "cues.json"); cues = json.load(open(old)) if os.environ.get("ONLY") and os.path.exists(old) else {}
# A card that got no lines (ONLY picked fewer lines than there are cards) wrote nothing.
has = lambda f: os.path.exists(os.path.join(out, f))
for k in range(n):
    if has(f"cues-{k}.json"): cues.update(json.load(open(os.path.join(out, f"cues-{k}.json"))))
json.dump(cues, open(os.path.join(out, "cues.json"), "w"), indent=1)
open(os.path.join(out, "heard.txt"), "w").write("".join(open(os.path.join(out, f"heard-{k}.txt")).read() for k in range(n) if has(f"heard-{k}.txt")))
for k in range(n): [os.remove(os.path.join(out, f)) for f in (f"cues-{k}.json", f"heard-{k}.txt", f"log-{k}.txt") if has(f)]
print(len(cues), "lines")
PY
