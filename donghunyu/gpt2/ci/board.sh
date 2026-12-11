#!/usr/bin/env bash
# GPT-2 보드 설치·시험 (ZCU102 VTA). .github/workflows/gpt2-board.yml 이 단계마다 부른다.
#
#   board.sh setup     보드 접속 설정, 서버 컴파일러·보드 런타임 확인
#   board.sh prep      서버: 보정·R8, 층 ONNX(입력 32토큰, 1토큰), 실행기 소스 2개, 시험 입력
#   board.sh compile   서버: VTA 층 번들 (compile_layers.sh vta) — 입력 32토큰 한 벌, 1토큰(KV 캐시용) 한 벌
#   board.sh q8        서버: 같은 프로파일의 CPU int8 번들로 예상 정확도, KV 캐시 실행기 대조
#   board.sh send      보드 ~/gpt2-vta 로 전송 (약 330 MB, 매번 새로 만든다)
#   board.sh run       보드: 빌드 → 정확도 120창 → demo.txt 문장 이어 쓰기 → HF 와 비교   ← VTA 사용
#   board.sh clean     보드: 페이지 캐시 비우기, 오브젝트 파일 정리 (실패해도 항상)
#   board.sh summary   결과 요약을 실행 페이지 Summary 에 쓴다
#
# run 실행 중에는 취소하지 않는다. VTA 가 열린 채 끊기면 CMA 가 반납되지 않아 보드를 재부팅해야 한다.
#
# 서버 의존: ~/gpt2/venv (torch cpu, transformers 4.49, onnx 1.16.2, onnxsim),
#            ~/nestc-sota/build/glow/bin/model-compiler (ResNet 보드 시험이 빌드해 둔 것)
set -euo pipefail

G=$GITHUB_WORKSPACE/donghunyu/gpt2           # 이 폴더
LOGS=$GITHUB_WORKSPACE/logs
PY=$HOME/gpt2/venv/bin/python
UP=$HOME/nestc-sota
BOARD_SRC=/home/xilinx/nest-compiler-sota
# 모델 크기: gpt2 (small, 기본) | gpt2-medium. 파이썬 스크립트는 gpt2cfg.py 가 이 값을 읽는다.
export GPT2_MODEL=${GPT2_MODEL:-gpt2}
case "$GPT2_MODEL" in
  gpt2)
    BOARD_DIR=/home/xilinx/gpt2-vta
    # int8 로 두면 정확도가 가장 많이 떨어지는 층 (서버 시뮬레이션 sim_float.py 로 고름). ARM float 로 계산한다.
    FLOAT_LAYERS=${FLOAT_LAYERS:-l4_fc,l7_fc2}
    NLIN=48; RESIDENT_MB=160; CMA_MIN=150000; LABEL="GPT-2 small (124M)" ;;
  gpt2-medium)
    BOARD_DIR=/home/xilinx/gpt2-medium-vta
    FLOAT_LAYERS=${FLOAT_LAYERS:-l3_fc2}
    # int8 가중치 약 290 MB 는 CMA(256 MB)에 다 들어가지 않는다. 160 MB 만 상주시키고 나머지는 층마다 올렸다 내린다.
    NLIN=96; RESIDENT_MB=160; CMA_MIN=215000; LABEL="GPT-2 medium (355M)" ;;
  *) echo "::error::GPT2_MODEL=$GPT2_MODEL 은 모른다 (gpt2 | gpt2-medium)"; exit 2 ;;
esac

ssh() { command ssh -F "$RUNNER_TEMP/board.conf" "$@"; }
scp() { command scp -F "$RUNNER_TEMP/board.conf" "$@"; }

setup() {
  cat > "$RUNNER_TEMP/board.conf" <<EOF
Host board
  HostName 192.168.1.40
  Port 22
  User xilinx
  IdentityFile $HOME/.ssh/zcu102_key
  IdentitiesOnly yes
  ServerAliveInterval 15
  ServerAliveCountMax 4
  StrictHostKeyChecking accept-new
EOF
  mkdir -p "$LOGS"
  echo "서버 컴파일러 $(git -C "$UP" log --oneline -1)"
  ssh board "echo 보드 런타임 \$(git -C $BOARD_SRC log --oneline -1); grep CmaFree /proc/meminfo"
}

prep() {
  cd "$G"
  rm -rf out
  echo "모델 $LABEL, float 층 $FLOAT_LAYERS, 보드 $BOARD_DIR"
  "$PY" prep_vta.py --out out --float "$FLOAT_LAYERS" 2>&1 | grep -v -iE 'warn|attention mask|Setting' | tee "$LOGS/prep.log"
  "$PY" gen_glue.py --out out
  "$PY" make_s1.py --out out          # KV 캐시용: 같은 층을 입력 1토큰으로
  "$PY" gen_glue.py --out out --kv
}

compile() {
  cd "$G"
  JOBS=12 ./compile_layers.sh vta out/vta | tee "$LOGS/compile.log"
  LAYERS=out/layers1 JOBS=12 ./compile_layers.sh vta out/vta1 | sed 's/^vta:/vta (1토큰):/' | tee -a "$LOGS/compile.log"
}

q8() {
  cd "$G"
  JOBS=12 ./compile_layers.sh q8 out/q8 | tail -1
  OMP_NUM_THREADS=4 ./run_server.sh out/q8 2>&1 | grep -v -i warning | tail -3 | tee "$LOGS/server-q8.log"
  LAYERS=out/layers1 PROF=out/vta1 JOBS=12 ./compile_layers.sh q8 out/q81 | tail -1
  OMP_NUM_THREADS=4 ./run_server.sh out/q81 gpt2_kv 2>&1 | grep -v -i warning | tail -3 | tee "$LOGS/server-q8-kv.log"
}

send() {
  cd "$G/out"
  rm -rf pack; mkdir -p pack/layers pack/layers1 pack/glue pack/inputs pack/tokenizer
  local d n td s
  for s in "" 1; do
    for d in vta$s/*/; do
      n=$(basename "$d"); mkdir -p "pack/layers$s/$n"
      cp "$d/$n.cpp" "$d/$n.h" "$d/$n.weights.bin" "$d/VTARuntime.h" "pack/layers$s/$n/"
    done
  done
  cp glue/gpt2_run.cpp glue/gpt2_kv.cpp glue/glue.bin glue/st.bin glue/float.bin glue/head.bin glue/wpe.bin pack/glue/
  cp inputs/x_*.bin pack/inputs/
  cp ../board-gpt2.sh ../gpt2_chat.py ../demo.txt ../rt_patch.py pack/
  td=$(dirname "$(ls "$HOME"/.cache/huggingface/hub/models--gpt2/snapshots/*/vocab.json | head -1)")
  cp -L "$td/vocab.json" "$td/merges.txt" pack/tokenizer/
  du -sh pack
  ssh board "rm -rf $BOARD_DIR && mkdir -p $BOARD_DIR"
  tar -C pack -cf - . | ssh board "tar -C $BOARD_DIR -xf -"
}

run() {
  set +e
  ssh board "bash $BOARD_DIR/board-gpt2.sh --dir $BOARD_DIR --src $BOARD_SRC --build $BOARD_SRC/build_aarch64_multi --resident $RESIDENT_MB --cma-min $CMA_MIN ${MIN_TILE:+--min-tile $MIN_TILE}" \
    2>&1 | tee "$LOGS/board.log"
  set -e
  mkdir -p "$G/out/board"
  scp "board:$BOARD_DIR/inputs/*.logits" "$G/out/board/" || true
  cp "$G"/out/inputs/ref_*.npy "$G/out/board/"
  "$PY" "$G/compare.py" "$G/out/board" 1e9 | tee "$LOGS/board-compare.log"
  mkdir -p "$G/out/board_kv"
  scp "board:$BOARD_DIR/inputs_kv/*.logits" "$G/out/board_kv/" || true
  cp "$G"/out/inputs/ref_t*.npy "$G/out/board_kv/"
  "$PY" "$G/compare.py" "$G/out/board_kv" 1e9 | tee "$LOGS/board-compare-kv.log"
  # KV 캐시 실행기와 창 단위 실행기의 다음 토큰이 같은지 (같은 시험 창)
  "$PY" - "$G/out/board" "$G/out/board_kv" <<'PY' | tee -a "$LOGS/board-compare-kv.log"
import glob, os, sys
import numpy as np
a, b = sys.argv[1], sys.argv[2]
fs = sorted(glob.glob(b + "/x_t*.logits"))
same = sum(int(np.fromfile(f, np.float32).argmax() == np.fromfile(os.path.join(a, os.path.basename(f)), np.float32).argmax())
           for f in fs if os.path.exists(os.path.join(a, os.path.basename(f))))
print(f"[KV 대 창 단위] 다음 토큰 같음 {same}/{len(fs)}")
PY
  if [ -n "${MIN_TILE:-}" ]; then
    # 실험: 최소 타일을 바꾼 런타임의 창 단위 정확도
    local t
    for t in fc1 fc2 h8 kv_h8; do
      mkdir -p "$G/out/board_$t"
      scp "board:$BOARD_DIR/inputs_$t/*.logits" "$G/out/board_$t/" || true
      case $t in kv_*) cp "$G"/out/inputs/ref_t*.npy "$G/out/board_$t/" ;; *) cp "$G"/out/inputs/ref_*.npy "$G/out/board_$t/" ;; esac
      "$PY" "$G/compare.py" "$G/out/board_$t" 1e9 | sed 's/^/[실험 '"$t"'] /' | tee "$LOGS/board-compare-$t.log"
    done
  fi
  grep -q '^== 실행 완료' "$LOGS/board.log"
}

clean() {
  ssh board "sync; echo 3 | sudo tee /proc/sys/vm/drop_caches >/dev/null; grep CmaFree /proc/meminfo; rm -rf $BOARD_DIR/layers/*/*.o $BOARD_DIR/layers1/*/*.o" || true
}

summary() {
  {
    echo '### GPT-2 보드 시험 (ZCU102 VTA)'
    echo "- 모델: $LABEL, 입력 32토큰, 다음 토큰 top-1 을 HF fp32 와 비교"
    echo '  (시험 = 고정 문장 20창, 보류 = 보정에 안 쓴 생성 문장 100창)'
    echo "- Linear ${NLIN}개 중 $FLOAT_LAYERS 를 뺀 층은 VTA int8 (R8 채널별 스케일 이동)"
    echo "- VTA 가중치는 CMA 에 ${RESIDENT_MB} MB 까지 상주, 넘는 층은 실행할 때마다 올렸다 내림"
    echo '- LayerNorm·어텐션·GELU·lm_head 와 float 층은 ARM float (OpenMP 4코어)'
    echo ''
    echo '| 항목 | 값 |'
    echo '|---|---|'
    echo "| 서버 CPU int8 (예상) | $(grep -o 'top-1 일치 .*)' "$LOGS/server-q8.log" 2>/dev/null || echo -) |"
    echo "| 보드 VTA | $(grep -o 'top-1 일치 .*)' "$LOGS/board-compare.log" 2>/dev/null || echo -) |"
    echo "| 보드 창당 시간 | $(grep '^창당 평균' "$LOGS/board.log" 2>/dev/null | sed 's/^창당 평균 //' || echo -) |"
    echo "| 서버 KV 캐시 (시험 20창) | $(grep -o 'top-1 일치 .*)' "$LOGS/server-q8-kv.log" 2>/dev/null || echo -) |"
    echo "| 보드 KV 캐시 (시험 20창) | $(grep -o 'top-1 일치 .*)' "$LOGS/board-compare-kv.log" 2>/dev/null || echo -), $(grep -o '다음 토큰 같음 .*' "$LOGS/board-compare-kv.log" 2>/dev/null || echo -) (창 단위와) |"
    echo "| 보드 KV 토큰당 시간 | $(grep '^토큰당 평균' "$LOGS/board.log" 2>/dev/null | sed 's/^토큰당 평균 //' || echo -) |"
    echo "| CMA | $(grep 'CMA 여유' "$LOGS/board.log" 2>/dev/null | sed 's/^ *//' | paste -sd ' / ' || echo -) |"
    echo "| 커널 oops | $(grep -o '커널 oops [0-9]*건' "$LOGS/board.log" 2>/dev/null || echo -) |"
    echo ''
    echo '#### 문장 이어 쓰기 (보드 VTA, 30토큰)'
    echo '```'
    sed -n '/^== 문장 이어 쓰기/,/CMA 여유 .*실행 뒤/p' "$LOGS/board.log" 2>/dev/null | sed '1d;$d' || true
    echo '```'
  } >> "$GITHUB_STEP_SUMMARY"
}

case "${1:-}" in
  setup|prep|compile|q8|send|run|clean|summary) "$1" ;;
  *) sed -n '2,15p' "$0" >&2; exit 2 ;;
esac
