#!/usr/bin/env bash
# ResNet-18 conv 비교용 실행 파일 두 개를 빌드한다 (컨테이너 안).
#
#   tb/resnet/build.sh <etri 디렉터리> <출력 디렉터리>
#     <출력>/resnet_board : ETRI 보드 런타임(256비트 명령) + fake_driver → HLS C 모델
#     <출력>/resnet_sim   : ETRI 시뮬레이터 런타임 → sim_driver.cc
#
# <etri> 는 ETRI vta_lib 의 일부 (ci/synth.sh 가 복사): include/{simulator,zcu102,Bundle},
# lib/{simulator,zcu102,Bundle}, 3rdparty/{dmlc-core,dlpack}/include. 저장소에는 넣지 않는다.
set -euo pipefail

ETRI=$(cd "${1:?etri dir}" && pwd)
OUTD=$(mkdir -p "${2:?out dir}" && cd "$2" && pwd)
HERE=$(cd "$(dirname "$0")/../.." && pwd)
VITIS_INC=${VITIS_INC:-$(ls -d /tools/Xilinx/*/Vitis/include 2>/dev/null | head -1 || true)}
[ -f "$VITIS_INC/ap_int.h" ] || { echo "ap_int.h 를 못 찾았다 (VITIS_INC=$VITIS_INC)"; exit 1; }
PIDS=()

# ETRI 4코어 구성 (vta_lib CMakeLists.txt 의 zcu102 + NESTC_EVTA_MULTI 값)
CFG="-DVTA_LOG_INP_WIDTH=3 -DVTA_LOG_WGT_WIDTH=3 -DVTA_LOG_ACC_WIDTH=5 -DVTA_LOG_OUT_WIDTH=3
     -DVTA_LOG_BATCH=0 -DVTA_LOG_BLOCK=4 -DVTA_LOG_BLOCK_IN=4 -DVTA_LOG_BLOCK_OUT=4
     -DVTA_LOG_UOP_BUFF_SIZE=16 -DVTA_LOG_OUT_BUFF_SIZE=16 -DVTA_LOG_INP_BUFF_SIZE=15
     -DVTA_LOG_WGT_BUFF_SIZE=18 -DVTA_LOG_ACC_BUFF_SIZE=17 -DVTA_LOG_BUS_WIDTH=7
     -DVTA_DEVICE_NUM=4 -DVTA_COHERENT_ACCESSES=true"
COMMON="-std=c++14 -O2 -w -DVTALIB_ONLY=1 -I$HERE/tb/resnet -I$ETRI/include
        -I$ETRI/3rdparty/dmlc-core/include -I$ETRI/3rdparty/dlpack/include"

OBJ=$(mktemp -d)
trap 'rm -rf "$OBJ"' EXIT
mkdir -p "$OBJ/b" "$OBJ/s"

cc() { g++ "$@" & PIDS+=($!); }   # 병렬 컴파일, 실패는 아래 wait 에서 잡는다

# --- board: ETRI ZCU102 runtime + HLS model ---
BF="$COMMON $CFG -DNESTC_USE_VTASIM=0 -I$ETRI/include/zcu102"
cc $BF -c "$ETRI/lib/Bundle/VTABundle.cpp" -o "$OBJ/b/VTABundle.o"
cc $BF -c "$ETRI/lib/zcu102/api.cc" -o "$OBJ/b/api.o"
cc $BF -c "$HERE/tb/resnet/resnet_main.cc" -o "$OBJ/b/resnet_main.o"
HLS="-std=c++17 -O2 -Wno-unknown-pragmas -I$VITIS_INC -I$HERE/hls"
cc $HLS -c "$HERE/hls/vta.cc" -o "$OBJ/b/vta.o"
cc $HLS -c "$HERE/tb/resnet/fake_driver.cc" -o "$OBJ/b/fake_driver.o"

# --- sim: ETRI simulator runtime (구성은 include/simulator/defines.h) ---
# -O1: 시뮬레이터 ALU 의 int32 시프트가 벡터화되지 않게 (tb/build.sh 와 같은 이유)
SF="${COMMON/-O2/-O1} -DNESTC_USE_VTASIM=1 -I$ETRI/include/simulator"
cc $SF -c "$ETRI/lib/Bundle/VTABundle.cpp" -o "$OBJ/s/VTABundle.o"
cc $SF -c "$HERE/tb/resnet/resnet_main.cc" -o "$OBJ/s/resnet_main.o"
for f in runtime sim_driver sim_tlpp virtual_memory; do
  cc $SF -c "$ETRI/lib/simulator/$f.cc" -o "$OBJ/s/$f.o"
done
for p in "${PIDS[@]}"; do wait "$p"; done

g++ -o "$OUTD/resnet_board" "$OBJ"/b/*.o -lpthread
g++ -o "$OUTD/resnet_sim" "$OBJ"/s/*.o -lpthread
echo "빌드 완료: $OUTD/resnet_board $OUTD/resnet_sim"
