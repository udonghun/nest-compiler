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
# 실행 중에 중단하지 않는다. VTA 가 열린 채 죽으면 CMA 가 반납되지 않아 재부팅해야 한다.
set -euo pipefail

DIR=; SRC=; BUILD=; RES=160; CMA_MIN=150000; MINT=
while [ $# -gt 0 ]; do
  case "$1" in
    --dir) DIR=$2; shift 2 ;; --src) SRC=$2; shift 2 ;; --build) BUILD=$2; shift 2 ;;
    --resident) RES=$2; shift 2 ;;   # VTA 가중치 CMA 상주 한도(MB). 넘는 층은 실행할 때마다 올렸다 내린다
    --cma-min) CMA_MIN=$2; shift 2 ;;  # 실행 전 CmaFree 최소값(kB)
    --min-tile) MINT=$2; shift 2 ;;    # 실험: VTA 런타임의 최소 출력 타일(원래 7)을 바꾼 실행기도 만들어 대조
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
if [ -n "$MINT" ]; then
  # VTA 런타임(VTABundle.cpp conv_kernel)은 출력 타일을 최소 7x7 로 채워 계산한다(MIN_W_SIZE, MIN_H_SIZE).
  # GPT-2 의 1x1 Conv 는 타일이 1x32(창) 또는 1x1(KV) 이라 실제 행의 7배·49배를 계산한다.
  # 보드 빌드와 같은 플래그로 그 값만 바꾼 사본(rt_patch.py, bias 자리 수정 포함)을 컴파일해
  # 라이브러리 사본에 넣고, 실행기를 다시 링크한다.
  FM=$(find "$BUILD" -path '*VTABundle.dir/flags.make' | head -1)
  RFLAGS=$(sed -n 's/^CXX_FLAGS = //p' "$FM")
  RDEFS=$(sed -n 's/^CXX_DEFINES = //p' "$FM" | grep -oE -- '-D(VTA|NESTC|DMLC|GLOW_WITH)[A-Za-z0-9_]*(=[^ ]*)?' | tr '\n' ' ')
  RINCS=$(sed -n 's/^CXX_INCLUDES = //p' "$FM")
  rm -rf rt; mkdir rt
  python3 rt_patch.py "$MINT" "$V/lib/Bundle/VTABundle.cpp" rt/VTABundle.cpp
  ( cd rt && c++ $RFLAGS $RDEFS $RINCS -w -c VTABundle.cpp -o VTABundle.cpp.o && cp "$LIB_BUNDLE" libVTABundle.a && ar r libVTABundle.a VTABundle.cpp.o )
  relink layers gpt2_run gpt2_run_t rt/libVTABundle.a
  [ $KV = 0 ] || relink layers1 gpt2_kv gpt2_kv_t rt/libVTABundle.a
  echo "   최소 타일 ${MINT}x${MINT} 런타임으로 gpt2_run_t$([ $KV = 0 ] || echo ', gpt2_kv_t') 도 만듦"
fi
echo "   빌드 $(( $(date +%s) - t0 )) 초"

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
echo "== 정확도 (VTA, 시험 창 $(ls inputs/x_*.bin | wc -l)개)"
rm -f inputs/*.logits
sudo GPT2_RESIDENT_MB=$RES GPT2_HEAD=f32 OMP_NUM_THREADS=4 ./gpt2_run layers glue inputs/x_*.bin > run.log 2>&1 || true
sudo chown -R "$(id -u):$(id -g)" inputs run.log
grep -E '^(적재|창당|VTA 층)' run.log || tail -20 run.log

if [ $KV = 1 ]; then
  # 같은 시험 창을 KV 캐시 실행기로 한 토큰씩 넣는다. 결과(다음 토큰)는 창 단위와 같아야 한다.
  echo "== KV 캐시 (VTA, 시험 창 $(ls inputs/x_t*.bin | wc -l)개를 한 토큰씩)"
  rm -rf inputs_kv; mkdir inputs_kv; cp inputs/x_t*.bin inputs_kv/
  sudo GPT2_RESIDENT_MB=$RES GPT2_HEAD=f32 OMP_NUM_THREADS=4 ./gpt2_kv layers1 glue inputs_kv/x_t*.bin > run_kv.log 2>&1 || true
  sudo chown -R "$(id -u):$(id -g)" inputs_kv run_kv.log
  grep -E '^(적재|토큰당|VTA 층)' run_kv.log || tail -20 run_kv.log
fi

if [ -n "$MINT" ]; then
  # 같은 입력을 최소 타일만 바꾼 런타임으로. int8 결과가 같으면 logits 가 비트 단위로 같아야 한다.
  same() { local a=$1 b=$2 n=0 k=0 f; for f in $a/*.logits; do k=$((k+1)); cmp -s "$f" "$b/$(basename "$f")" && n=$((n+1)); done; echo "$n/$k"; }
  # exp <꼬리표> <FC 0|1|2> <HEAD f32|i8>: 패치 런타임 실행기로 창 단위·KV 캐시를 돌리고 원래 런타임과 logits 를 비트 단위로 대조
  # (head 가 i8 이면 logits 가 달라지므로 비트 대조 대신 서버에서 HF 와 top-1 을 본다)
  exp() {
    local tag=$1 fc=$2 hd=$3 name="최소 타일 ${MINT}x${MINT}"
    [ "$fc" = 0 ] || name="$name + 1x1 전용 경로(버퍼 ${fc}벌)"
    [ "$hd" = f32 ] || name="$name + int8 lm_head"
    echo "== $name (실험): 창 단위"
    rm -rf inputs_$tag; mkdir inputs_$tag; cp inputs/x_*.bin inputs_$tag/
    sudo GPT2_RESIDENT_MB=$RES OMP_NUM_THREADS=4 NESTC_VTA_FC=$fc GPT2_HEAD=$hd ./gpt2_run_t layers glue inputs_$tag/x_*.bin > run_$tag.log 2>&1 || true
    sudo chown -R "$(id -u):$(id -g)" inputs_$tag run_$tag.log
    grep -E '^(적재|창당|VTA 층)' run_$tag.log || tail -20 run_$tag.log
    echo "   logits 비트 일치 $(same inputs inputs_$tag) (원래 런타임과)"
    [ $KV = 1 ] || return 0
    echo "== $name (실험): KV 캐시"
    rm -rf inputs_kv_$tag; mkdir inputs_kv_$tag; cp inputs/x_t*.bin inputs_kv_$tag/
    sudo GPT2_RESIDENT_MB=$RES OMP_NUM_THREADS=4 NESTC_VTA_FC=$fc GPT2_HEAD=$hd ./gpt2_kv_t layers1 glue inputs_kv_$tag/x_t*.bin > run_kv_$tag.log 2>&1 || true
    sudo chown -R "$(id -u):$(id -g)" inputs_kv_$tag run_kv_$tag.log
    grep -E '^(적재|토큰당|VTA 층)' run_kv_$tag.log || tail -20 run_kv_$tag.log
    echo "   logits 비트 일치 $(same inputs_kv inputs_kv_$tag) (원래 런타임과)"
  }
  exp fc1 1 f32
  exp fc2 2 f32
  exp h8 1 i8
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
