#!/bin/bash
# 서버(x86)에서 CPU 층 번들(float 또는 q8)로 실행기를 빌드·실행하고 HF 와 비교한다.
#   ./run_server.sh out/float     ./run_server.sh out/q8
#   ./run_server.sh out/q81 gpt2_kv    KV 캐시 실행기 + S=1 번들, 시험 20창(x_t*)만 한 토큰씩
set -euo pipefail
cd "$(dirname "$0")"
B=$1; SRC=${2:-gpt2_run}; IMG=${IMG:-onesai1/nest-compiler-sdk:1.0.0}; PY=${PY:-$HOME/gpt2/venv/bin/python}
INC=$(for d in $B/*/; do printf -- '-I%s ' "$d"; done); OBJ=$(ls $B/*/*.o | tr '\n' ' ')
docker run --rm --user "$(id -u):$(id -g)" -v "$PWD":/w -w /w "$IMG" \
  bash -c "g++ -O3 -march=native -fopenmp -std=c++14 $INC out/glue/$SRC.cpp $OBJ -o $B/$SRC -lm"
rm -f out/inputs/*.logits
if [ "$SRC" = gpt2_kv ]; then IN=(out/inputs/x_t*.bin); else IN=(out/inputs/x_*.bin); fi
$B/$SRC $B out/glue "${IN[@]}" | tail -1
"$PY" compare.py out/inputs 1e9
