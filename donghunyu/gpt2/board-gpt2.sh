#!/usr/bin/env bash
# 보드(ZCU102)에서 GPT-2 VTA 층 번들과 실행기를 빌드하고, 시험 창 정확도와 문장 이어 쓰기 데모를 돌린다.
#
#   board-gpt2.sh --dir ~/gpt2-vta --src ~/nest-compiler-sota --build ~/nest-compiler-sota/build_aarch64_multi
#
# --dir 구조 (서버의 workflow 가 보낸다)
#   layers/<층>/<층>.cpp .h .weights.bin VTARuntime.h      VTA 층 번들, 입력 32토큰 (float 층은 없음)
#   layers1/<층>/...                                       같은 층, 입력 1토큰 (KV 캐시 실행기용)
#   glue/gpt2_run.cpp gpt2_kv.cpp glue.bin st.bin float.bin head.bin wpe.bin
#   inputs/x_*.bin   tokenizer/vocab.json merges.txt   gpt2_chat.py   demo.txt (한 줄에 문장 하나)
# 결과: inputs/x_*.bin.logits, run.log("창당 평균"), inputs_kv/x_t*.bin.logits, run_kv.log("토큰당 평균"), demo.log
#
# VTA 런타임: 보드의 libVTABundle.a 사본에 rt_patch.py 를 적용한 것(빠른 런타임)으로 gpt2_run, gpt2_kv 를 링크한다.
# 원래 라이브러리로 링크한 gpt2_run_ref, gpt2_kv_ref 도 만들어, 같은 입력의 logits 가 비트 단위로 같은지 매번 확인한다.
# (자세한 것: docs/perf-log.md)
#
# 실행 중에 중단하지 않는다. VTA 가 열린 채 죽으면 CMA 가 반납되지 않아 재부팅해야 한다.
set -euo pipefail

DIR=; SRC=; BUILD=; RES=160; CMA_MIN=150000; MINT=1
while [ $# -gt 0 ]; do
  case "$1" in
    --dir) DIR=$2; shift 2 ;; --src) SRC=$2; shift 2 ;; --build) BUILD=$2; shift 2 ;;
    --resident) RES=$2; shift 2 ;;   # VTA 가중치 CMA 상주 한도(MB). 넘는 층은 실행할 때마다 올렸다 내린다
    --cma-min) CMA_MIN=$2; shift 2 ;;  # 실행 전 CmaFree 최소값(kB)
    --min-tile) MINT=$2; shift 2 ;;    # 빠른 런타임의 최소 출력 타일(원래 7, 기본 1)
    *) echo "모르는 인자: $1" >&2; exit 2 ;;
  esac
done
[ -n "$DIR" ] && [ -n "$SRC" ] && [ -n "$BUILD" ] || { sed -n '2,13p' "$0" >&2; exit 2; }
cd "$DIR"

findone() { find "$BUILD" -name "$1" -type f 2>/dev/null | head -1; }
LIB_BUNDLE=$(findone libVTABundle.a); LIB_RT=$(findone libvta_runtime.a)
[ -n "$LIB_BUNDLE" ] && [ -n "$LIB_RT" ] || { echo "VTA 라이브러리를 찾지 못했다 ($BUILD)" >&2; exit 1; }
ACL=()
for l in libarm_compute-static.a libarm_compute_core-static.a libarm_compute_graph-static.a; do
  p=$(find "$SRC" "$BUILD" -name "$l" -type f 2>/dev/null | head -1) || true
  [ -n "${p:-}" ] && ACL+=("$p")
done
V=$SRC/vta/vtalib
INC=(-I"$V/include" -I"$V/include/zcu102" -I"$V/include/zcu102/vta" -I"$V/include/Bundle"
     -I"$SRC/vta/3rdparty/dlpack/include" -I"$SRC/vta/3rdparty/dmlc-core/include")
CXXFLAGS=(-w -O3 -DNDEBUG -march=native -std=c++14)

# build <번들 폴더> <실행기 이름>: 층 번들과 glue/<이름>.cpp 를 컴파일해 ./<이름> 으로 링크한다
build() {
  local LD=$1 EXE=$2
  echo "== 컴파일 ($EXE: VTA 층 $(ls $LD | wc -l)개 + 실행기)"
  ls $LD | xargs -P 3 -I{} sh -c "c++ ${CXXFLAGS[*]} ${INC[*]} -I$LD/{} -c $LD/{}/{}.cpp -o $LD/{}/{}.o"
  local LINC; LINC=$(for d in $LD/*/; do printf -- '-I%s ' "$d"; done)
  c++ "${CXXFLAGS[@]}" -fopenmp "${INC[@]}" $LINC -DUSE_VTA -c glue/$EXE.cpp -o glue/$EXE.o
  c++ "${CXXFLAGS[@]}" -fopenmp glue/$EXE.o $LD/*/*.o -o $EXE \
    "$LIB_BUNDLE" -lpng "$LIB_RT" "${ACL[@]}" \
    /usr/lib/llvm-8.0/lib/libLLVMSupport.a -lz -lrt -ldl -ltinfo -lm \
    /usr/lib/llvm-8.0/lib/libLLVMDemangle.a -lpthread -lglog -lgflags -lpthread -lgomp -lcma
}
# relink <번들 폴더> <실행기 이름> <새 이름> <libVTABundle.a>: 같은 오브젝트를 다른 VTA 런타임과 다시 링크한다
relink() {
  local LD=$1 EXE=$2 OUT=$3 LB=$4
  c++ "${CXXFLAGS[@]}" -fopenmp glue/$EXE.o $LD/*/*.o -o $OUT \
    "$LB" -lpng "$LIB_RT" "${ACL[@]}" \
    /usr/lib/llvm-8.0/lib/libLLVMSupport.a -lz -lrt -ldl -ltinfo -lm \
    /usr/lib/llvm-8.0/lib/libLLVMDemangle.a -lpthread -lglog -lgflags -lpthread -lgomp -lcma
}
t0=$(date +%s)
build layers gpt2_run
KV=0; if [ -d layers1 ] && [ -f glue/gpt2_kv.cpp ]; then build layers1 gpt2_kv; KV=1; fi
# 빠른 런타임: 보드 빌드와 같은 플래그(flags.make)로 rt_patch.py 를 적용한 VTABundle.cpp 사본을 컴파일해
# libVTABundle.a 사본에 넣는다. 층 번들 오브젝트는 같고 런타임만 다르다.
#   - conv_kernel 최소 출력 타일 7x7 -> 1x1 (GPT-2 1x1 Conv 는 타일이 1x32 / 1x1)
#   - 누산기에 bias 자리 남기기 (nFilterinLoop <= ACC/(타일+1))
#   - 1x1 Conv 전용 경로 conv_fc: 가중치를 입력 채널 여러 블록씩 이어서 읽는다
FM=$(find "$BUILD" -path '*VTABundle.dir/flags.make' | head -1)
RFLAGS=$(sed -n 's/^CXX_FLAGS = //p' "$FM")
RDEFS=$(sed -n 's/^CXX_DEFINES = //p' "$FM" | grep -oE -- '-D(VTA|NESTC|DMLC|GLOW_WITH)[A-Za-z0-9_]*(=[^ ]*)?' | tr '\n' ' ')
RINCS=$(sed -n 's/^CXX_INCLUDES = //p' "$FM")
rm -rf rt; mkdir rt
python3 rt_patch.py "$MINT" "$V/lib/Bundle/VTABundle.cpp" rt/VTABundle.cpp
( cd rt && c++ $RFLAGS $RDEFS $RINCS -w -c VTABundle.cpp -o VTABundle.cpp.o && cp "$LIB_BUNDLE" libVTABundle.a && ar r libVTABundle.a VTABundle.cpp.o )
mv gpt2_run gpt2_run_ref; relink layers gpt2_run gpt2_run rt/libVTABundle.a
[ $KV = 0 ] || { mv gpt2_kv gpt2_kv_ref; relink layers1 gpt2_kv gpt2_kv rt/libVTABundle.a; }
echo "   빌드 $(( $(date +%s) - t0 )) 초 (빠른 런타임 gpt2_run$([ $KV = 0 ] || echo ', gpt2_kv'), 원래 런타임 *_ref)"

# 페이지 캐시가 CMA 영역을 차지하면 CmaFree 가 바닥으로 보인다(12/11 실측 3,964 kB).
# 실행 전에 비우고 잰다. 상주 가중치(--resident, 최대 160 MB) + 명령 큐 약 45 MB 가 필요하다.
export GPT2_RESIDENT_MB=$RES
echo "$RES" > resident_mb   # gpt2_chat.py 가 읽는다
cma() { awk '/^CmaFree/{print $2}' /proc/meminfo; }
sync; echo 3 | sudo tee /proc/sys/vm/drop_caches >/dev/null
CMA=$(cma)
echo "   CMA 여유 ${CMA} kB (실행 전)"
[ "$CMA" -ge "$CMA_MIN" ] || { echo "== 중단  CMA 가 모자란다 (보드 재부팅 필요)"; exit 1; }
N0=$(sudo dmesg | wc -l)

# go <실행기> <번들 폴더> <입력 폴더> <원본 glob> <로그> [환경변수...]: 입력을 새 폴더에 복사해 돌리고 요약 줄을 찍는다
go() {
  local exe=$1 ld=$2 dir=$3 glob=$4 log=$5; shift 5
  rm -rf $dir; mkdir $dir; cp $glob $dir/
  sudo GPT2_RESIDENT_MB=$RES OMP_NUM_THREADS=4 "$@" ./$exe $ld glue $dir/*.bin > $log 2>&1 || true
  sudo chown -R "$(id -u):$(id -g)" $dir $log
  grep -E '^(적재|창당|토큰당|VTA 층)' $log || tail -20 $log
}
same() { local a=$1 b=$2 n=0 k=0 f; for f in $a/*.logits; do k=$((k+1)); cmp -s "$f" "$b/$(basename "$f")" && n=$((n+1)); done; echo "$n/$k"; }
NW=$(ls inputs/x_*.bin | wc -l); NT=$(ls inputs/x_t*.bin | wc -l)

# 1) 원래 런타임 + float lm_head: 비트 대조의 기준
echo "== 원래 런타임 (기준): 창 단위 ${NW}개"
go gpt2_run_ref layers inputs_ref "inputs/x_*.bin" run_ref.log GPT2_HEAD=f32
[ $KV = 0 ] || { echo "== 원래 런타임 (기준): KV 캐시 ${NT}창"; go gpt2_kv_ref layers1 inputs_kv_ref "inputs/x_t*.bin" run_kv_ref.log GPT2_HEAD=f32; }
# 2) 빠른 런타임 + float lm_head: VTA 결과가 원래와 비트 단위로 같아야 한다
echo "== 빠른 런타임, float lm_head: 창 단위 (원래 런타임과 비트 대조)"
go gpt2_run layers inputs_f32 "inputs/x_*.bin" run_f32.log GPT2_HEAD=f32
echo "   logits 비트 일치 $(same inputs_ref inputs_f32) (원래 런타임과)"
if [ $KV = 1 ]; then
  echo "== 빠른 런타임, float lm_head: KV 캐시 (원래 런타임과 비트 대조)"
  go gpt2_kv layers1 inputs_kv_f32 "inputs/x_t*.bin" run_kv_f32.log GPT2_HEAD=f32
  echo "   logits 비트 일치 $(same inputs_kv_ref inputs_kv_f32) (원래 런타임과)"
fi
# 3) 실제로 쓰는 설정 (빠른 런타임 + lm_head int8 후보 512개 -> float): 정확도는 서버에서 HF 와 top-1 로 본다
echo "== 정확도 (VTA, 시험 창 ${NW}개, 실사용 설정)"
rm -f inputs/*.logits
sudo GPT2_RESIDENT_MB=$RES OMP_NUM_THREADS=4 ./gpt2_run layers glue inputs/x_*.bin > run.log 2>&1 || true
sudo chown -R "$(id -u):$(id -g)" inputs run.log
grep -E '^(적재|창당|VTA 층)' run.log || tail -20 run.log
if [ $KV = 1 ]; then
  # 같은 시험 창을 KV 캐시 실행기로 한 토큰씩 넣는다. 결과(다음 토큰)는 창 단위와 같아야 한다.
  echo "== KV 캐시 (VTA, 시험 창 ${NT}개를 한 토큰씩, 실사용 설정)"
  go gpt2_kv layers1 inputs_kv "inputs/x_t*.bin" run_kv.log
fi

echo "== 문장 이어 쓰기 데모 (VTA)"
: > demo.log
if [ -f demo.txt ]; then
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    { echo "### greedy: $line"; sudo GPT2_RESIDENT_MB=$RES OMP_NUM_THREADS=4 python3 gpt2_chat.py "$line" -n 30 --greedy
      echo "### top-k 40, temp 0.8: $line"; sudo GPT2_RESIDENT_MB=$RES OMP_NUM_THREADS=4 python3 gpt2_chat.py "$line" -n 30 --seed 7
    } >> demo.log 2>&1 || true
  done < demo.txt
  # 속도 비교: 첫 문장을 예전 방식(32토큰 창을 매번 다시 계산)으로도 한 번
  if [ $KV = 1 ]; then
    line=$(grep -m1 . demo.txt)
    { echo "### greedy, 창 단위 (KV 캐시 없이, 비교용): $line"
      sudo GPT2_RESIDENT_MB=$RES OMP_NUM_THREADS=4 python3 gpt2_chat.py "$line" -n 30 --greedy --window
    } >> demo.log 2>&1 || true
  fi
fi
cat demo.log

sync; echo 3 | sudo tee /proc/sys/vm/drop_caches >/dev/null
echo "   CMA 여유 $(cma) kB (실행 뒤)"
OOPS=$(sudo dmesg | tail -n +$((N0 + 1)) | grep -c -iE 'SError|Internal error|Oops' || true)
echo "   커널 oops ${OOPS}건 (실행 중 새로 생긴 dmesg)"
grep -q '^창당 평균' run.log || { echo "== 실행 실패 (창 단위)"; exit 1; }
[ $KV = 0 ] || grep -q '^토큰당 평균' run_kv.log || { echo "== 실행 실패 (KV 캐시)"; exit 1; }
echo "== 실행 완료"
