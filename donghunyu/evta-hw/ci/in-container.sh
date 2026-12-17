#!/usr/bin/env bash
# vivado-zcu 컨테이너 안에서 돈다 (synth.sh run 이 부른다). 작업 디렉터리는 evta-hw 사본.
#
#   in-container.sh smoke   작은 설계로 XCZU9EG 합성→배치배선→비트스트림 (라이선스 확인)
#   in-container.sh evta    4코어 EVTA (설계가 들어오면)
#
# 결과는 out/ 에: summary.md, vivado.log, 보고서. smoke 의 비트스트림은 지운다
# (핀 배치가 없는 시험 설계라 보드에 올리면 안 된다).
set -euo pipefail

target=${1:?target}
# 2026.1 은 /tools/Xilinx/2026.1/Vivado, 예전 배치는 /tools/Xilinx/Vivado/<판>. 없는 쪽 glob 은
# ls 가 실패하므로 || true 가 없으면 pipefail 때문에 아무 말 없이 여기서 끝난다.
settings=$(ls /tools/Xilinx/*/Vivado/settings64.sh /tools/Xilinx/Vivado/*/settings64.sh 2>/dev/null | head -1 || true)
[ -n "$settings" ] || { echo "Vivado settings64.sh 를 못 찾았다"; exit 1; }
# AMD 의 settings64.sh 는 비어 있는 PYTHONPATH 등을 그대로 읽어서 set -u 에 걸린다.
set +u
# shellcheck disable=SC1090
source "$settings"
set -u
mkdir -p out
start=$(date +%s)

case "$target" in
  smoke)
    rc=0
    vivado -mode batch -nojournal -log out/vivado.log -source ci/smoke.tcl -tclargs out || rc=$?
    rm -f out/*.bit
    secs=$(( $(date +%s) - start ))
    lic=$(grep -E "Feature available|Got license for feature|Checked out|license" out/vivado.log | grep -viE "warning: license|no license" | sort -u | head -8 || true)
    {
      echo
      echo "| 항목 | 값 |"
      echo "|---|---|"
      echo "| 칩 | xczu9eg-ffvb1156-2-e (ZCU102) |"
      echo "| Vivado | $(vivado -version | head -1) |"
      echo "| 결과 | $([ $rc = 0 ] && echo '합성·배치배선·비트스트림 성공' || echo "실패 (종료 코드 $rc)") |"
      echo "| 걸린 시간 | ${secs} 초 |"
      echo
      echo "라이선스 로그:"
      echo '```'
      echo "${lic:-(라이선스 줄 없음)}"
      echo '```'
      [ -f out/utilization.txt ] && { echo; echo '```'; grep -E "CLB LUTs|CLB Registers|Block RAM Tile|DSPs" out/utilization.txt | head -6; echo '```'; }
    } > out/summary.md
    exit $rc ;;
  evta)
    echo "4코어 EVTA 설계는 아직 없다 (donghunyu/evta-hw/README.md 의 순서 1~2)." | tee out/summary.md
    exit 1 ;;
  *) echo "모르는 target: $target"; exit 2 ;;
esac
