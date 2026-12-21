#!/usr/bin/env bash
# 우리가 합성한 4코어 EVTA 비트스트림을 보드로 보낸다 (evta-board.yml 이 부른다).
#
#   upload-bit.sh <evta4.bit> <evta-synth run id>
#
# 보드 /home/xilinx/bitstreams/evta4-<run id>.bit 로 복사하고 해시를 맞춘 뒤, 다음 단계가
# board-test.sh single 에서 이 파일을 올리도록 BITSTREAM 을 GITHUB_ENV 에 쓴다.
# 접속 설정은 board-test.sh setup 이 만든 $RUNNER_TEMP/board.conf 를 쓴다.
set -euo pipefail
BIT=${1:?evta4.bit 경로}
RUN=${2:?evta-synth run id}
[ -f "$BIT" ] || { echo "== 실패  $BIT 가 없다 (evta-synth 실행 $RUN 의 산출물)" >&2; exit 1; }
ssh() { command ssh -F "$RUNNER_TEMP/board.conf" "$@"; }
scp() { command scp -F "$RUNNER_TEMP/board.conf" "$@"; }

sha=$(sha256sum "$BIT" | cut -d' ' -f1)
dst=/home/xilinx/bitstreams/evta4-$RUN.bit
echo "== 비트스트림  evta-synth $RUN, $(stat -c %s "$BIT") 바이트, sha256 $sha"
ssh board "mkdir -p /home/xilinx/bitstreams"
scp "$BIT" "board:$dst"
got=$(ssh board "sha256sum $dst" | cut -d' ' -f1)
[ "$got" = "$sha" ] || { echo "== 실패  보드에 복사한 파일의 해시가 다르다" >&2; exit 1; }
echo "BITSTREAM=file $dst $sha" >> "$GITHUB_ENV"
{
  echo "### EVTA 보드 시험 — 우리가 합성한 4코어 회로"
  echo "- 비트스트림: evta-synth 실행 [$RUN](https://github.com/${GITHUB_REPOSITORY:-udonghun/nest-compiler}/actions/runs/$RUN), sha256 \`${sha:0:16}…\`"
  echo "- 비교 기준(ETRI 4코어 회로): ResNet-18 코어 1개 cat 281 / dog 207 / zebra 340, 확신도 0.478113, 장당 91.5 ms ·"
  echo "  ResNet-50 장당 420 ms · ResNet-18 4코어 23.58 img/s"
  echo "- 시험이 끝나면(실패해도) ETRI 4코어 회로로 되돌린다."
  echo
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
echo "== 완료  $dst"
