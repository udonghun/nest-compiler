#!/usr/bin/env bash
# GPT-2 문장 이어 쓰기 (ZCU102 VTA). .github/workflows/gpt2-chat.yml 의 입력 폼이 단계마다 부른다.
#
#   chat.sh check    입력값 검사 (토큰 1~200, 온도 0.1~2.0, 시드 정수, 문장 1000자 이하)
#   chat.sh setup    보드 접속 설정, 보드에 모델(~/gpt2-vta)이 있는지 확인, gpt2_chat.py 전송, CMA 확인
#   chat.sh run      보드에서 문장 이어 쓰기 → 결과를 실행 페이지 Summary 에   ← VTA 사용
#
# 입력은 환경 변수로 받는다: PROMPT, TOKENS, MODE, TEMP, SEED, GPT2_MODEL (셸에 직접 끼우지 않는다)
# 보드 모델은 gpt2-board 가 만들어 둔 것을 쓴다. 컴파일은 하지 않는다.
# run 실행 중에는 취소하지 않는다. VTA 가 열린 채 끊기면 CMA 가 반납되지 않아 보드를 재부팅해야 한다.
set -euo pipefail

G=$GITHUB_WORKSPACE/donghunyu/gpt2
case "${GPT2_MODEL:-gpt2}" in
  gpt2)        BOARD_DIR=/home/xilinx/gpt2-vta;        CMA_MIN=150000; LABEL="GPT-2 small" ;;
  gpt2-medium) BOARD_DIR=/home/xilinx/gpt2-medium-vta; CMA_MIN=215000; LABEL="GPT-2 medium" ;;
  *) echo "::error::모델은 gpt2 또는 gpt2-medium"; exit 1 ;;
esac

ssh() { command ssh -F "$RUNNER_TEMP/board.conf" "$@"; }
scp() { command scp -F "$RUNNER_TEMP/board.conf" "$@"; }

check() {
  [[ "$TOKENS" =~ ^[0-9]+$ ]] && [ "$TOKENS" -ge 1 ] && [ "$TOKENS" -le 200 ] || { echo "::error::토큰 수는 1~200"; exit 1; }
  [[ "$TEMP" =~ ^[0-9]*\.?[0-9]+$ ]] || { echo "::error::온도는 숫자 (예: 0.8)"; exit 1; }
  awk -v t="$TEMP" 'BEGIN{exit !(t >= 0.1 && t <= 2.0)}' || { echo "::error::온도는 0.1~2.0"; exit 1; }
  [[ "$SEED" =~ ^[0-9]+$ ]] || { echo "::error::시드는 0 이상의 정수"; exit 1; }
  [ "${#PROMPT}" -le 1000 ] || { echo "::error::문장이 너무 깁니다 (1000자 이하)"; exit 1; }
  echo "모델: $LABEL"; echo "문장: $PROMPT"; echo "토큰 $TOKENS, $MODE, 온도 $TEMP, 시드 $SEED"
}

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
  ssh board "test -x $BOARD_DIR/gpt2_run" || {
    echo "::error::보드에 모델이 없습니다. 먼저 Actions → gpt2-board → Run workflow ($LABEL) 를 한 번 돌리세요."; exit 1; }
  scp "$G/gpt2_chat.py" "board:$BOARD_DIR/"
  ssh board "sync; echo 3 | sudo tee /proc/sys/vm/drop_caches >/dev/null
    c=\$(awk '/^CmaFree/{print \$2}' /proc/meminfo); echo \"CMA 여유 \$c kB\"
    [ \"\$c\" -ge $CMA_MIN ] || { echo 'CMA 가 모자랍니다 (보드 재부팅 필요)'; exit 1; }"
}

run() {
  check >/dev/null   # 이 단계만 따로 불려도 입력을 다시 검사한다
  local args="-n $TOKENS --temp $TEMP --seed $SEED" out=$RUNNER_TEMP/chat-out.txt
  case "$MODE" in greedy*) args="$args --greedy" ;; esac
  set +e
  printf '%s' "$PROMPT" | ssh board "cd $BOARD_DIR && sudo OMP_NUM_THREADS=4 python3 gpt2_chat.py --stdin $args" | tee "$out"
  set -e
  {
    echo "### $LABEL 문장 이어 쓰기 (ZCU102 VTA)"
    echo "- 입력: \`$PROMPT\`"
    echo "- 토큰 $TOKENS, $MODE, 온도 $TEMP, 시드 $SEED"
    echo ''
    echo '```text'
    grep -v '^  \[' "$out" || true
    echo '```'
    echo ''
    grep '^  \[' "$out" | sed 's/^  /- /' || true
  } >> "$GITHUB_STEP_SUMMARY"
  grep -q '생성 [0-9]* 토큰' "$out"
}

case "${1:-}" in
  check|setup|run) "$1" ;;
  *) sed -n '2,10p' "$0" >&2; exit 2 ;;
esac
