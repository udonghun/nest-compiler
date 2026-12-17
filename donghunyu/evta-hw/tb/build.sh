#!/usr/bin/env bash
# HLS C 모델 대 ETRI 시뮬레이터 비교 테스트벤치를 g++ 로 빌드한다 (컨테이너 안).
#
#   tb/build.sh <etri 디렉터리> <출력 실행 파일>
#
# <etri> 는 ETRI vta_lib 의 일부다 (ci/synth.sh 가 서버의 ~/nestc-upstream 에서 복사):
#   include/simulator/  include/zcu102/vta/hw_spec.h  lib/simulator/
#   3rdparty/dmlc-core/include  3rdparty/dlpack/include
# ETRI 소스는 저장소에 넣지 않는다.
set -euo pipefail

ETRI=$(cd "${1:?etri dir}" && pwd)
BIN=${2:?output}
HERE=$(cd "$(dirname "$0")/.." && pwd)
VITIS_INC=${VITIS_INC:-$(ls -d /tools/Xilinx/*/Vitis/include 2>/dev/null | head -1 || true)}
[ -f "$VITIS_INC/ap_int.h" ] || { echo "ap_int.h 를 못 찾았다 (VITIS_INC=$VITIS_INC)"; exit 1; }

# 시험하는 비트스트림 구성: ETRI 4코어 zcu102_4_1x16_i8w8a32_16_15_18_17
CFG="-DVTA_LOG_INP_WIDTH=3 -DVTA_LOG_WGT_WIDTH=3 -DVTA_LOG_ACC_WIDTH=5 -DVTA_LOG_OUT_WIDTH=3
     -DVTA_LOG_BATCH=0 -DVTA_LOG_BLOCK=4 -DVTA_LOG_BLOCK_IN=4 -DVTA_LOG_BLOCK_OUT=4
     -DVTA_LOG_UOP_BUFF_SIZE=16 -DVTA_LOG_INP_BUFF_SIZE=15 -DVTA_LOG_WGT_BUFF_SIZE=18
     -DVTA_LOG_ACC_BUFF_SIZE=17 -DVTA_LOG_BUS_WIDTH=7"

OBJ=$(mktemp -d)
trap 'rm -rf "$OBJ"' EXIT

# 1) ETRI 시뮬레이터 (128비트 명령, 32비트 uop; 구성은 include/simulator/defines.h).
#    -O1: 시뮬레이터의 int32 시프트를 벡터화하지 않게 한다 (벡터 시프트는 32 이상에서 x86 스칼라와 다르다).
SIMINC="-I$ETRI/include/simulator -I$ETRI/3rdparty/dmlc-core/include -I$ETRI/3rdparty/dlpack/include -I$HERE/tb"
for f in sim_driver sim_tlpp virtual_memory; do
  g++ -std=c++14 -O1 -w $SIMINC -c "$ETRI/lib/simulator/$f.cc" -o "$OBJ/$f.o"
done
g++ -std=c++14 -O1 -w $SIMINC -c "$HERE/tb/etri_ref.cc" -o "$OBJ/etri_ref.o"

# 2) ETRI 런타임의 zcu102 구조체로 인코딩 (256비트 명령, 64비트 uop)
g++ -std=c++14 -O2 -w $CFG -I"$ETRI/include/zcu102/vta" -I"$HERE/tb" -c "$HERE/tb/enc_evta.cc" -o "$OBJ/enc_evta.o"

# 3) HLS C 모델과 테스트 본체
HLSFLAGS="-std=c++17 -O2 -Wno-unknown-pragmas -I$VITIS_INC -I$HERE/hls -I$HERE/tb"
g++ $HLSFLAGS -c "$HERE/hls/vta.cc" -o "$OBJ/vta.o"
g++ $HLSFLAGS -c "$HERE/tb/tb_main.cc" -o "$OBJ/tb_main.o"

g++ -o "$BIN" "$OBJ"/*.o -lpthread
echo "빌드 완료: $BIN"
