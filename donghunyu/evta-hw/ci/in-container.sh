#!/usr/bin/env bash
# vivado-zcu 컨테이너 안에서 돈다 (synth.sh run 이 부른다). 작업 디렉터리는 evta-hw 사본.
#
#   in-container.sh smoke   작은 설계로 XCZU9EG 합성→배치배선→비트스트림 (라이선스 확인)
#   in-container.sh csim    HLS C 모델 검증: 랜덤 프로그램 3000개 + ResNet-18 conv 10층
#   in-container.sh hls     HLS 합성: fetch/load/compute/store 네 IP (Vitis HLS)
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
  csim)
    # HLS C 모델(hls/vta.cc) 검증 두 가지. ETRI 소스는 synth.sh 가 ../etri 에 복사해 둔다
    # (저장소에는 없다).
    #  1) 랜덤 프로그램 3000개: HLS 모델 대 ETRI 시뮬레이터 (tb/)
    #  2) ResNet-18 conv 10층: ETRI 번들 convolution_wo_tr 를 보드 런타임(256비트 명령)
    #     → HLS 모델과 시뮬레이터 런타임으로 각각 돌려 출력 비교, CPU 참조 conv 와도 비교
    #     (tb/resnet/)
    rc1=0; rc2=0
    bash tb/build.sh ../etri /tmp/evta_tb > out/build.log 2>&1 || rc1=$?
    if [ $rc1 = 0 ]; then
      for seed in 1 2 3; do
        echo "== seed $seed" >> out/csim.log
        /tmp/evta_tb 1000 $seed >> out/csim.log 2>&1 || rc1=$?
      done
    fi
    R=/tmp/evta_rn
    rm -rf $R && mkdir -p $R/b $R/s
    bash tb/resnet/build.sh ../etri $R >> out/build.log 2>&1 || rc2=$?
    if [ $rc2 = 0 ]; then
      $R/resnet_sim $R/s > out/resnet_sim.log 2>&1 || rc2=$?
      $R/resnet_board $R/b > out/resnet_board.log 2>&1 || rc2=$?
      for f in $R/b/*.bin; do
        n=$(basename "$f")
        if cmp -s "$f" "$R/s/$n"; then echo "same  $n"; else echo "DIFF  $n"; rc2=1; fi
      done > out/resnet_cmp.txt
      [ -s out/resnet_cmp.txt ] || rc2=1
    fi
    [ $rc1 = 0 ] && [ $rc2 = 0 ] && rc=0 || rc=1
    [ $rc = 0 ] || tail -30 out/build.log
    secs=$(( $(date +%s) - start ))
    # 로그가 없을 때 grep 이 실패해도 pipefail 로 죽지 않게 한다.
    progs=$( (grep -oE '^programs [0-9]+' out/csim.log 2>/dev/null || true) | awk '{s+=$2} END {print s+0}')
    insns=$( (grep -oE 'insns [0-9]+' out/csim.log 2>/dev/null || true) | awk '{s+=$2} END {print s+0}')
    same=$( (grep -c '^same' out/resnet_cmp.txt 2>/dev/null || true) | head -1)
    ok() { [ "$1" = 0 ] && echo "$2" || echo "**실패** (종료 코드 $1)"; }
    {
      echo
      echo "| 항목 | 값 |"
      echo "|---|---|"
      echo "| 모델 | HLS C 모델, ETRI 보드 형식 (명령 256비트, uop 64비트) |"
      echo "| 구성 | $(sed -n 's/^config: //p' out/csim.log 2>/dev/null | head -1) |"
      echo "| 랜덤 프로그램 | ${progs} 개, 명령 ${insns} 개 — ETRI 시뮬레이터와 $(ok $rc1 '전부 일치') |"
      echo "| ResNet-18 conv | ${same:-0}/10 층 출력이 시뮬레이터와 같음, CPU 참조 conv 와 $(ok $rc2 '전부 일치') |"
      echo "| 걸린 시간 | ${secs} 초 |"
      echo
      echo '```'
      grep -E "^(== seed|programs|RESULT|MISMATCH|FAIL)" out/csim.log 2>/dev/null | head -20 || true
      echo
      grep -vE "^INFO" out/resnet_board.log 2>/dev/null | sed -E 's/, (nonzero|[0-9]+ values|past-end)[^,|]*//g' | head -14 || true
      echo '```'
    } > out/summary.md
    exit $rc ;;
  hls)
    # Vitis HLS 로 fetch/load/compute/store 네 IP 를 합성하고 IP 카탈로그로 내보낸다
    # (TVM hls.tcl 과 같은 나눔). 결과: out/hls_report.md, out/hls.log, out/ip/*.zip
    rc=0
    vsettings=$(ls /tools/Xilinx/*/Vitis/settings64.sh 2>/dev/null | head -1 || true)
    set +u
    # shellcheck disable=SC1090
    [ -n "$vsettings" ] && source "$vsettings"
    set -u
    EVTA_HLS_DIR=hls EVTA_OUT=/tmp/evta_hls vitis-run --mode hls --tcl hls/csynth.tcl > out/hls.log 2>&1 || rc=$?
    if grep -qE "^ERROR" out/hls.log; then rc=1; fi   # vitis-run 이 0 으로 끝나도 ERROR 는 실패
    python3 hls/report.py /tmp/evta_hls > out/hls_report.md || true
    mkdir -p out/ip out/hls_rpt
    for t in fetch load compute store; do
      cp /tmp/evta_hls/evta_$t/soln/impl/ip/*.zip out/ip/ 2>/dev/null || true
      cp /tmp/evta_hls/evta_$t/soln/syn/report/${t}_csynth.rpt out/hls_rpt/ 2>/dev/null || true
    done
    secs=$(( $(date +%s) - start ))
    {
      echo
      echo "Vitis HLS $(vitis-run --version 2>/dev/null | grep -oE 'v?20[0-9]{2}\.[0-9]' | head -1), 칩 xczu9eg-ffvb1156-2-e, 코어 1개(4코어 구성 16/15/18/17), ${secs} 초,"
      echo "결과 $([ $rc = 0 ] && echo '**합성·IP 내보내기 성공**' || echo "**실패** (종료 코드 $rc)"), IP $(ls out/ip/*.zip 2>/dev/null | wc -l)/4 개"
      echo
      cat out/hls_report.md 2>/dev/null || true
      errs=$(grep -E "^(ERROR|CRITICAL WARNING)" out/hls.log | sort -u | head -15 || true)
      if [ -n "$errs" ]; then echo; echo '```'; echo "$errs"; echo '```'; fi
    } > out/summary.md
    exit $rc ;;
  evta)
    echo "4코어 EVTA 설계는 아직 없다 (donghunyu/evta-hw/README.md 의 순서 2)." | tee out/summary.md
    exit 1 ;;
  *) echo "모르는 target: $target"; exit 2 ;;
esac
