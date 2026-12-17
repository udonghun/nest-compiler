#!/usr/bin/env bash
# 합성 러너(서버 sota-AIP, 계정 ehdgns)에서 돈다. Vivado 는 도커 컨테이너 vivado-zcu 안에 있다.
#
#   synth.sh check            컨테이너가 떠 있고 MAC·라이선스·Vivado 가 있는지
#   synth.sh run <target>     체크아웃을 컨테이너 볼륨으로 복사해 그 안에서 합성
#   synth.sh summary <target> out/ 의 보고서를 Actions 요약에 쓴다
#
# 컨테이너 볼륨 ~/vivado-zcu/work 가 컨테이너 안 /work 다. 실행마다
# /work/ci/<run id> 에 소스를 두고, 끝나면 결과를 체크아웃의 out/ 로 가져온다.
set -euo pipefail

NAME=vivado-zcu
MAC=02:5a:43:55:39:01
HOSTWORK=${HOME}/vivado-zcu/work
RUN=${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}
SRC=$(cd "$(dirname "$0")/.." && pwd)        # donghunyu/evta-hw
TOP=$(cd "$SRC/../.." && pwd)                # 체크아웃 루트
OUT=$TOP/out

die() { echo "== 실패  $*" >&2; exit 1; }

case "${1:-}" in
  check)
    docker ps --format '{{.Names}}' | grep -qx "$NAME" || die "컨테이너 $NAME 이 떠 있지 않다 (~/vivado-zcu/docker/run.sh up)"
    mac=$(docker exec "$NAME" cat /sys/class/net/eth0/address)
    [ "$mac" = "$MAC" ] || die "컨테이너 MAC 이 $mac 이다. 라이선스는 $MAC 용이다"
    docker exec "$NAME" test -f /home/sota/.Xilinx/Xilinx.lic || die "라이선스 파일이 없다 (~/vivado-zcu/xilinx/Xilinx.lic)"
    exp=$(docker exec "$NAME" grep -ohE 'Vivado_ML_Enterprise_Edition [^ ]+ [^ ]+ [0-9]+-[a-z]+-[0-9]+' /home/sota/.Xilinx/Xilinx.lic | head -1 | awk '{print $4}')
    echo "   MAC $mac, 라이선스 만료 ${exp:-?}"
    docker exec "$NAME" bash -lc 'ls /tools/Xilinx/*/Vivado/settings64.sh /tools/Xilinx/Vivado/*/settings64.sh 2>/dev/null | head -1' | grep -q . \
      || die "Vivado 가 아직 설치되지 않았다"
    pgrep -f "xsetup -a" >/dev/null && die "Vivado 설치가 아직 돌고 있다" || true ;;
  run)
    target=${2:?target}
    rm -rf "$HOSTWORK/ci/$RUN" && mkdir -p "$HOSTWORK/ci/$RUN"
    cp -a "$SRC" "$HOSTWORK/ci/$RUN/evta-hw"
    if [ "$target" = csim ]; then
      # 비교 기준인 ETRI 시뮬레이터. 저장소에 넣지 않고 서버의 상류 체크아웃에서 가져온다.
      U=${ETRI_SRC:-$HOME/nestc-upstream/vta/vtalib}
      E=$HOSTWORK/ci/$RUN/etri
      [ -f "$U/lib/simulator/sim_driver.cc" ] || die "ETRI 시뮬레이터 소스가 없다 ($U)"
      # 시뮬레이터, 보드 런타임(zcu102), conv 번들(VTABundle) — tb/ 와 tb/resnet/ 이 쓴다.
      mkdir -p "$E/include" "$E/lib/Bundle" "$E/3rdparty/dmlc-core" "$E/3rdparty/dlpack"
      cp -a "$U/include/simulator" "$U/include/zcu102" "$U/include/Bundle" "$E/include/"
      cp -a "$U/lib/simulator" "$U/lib/zcu102" "$E/lib/"
      cp "$U/lib/Bundle/VTABundle.cpp" "$E/lib/Bundle/"
      cp -a "$U/3rdparty/dmlc-core/include" "$E/3rdparty/dmlc-core/"
      cp -a "$U/3rdparty/dlpack/include" "$E/3rdparty/dlpack/"
    fi
    rc=0
    docker exec -w "/work/ci/$RUN/evta-hw" "$NAME" bash ci/in-container.sh "$target" || rc=$?
    rm -rf "$OUT" && mkdir -p "$OUT"
    cp -a "$HOSTWORK/ci/$RUN/evta-hw/out/." "$OUT/" 2>/dev/null || true
    # 실행 디렉터리는 마지막 3개만 남긴다 (Vivado 프로젝트가 수 GB 가 된다).
    ls -1dt "$HOSTWORK"/ci/*/ 2>/dev/null | tail -n +4 | xargs -r rm -rf
    exit $rc ;;
  summary)
    target=${2:?target}
    {
      echo "## EVTA ($target)"
      if [ -f "$OUT/summary.md" ]; then cat "$OUT/summary.md"; else echo "요약이 없다 — 앞 단계 로그를 본다."; fi
    } >> "${GITHUB_STEP_SUMMARY:-/dev/stdout}" ;;
  *) sed -n '2,7p' "$0"; exit 2 ;;
esac
