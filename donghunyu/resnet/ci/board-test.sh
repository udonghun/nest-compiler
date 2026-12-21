#!/usr/bin/env bash
# ResNet 보드 시험 (ZCU102 VTA/EVTA). .github/workflows/resnet-board.yml 이 단계마다 부른다.
#
#   board-test.sh setup      보드 접속 설정, 보드 확인
#   board-test.sh compiler   서버 ~/nestc-sota 를 이 커밋으로 바꿔 model-compiler 증분 빌드 (약 2분)
#   board-test.sh runtime    보드 ~/nest-compiler-sota 를 이 커밋으로 바꿔 vtalib(4코어용) 빌드
#   board-test.sh single     코어 1개: ResNet-18/50 정답(cat 281, dog 207, zebra 340)과 속도   ← VTA 사용
#   board-test.sh multi      멀티 EVTA: ResNet-18 4코어, ResNet-50 3코어 처리량·CMA·커널 oops  ← VTA 사용
#   board-test.sh restore    ETRI 4코어 회로로 되돌린다 (BITSTREAM 을 바꿔 시험한 뒤)
#   board-test.sh summary    결과 요약을 실행 페이지 Summary 에 쓴다
#
# BITSTREAM (선택): board-bitstream.sh 에 넘길 인자. 기본 multi(ETRI 4코어). 우리가 합성한
#   회로를 시험할 때는 "file /home/xilinx/bitstreams/<이름>.bit <sha256>" (evta-board.yml).
#
# single / multi 실행 중에는 취소하지 않는다. VTA 가 열린 채 끊기면 CMA 가 반납되지 않아 보드를 재부팅해야 한다.
#
# 필요한 환경 변수 (workflow 가 준다): SHA, REPO_URL, GITHUB_WORKSPACE, GITHUB_ENV, RUNNER_TEMP, GITHUB_STEP_SUMMARY
# 서버에 준비해 둔 것: ~/nestc-sota (클론 + build), ~/.ssh/zcu102_key, 도커 이미지 leejaymin/nestc-ssh
# 보드에 준비해 둔 것: ~/nest-compiler-sota (build_aarch64_multi), /root/bitstream/vta4.bit
set -euo pipefail

R=$GITHUB_WORKSPACE/donghunyu/resnet          # 이 폴더 (스크립트·패치·모델 설정)
LOGS=$GITHUB_WORKSPACE/logs
UP=$HOME/nestc-sota                            # 서버의 컴파일러 트리
BOARD_SRC=${BOARD_SRC:-/home/xilinx/nest-compiler-sota}
DOCKER_IMAGE=${DOCKER_IMAGE:-leejaymin/nestc-ssh:latest}
TOOLS_IN_CONTAINER=/src/build/glow/bin
# 시험할 모델: 이 폴더 아래 설정 파일 경로(.conf 뺀 것). 결과 이름은 끝 부분(resnet18 등)을 쓴다.
SINGLE_MODELS=${SINGLE_MODELS:-"단일코어/18/resnet18 단일코어/50/resnet50"}
MULTI_MODELS=${MULTI_MODELS:-"멀티코어/18/resnet18-4core 멀티코어/50/resnet50-3core"}

# ~/.ssh/config 는 건드리지 않고 이 job 전용 설정 파일을 쓴다.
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
  ssh board 'uname -m; grep CmaFree /proc/meminfo'
}

compiler() {
  cd "$UP"
  git fetch -q --no-recurse-submodules "$REPO_URL" "$SHA"
  git checkout -q -f --detach "$SHA"
  git clean -fdq -e build
  git submodule sync -q
  git submodule update -q --init --force
  echo "VTALIB_SHA=$(git -C vta/vtalib rev-parse HEAD)" >> "$GITHUB_ENV"
  echo "nest-compiler $(git log --oneline -1)"
  echo "vta_lib       $(git -C vta/vtalib log --oneline -1)"
  python3 "$R/ci/patch_tiling.py" "$UP"
  docker run --rm -v "$UP":/root/nestc -w /root/nestc/build "$DOCKER_IMAGE" \
    bash -c "ninja model-compiler image-classifier 2>&1 | tail -20"
}

# build_* 디렉터리는 추적되지 않는 파일이라 checkout -f 가 지우지 않는다.
runtime() {
  : "${VTALIB_SHA:?compiler 단계가 먼저 돌아야 한다}"
  cd "$R"
  scp ci/patch_transpose.py ci/patch_relu_rescale.py ci/patch_vta_max_xfer.py board:/home/xilinx/
  ssh board "set -euo pipefail
    cd $BOARD_SRC
    for t in 1 2 3 4 5; do git fetch -q --no-recurse-submodules $REPO_URL $SHA && break; sleep 30; done
    git checkout -q -f --detach $SHA
    git submodule sync -q vta/vtalib
    git submodule update -q --force vta/vtalib
    test \"\$(git -C vta/vtalib rev-parse HEAD)\" = $VTALIB_SHA
    python3 /home/xilinx/patch_transpose.py $BOARD_SRC/vta/vtalib/lib/Bundle/CPUBundle_aarch64.cpp
    python3 /home/xilinx/patch_relu_rescale.py $BOARD_SRC
    python3 /home/xilinx/patch_vta_max_xfer.py $BOARD_SRC
    echo \"--- build_aarch64_multi vtalib ---\"
    make -C $BOARD_SRC/build_aarch64_multi/vta/vtalib -j2 2>&1 | tail -4
    " 2>&1 | tee "$LOGS/board-build.log"
}

# 모델 하나: 서버에서 번들 생성 → 보드로 전송 → 보드 스크립트로 빌드·실행. $1=설정 경로, $2=결과 폴더, $3=보드 폴더, $4=보드 스크립트
one_model() {
  local m=$1 out=$2 bb=$3 runner=$4
  rm -rf "$R/$out"; mkdir -p "$R/$out"
  docker run --rm --user "$(id -u):$(id -g)" \
    -v "$UP":/src -v "$R":/work -w /work "$DOCKER_IMAGE" \
    bash scripts/gen-bundle.sh --conf "$m.conf" \
      --tools "$TOOLS_IN_CONTAINER" --upstream /src --out "/work/$out"
  ssh board "rm -rf $bb; mkdir -p $bb"
  scp "$R/$out"/*.cpp "$R/$out"/*.h "$R/$out"/*.bin "$R/$out"/bundle.conf board:"$bb/"
  ssh board "set -eu; export PATH=\$HOME/bin:\$PATH
    /home/xilinx/$runner --bundle $bb --src $BOARD_SRC --build $BOARD_SRC/build_aarch64_multi"
}

# 회로는 부팅 때 이미 4코어다. 누가 손으로 바꿔 두었을 수 있으니 한 번 더 올린다.
single() {
  cd "$R"
  scp scripts/board-build-run.sh scripts/board-bitstream.sh scripts/board-multi-run.sh \
    scripts/board-setup-multi.sh board:/home/xilinx/
  ssh board "chmod +x /home/xilinx/board-*.sh; /home/xilinx/board-bitstream.sh ${BITSTREAM:-multi}" \
    2>&1 | tee "$LOGS/bitstream.log"
  : > "$LOGS/summary.md"
  local fail=0 m n v
  for m in $SINGLE_MODELS; do
    n=$(basename "$m")
    one_model "$m" "bundle-out/$n" "/home/xilinx/bundles/nc-$n" board-build-run.sh 2>&1 | tee "$LOGS/$n.log" || true
    if grep -q '^== 전부 통과' "$LOGS/$n.log"; then v=통과; else v=실패; fail=1; fi
    { echo "#### $n — $v"; echo '```'
      grep -E '^\s+(OK|FAIL) ' "$LOGS/$n.log" || echo "(결과 줄 없음)"
      echo '```'; } >> "$LOGS/summary.md"
  done
  echo "FAIL=$fail" >> "$GITHUB_ENV"
}

multi() {
  local m n v
  for m in $MULTI_MODELS; do
    n=$(basename "$m")
    one_model "$m" "multi-out/$n" "/home/xilinx/bundles/nc-multi-$n" board-multi-run.sh 2>&1 | tee "$LOGS/multi-$n.log" || true
    if grep -q '^== 전부 통과' "$LOGS/multi-$n.log"; then v=통과; else v=실패; echo "FAIL=1" >> "$GITHUB_ENV"; fi
    { echo "#### $n — $v"; echo '```'
      grep -E '^   (총|장당|처리량|사용량|실행 중)|fpga_buff_|Check failed|^== (중단|실패)' \
        "$LOGS/multi-$n.log" || echo "(측정값 없음)"
      echo '```'; } >> "$LOGS/summary.md"
  done
}

# 시험한 회로가 무엇이든 ETRI 4코어로 되돌린다. VTA 가 아직 열려 있으면
# board-bitstream.sh 가 거부한다(그때는 보드를 재부팅해야 한다).
restore() {
  cd "$R"
  scp scripts/board-bitstream.sh board:/home/xilinx/
  ssh board "chmod +x /home/xilinx/board-bitstream.sh; /home/xilinx/board-bitstream.sh multi"
}

summary() {
  {
    echo '### ResNet 보드 시험 (ZCU102)'
    echo "- 커밋: \`$SHA\`, vta_lib: \`${VTALIB_SHA:-?}\`"
    echo ""
    cat "$LOGS/summary.md" 2>/dev/null || echo '(요약 없음 — 실행 전에 멈췄다)'
  } >> "$GITHUB_STEP_SUMMARY"
  [ "${FAIL:-1}" = 0 ]
}

case "${1:-}" in
  setup|compiler|runtime|single|multi|restore|summary) "$1" ;;
  *) sed -n '2,17p' "$0" >&2; exit 2 ;;
esac
