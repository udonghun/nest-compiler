# GPT-2 보드 성능 개선 기록

성능이 나아질 때마다 한 항목씩 적는다. 항목마다 **찾은 것 → 왜 이 방식인가 → 코드 수정 → 결과**
순서다. 가장 최근 항목이 아래에 온다. 수치는 전부 ZCU102 보드 VTA 실측(fork Actions `gpt2-board`)이다.

**기준:** 정확도는 그대로여야 한다. VTA 를 바꾼 단계는 원래 런타임과 **logits 비트 일치**로,
ARM 쪽 계산을 바꾼 단계는 **HF fp32 와의 top-1 일치 수**로 확인한다.

## 요약 (GPT-2 small, 124M)

| 단계 | KV 토큰당 (VTA 층) | 창 단위 32토큰 (VTA 층) | 결과 확인 |
|---|---|---|---|
| 0. 출발점 (KV 캐시까지, ff1872d) | 212 ms (202) | 806 ms (507) | 기준 |
| 1. 최소 타일 7→1 | 152 ms (141) | 542 ms (244) | KV 20/20 일치, **창 0/120 불일치** → 2단계 |
| 2. + 누산기에 bias 자리 | 153 ms (143) | 534 ms (236) | 비트 일치 120/120, 20/20 |
| 3. + 1x1 전용 경로(연속 읽기) | **63 ms (53)** | **445 ms (147)** | 비트 일치 120/120, 20/20 |
| 4. 이중 버퍼 (창만), int8 lm_head 시도 | 63 ms (54) | 423 ms (125) | 비트 일치 120/120, 20/20. **int8 head 는 정확도 102→94 로 버림** → 5단계 |
| 5. lm_head int8 후보 512 + float 재계산, 빠른 런타임 기본 | **56 ms (47)** | **388 ms (124)** | 비트 일치 120/120, 20/20. HF top-1 102/120, 17/20 (출발점과 같음) |

**문장 생성(문장 폼과 같은 경로, head 포함) 토큰당: 0.26 s → 0.064 s (4.1배).** 프롬프트 4토큰 0.91 s → 0.22 s.

**GPT-2 medium (355M)** 에도 같은 런타임을 적용했다(6단계): KV 토큰당 925 → **327 ms**, 창 단위 2420 → **956 ms**,
문장 생성 0.95~1.0 s → **0.32~0.34 s**. HF top-1 은 107/120, 15/20.

"KV 토큰당" 에는 lm_head 가 빠져 있다(시험 입력은 창 끝에서만 head 를 계산). 문장 생성 때는
토큰마다 head(ARM float, 약 43 ms)가 더해진다.

## 공통: 런타임을 어떻게 고치나

VTA 런타임 소스는 `vta/vtalib`(서브모듈 SOTA-PNU/vta_lib)의 `lib/Bundle/VTABundle.cpp` 이고, 보드에는
`~/nest-compiler-sota/build_aarch64_multi/vta/vtalib/libVTABundle.a` 로 미리 빌드돼 있다.

**왜 사본을 패치하나.** 보드 라이브러리를 직접 바꾸면 ResNet 기준값(장당 91.6 ms, 확신도 0.478113)과
두 test-board CI 가 같이 바뀐다. 성과가 확인되기 전에는 GPT-2 실행기에만 적용하고 싶었다.
그래서 이 저장소의 `ci/patch_*.py` 방식(상류를 손으로 고치지 않고 매번 스크립트로 적용)을 따랐다.

- `donghunyu/gpt2/rt_patch.py` — `VTABundle.cpp` 사본에 변경을 넣는다. 찾는 문자열이 정확히 한 번
  나오지 않으면 멈춘다(상류가 바뀌면 조용히 틀리지 않게).
- `board-gpt2.sh --min-tile N` — 보드 빌드의 `flags.make` 에서 플래그·정의·include 를 그대로 읽어
  사본을 컴파일하고, `libVTABundle.a` 사본의 같은 이름 오브젝트를 바꿔 넣은 뒤 실행기를 다시 링크한다.
  층 번들 오브젝트(.o)는 원래 것과 같다 — 런타임만 다르다.

```sh
FM=$(find "$BUILD" -path '*VTABundle.dir/flags.make' | head -1)
RFLAGS=$(sed -n 's/^CXX_FLAGS = //p' "$FM")
RDEFS=$(sed -n 's/^CXX_DEFINES = //p' "$FM" | grep -oE -- '-D(VTA|NESTC|DMLC|GLOW_WITH)[A-Za-z0-9_]*(=[^ ]*)?' | tr '\n' ' ')
RINCS=$(sed -n 's/^CXX_INCLUDES = //p' "$FM")
python3 rt_patch.py "$MINT" "$V/lib/Bundle/VTABundle.cpp" rt/VTABundle.cpp
( cd rt && c++ $RFLAGS $RDEFS $RINCS -w -c VTABundle.cpp -o VTABundle.cpp.o \
       && cp "$LIB_BUNDLE" libVTABundle.a && ar r libVTABundle.a VTABundle.cpp.o )
relink layers  gpt2_run gpt2_run_t rt/libVTABundle.a     # 창 단위
relink layers1 gpt2_kv  gpt2_kv_t  rt/libVTABundle.a     # KV 캐시
```

**왜 비트 일치로 보나.** VTA 는 int8 곱·int32 누산이라 계산 순서가 바뀌어도 값이 같아야 한다.
같은 입력을 원래 런타임 실행기와 패치 실행기로 돌려 `.logits` 파일을 `cmp` 로 비교한다. 하나라도
다르면 패치가 틀린 것이다(1단계에서 실제로 이것으로 버그를 잡았다). 이 비교를 위해 실행기에
층 종류별 시간 출력(`kind_report`, qkv/proj/fc/fc2)도 넣었다(371000d).

---

## 0. 출발점 — KV 캐시 (2026-12-12, ff1872d)

- small: 생성 토큰당 0.26 s (head 포함), VTA 층 202 ms / 토큰.
- 층 종류별(토큰당): qkv 52.6, proj 19.3, fc 65.3, fc2 64.4 ms. 가중치 크기 비(3:1:4:4)와 대체로 비례.
- VTA 가 가중치 80 MB 를 202 ms 에 읽는다 → **약 400 MB/s**. 128비트 버스(`VTA_LOG_BUS_WIDTH=7`)치고 낮다.
- 창(32토큰)이 KV(1토큰)의 2.5배뿐이라 "가중치 읽기만 문제" 라고 봤는데, 런타임 코드를 읽어 보니
  계산 자체도 부풀려져 있었다(1단계).

## 1. 최소 출력 타일 7 → 1 (371000d, d462a9a · run 48810140755)

**찾은 것.** `conv_kernel` 은 출력 타일이 7x7 보다 작으면 7x7 로 채워 계산한다.

```cpp
#define MIN_W_SIZE 7
#define MIN_H_SIZE 7
...
    if (resizedOutTileH < MIN_H_SIZE) { outDummyH = MIN_H_SIZE - resizedOutTileH; resizedOutTileH = MIN_H_SIZE; ... }
    if (resizedOutTileW < MIN_W_SIZE) { outDummyW = MIN_W_SIZE - resizedOutTileW; resizedOutTileW = MIN_W_SIZE; ... }
```

GPT-2 의 Linear 는 번들에서 `convolution_wo_tr(..., N=1, H=1, W=32 또는 1, ...)` 인 1x1 Conv 라
출력 타일이 1x32(창) 또는 1x1(KV) 이다. VTA 가 실제 행의 **7배(창)·49배(KV)** 를 계산하고 있었다.
GEMM 명령의 uop 반복이 `타일 높이 x 타일 너비 x 필터 블록 수` 라서 계산 시간이 그대로 늘어난다.

**왜 이 방식인가.**
- 7x7 은 이미지 Conv(ResNet 등)를 기준으로 잡은 값으로 보인다. 패딩의 목적은 GEMM 파이프라인에서
  같은 누산 칸을 너무 가까이 다시 쓰지 않게(읽기-쓰기 충돌) 하는 것으로 추정했다. 그런데 1x1 Conv 의
  uop 반복(`gemmop_1x1`)은 안쪽에서 **필터 블록**을 돌므로 타일이 1x1 이어도 연속한 연산의 누산 칸이
  서로 다르다(필터 블록이 48 개 이상). 그래서 패딩 없이도 안전하다고 봤고, 비트 일치로 확인했다.
- 다른 선택지: 번들을 H=7 로 만들기(입력을 7행으로 늘림) — 같은 낭비가 그대로 남는다. 버림.

**코드 수정** (`rt_patch.py`)

```python
rep("#define MIN_W_SIZE 7\n", f"#define MIN_W_SIZE {mint}\n")
rep("#define MIN_H_SIZE 7\n", f"#define MIN_H_SIZE {mint}\n")
```

**결과.** KV 202 → 141 ms(VTA), 비트 일치 20/20. 창 단위 507 → 244 ms 였지만
**logits 가 0/120 불일치** — 숨어 있던 버그가 드러났다(2단계).

## 2. 누산기(ACC)에 bias 자리 남기기 (c94fe53 · run 48813036336)

**원인.** `conv_kernel` 은 한 번에 맡는 필터 블록 수 `nFilterinLoop` 를 누산기 크기로 제한하고,
누산 영역 바로 뒤에 bias 를 올린다.

```cpp
  nFilterinLoop = min(nFilterinLoop, ACC_MEM_ENTRY / nVirtualThread /
                                     max(resizedOutTileH, MIN_H_SIZE) / max(resizedOutTileW, MIN_W_SIZE));
  ...
  uint32_t sram_offset = outputSramBaseAddr + resizedOutTileH * resizedOutTileW * nFilterinLoop;  // bias 자리
  VTALoadBuffer2D(vtaCmdH, vta_bias_buf, ..., nFilterinLoop, 1, ..., sram_offset, 3);
```

타일 1x32, 출력 3072 채널(fc, 필터 블록 192개)이면 `nFilterinLoop = 2048/32 = 64` →
누산 32 x 64 = 2048 칸으로 ACC(2048칸)가 꽉 차고, bias 64 칸이 **범위 밖**(2048~2111)에 쓰인다.
7x7 패딩일 때는 `2048/224 = 9` 라 9 x 224 + 9 = 2025 로 우연히 들어갔다. KV(1x1 타일)는
192 + 192 = 384 칸이라 문제가 없었다 — 그래서 KV 만 비트 일치했다.

**왜 이 방식인가.** 필요한 칸은 `타일 x n + n = n x (타일+1)` 이므로 상한을 `ACC/(타일+1)` 로 바꾸면
모든 타일에서 수학적으로 맞다. bias 를 다른 곳(예: 고정 위치)에 두는 방법도 있지만 누산 배치와 ALU
명령까지 바꿔야 한다. 한 줄 수정이 가장 작고, 7x7 이상 타일(ResNet)에서는 대부분 같은 값이 나온다
(예: 7x7, 512채널 → 둘 다 32).

**코드 수정** (`rt_patch.py`)

```diff
   nFilterinLoop = min(nFilterinLoop, ACC_MEM_ENTRY / nVirtualThread /
-                                         max(resizedOutTileH, (uint32_t)MIN_H_SIZE) /
-                                         max(resizedOutTileW, (uint32_t)MIN_W_SIZE));
+                                         (max(resizedOutTileH, (uint32_t)MIN_H_SIZE) *
+                                          max(resizedOutTileW, (uint32_t)MIN_W_SIZE) + 1));
```

**결과.** 창 단위 VTA 507 → **236 ms**(2.15배), KV 202 → **143 ms**(1.41배).
원래 런타임과 logits 비트 일치 **120/120, 20/20**.

## 3. 1x1 전용 경로 — 가중치를 이어서 읽기 (cf96f00 · run 48816358107)

**찾은 것.** 2단계 뒤 KV 의 VTA 층은 가중치 80 MB 를 143 ms 에 읽는다(약 560 MB/s). 계산(GEMM)은
이제 작으니 읽기 방식이 병목이다. `conv_kernel` 은 입력 채널 블록마다 가중치를 이렇게 읽는다.

```cpp
  for (channelIdx = 0; channelIdx < numInputChannel / 16; channelIdx++) {
    ...
    VTALoadBuffer2D(vtaCmdH, vta_filter_buf, filter_offset,
                    KH * KW,                         // 한 줄 = 블록 1개 = 256 B
                    nFilterinLoop,                   // 줄 수 = 필터 블록 수
                    KH * KW * numInputChannel / 16,  // 줄 사이 보폭 = 입력 채널 블록 수
                    0, 0, 0, 0, weightSramBaseAddr, 1);
    ... GEMM 한 번 ...
  }
```

가중치 배치는 `[출력/16][입력/16][16][16]` 이라 한 필터 블록의 입력 채널들은 **이어져** 있는데,
채널 블록 하나씩만 가져가니 256 B 짜리 요청이 띄엄띄엄 이어진다. 요청마다 드는 지연(AXI 왕복)이
256 B 전송 시간과 비슷해 대역폭의 1/3 정도만 쓴다.

**왜 이 방식인가.**
- 한 필터 블록의 채널을 **여러 블록씩 한 줄로** 읽으면 줄 하나가 kc x 256 B(768 채널이면 12 KB)가
  된다. 요청 수가 kc 분의 1 로 줄어 지연이 묻힌다.
- 다른 선택지 1: **컴파일러(VTASave)에서 가중치 배치를 바꾸기.** 번들과 가중치 파일이 달라져
  ResNet 등 다른 모델 번들과 호환이 깨지고 컴파일러 빌드도 다시 해야 한다. 배치는 그대로 두고
  읽는 방식만 바꾸는 쪽이 범위가 작다. 버림.
- 다른 선택지 2: **가상 스레드 2개(`nVirtualThread=2`).** 읽기와 계산을 겹치지만 256 B 요청 문제는
  그대로다. 버림(4단계의 이중 버퍼는 연속 읽기 위에 얹는 것).
- 다른 선택지 3: **ARM NEON 으로 int8 GEMV.** 빠를 수 있지만 이 과제의 목표가 VTA 에서 돌리는
  것이라 버림.
- `conv_kernel` 을 고치지 않고 **새 함수**로 둔 이유: 3x3 등 다른 Conv 와 ResNet 경로를 건드리지
  않고, 환경변수 하나로 켜고 끄며 같은 실행기로 비교하려고.

**크기를 고른 방법.** SRAM 칸 수는 보드 설정에서 나온다: 입력 2^15 B / 16 B = 2048, 가중치
2^18 B / 256 B = 1024, 누산 2^17 B / 64 B = 2048 칸.
- nfl(한 번에 맡는 필터 블록) = 출력 블록 수의 약수 중 16 이하에서 가장 큰 값, `nfl x (T+1) <= 2048`
  (T = 타일 행 수, bias 자리 포함).
- kc(한 번에 읽는 입력 채널 블록) = 입력 블록 수의 약수 중 `nfl x kc <= 1024`, `kc x T <= 2048` 인 가장 큰 값.
  예: KV(T=1), 768 채널 → nfl 16, kc 48(전부, 한 줄 12 KB). fc2(3072 채널) → kc 64(16 KB).
- 같은 누산 칸을 다시 쓰기까지 `nfl x T >= 16` 번이 지나게 한다(파이프라인 충돌 방지). 못 맞추면
  원래 `conv_kernel` 로 돌아간다.

**코드 수정** (`rt_patch.py` 가 `convolution_wo_tr` 앞에 넣는 코드, 핵심만)

```cpp
// GEMM uop: 바깥 kc(입력 +T, 가중치 +1), 안쪽 nfl(누산 +T, 가중치 +kc), uop T 개(누산·입력 +1)
static int gemmop_fc(void *param, VTACommandHandle cmdh) {
  FcGemmCtx *c = (FcGemmCtx *)param;
  VTAUopLoopBegin(cmdh, c->kc, 0, c->T, 1);
  VTAUopLoopBegin(cmdh, c->nfl, c->T, 0, c->kc);
  for (uint32_t p = 0; p < c->T; p++) VTAUopPush(cmdh, 0, 0, p, c->ib + p, c->wb, 0, 0, 0);
  VTAUopLoopEnd(cmdh); VTAUopLoopEnd(cmdh);
  return 0;
}

static bool conv_fc(...) {
  ... nfl, kc 고르기 ...
  for (fg = 0; fg < FB / nfl; fg++) {                     // 필터 묶음
    누산 리셋; VTADepPush(cmd, 2, 1);
    for (cg = 0; cg < CB / kc; cg++) {                    // 입력 채널 묶음
      VTADepPop(cmd, 2, 1);
      VTALoadBuffer2D(cmd, inp, cg * kc * T, kc * T, 1, kc * T, 0, 0, 0, 0, ib, 2);   // 입력: 이어진 kc*T 칸
      VTALoadBuffer2D(cmd, wgt, fg * nfl * CB + cg * kc,
                      kc,   // 한 줄 = kc 블록 (이어져 있음)
                      nfl,  // 줄 수 = 필터 블록
                      CB,   // 보폭 = 필터 블록 하나의 채널 블록 수
                      0, 0, 0, 0, wb, 1);
      VTADepPush(cmd, 1, 2); VTADepPop(cmd, 1, 2);
      GEMM(gemmop_fc); VTADepPush(cmd, 2, 1);
    }
    VTADepPop(cmd, 2, 1);
    bias 더하기 → shift → max(-128) → min(127)   // conv_kernel 과 같은 ALU 순서
    VTADepPush(cmd, 2, 3); VTADepPop(cmd, 2, 3);
    nfl 개 저장; VTADepPush(cmd, 3, 2); VTADepPop(cmd, 3, 2);
  }
}
```

`convolution_wo_tr` 에서는 타일 수를 계산한 바로 뒤에 조건이 맞으면 이 경로로 보낸다.

```cpp
  if (fc_mode() && KH == 1 && KW == 1 && stride_size == 1 && pad_size == 0 && N == 1 && nTileH == 1 && nTileW == 1 &&
      conv_fc(input, kernel, bias, output, C, KN, out_h, out_w, doRelu, doBias, shift, vtaCmdH, idEVTA, fc_mode())) {
    VTASynchronize(vtaCmdH, 1 << 31);
    return 0;
  }
```

uop 커널은 원래 코드처럼 문맥(크기·주소)별로 핸들을 캐시해 같은 커널을 다시 만들지 않는다(`fc_uop`).

**결과.**

| | 2단계 | 3단계 |
|---|---|---|
| KV 토큰당 (VTA 층) | 153 ms (143) | **63 ms (53)** |
| KV 층 종류별 qkv/proj/fc/fc2 | 37.1 / 14.6 / 44.4 / 47.2 | 14.5 / 7.3 / 16.4 / 15.1 |
| 창 단위 (VTA 층) | 534 ms (236) | **445 ms (147)** |
| 원래 런타임과 비트 일치 | 120/120, 20/20 | **120/120, 20/20** |

출발점 대비 KV 의 VTA 층이 **202 → 53 ms (3.8배)**. 가중치 읽기 속도가 약 1.5~1.7 GB/s 가 됐다.
oops 0, CMA 누수 없음. proj(가장 작은 층, 0.6 MB)는 약 1 GB/s 로 낮은데, 층 호출마다 드는 고정
비용(명령 생성, 동기화, 입력 변환)이 상대적으로 커서다.

**이제 남은 병목.** 문장 생성 한 토큰 ≈ VTA 53 + **lm_head 43**(ARM float, wte 154 MB 를 읽음)
+ float 층 5 + 나머지 4 ms. 창 단위는 ARM float 층 두 개(l4_fc, l7_fc2)가 168 ms 로 VTA 보다 크다.

## 4. int8 lm_head, 이중 버퍼 (fdaa865 · run 48820141302)

### 4-a. int8 lm_head (ARM)

**왜.** 3단계 뒤 생성 한 토큰에서 lm_head(50257 x 768 float, 154 MB 읽기)가 43 ms 로 VTA 층(53 ms)
만큼 크다. ARM 의 메모리 읽기 속도(약 3.5 GB/s)에 묶여 있으니 읽을 바이트를 줄여야 한다.

**왜 이 방식인가.**
- **VTA 로 보내기:** int8 38.6 MB 를 약 1.6 GB/s 로 읽으면 약 25 ms. CMA 도 그만큼 더 써야 하고
  (medium 은 이미 스트리밍 중) R8 스케일 보정도 따로 해야 한다. ARM int8 은 같은 38.6 MB 를 약 3.5 GB/s 로
  읽어 약 11 ms 가 예상된다. ARM 이 더 빠르고 간단해 ARM 으로.
- **fp16:** 77 MB 라 절반만 준다. int8 이 4분의 1.
- **행마다 스케일(max|w|/127):** 단어마다 임베딩 크기가 달라 텐서 하나의 스케일은 작은 행을 뭉갠다.
- **입력은 int16:** 입력까지 int8 로 하면 오차가 커진다. int16(최대 16383)이면 입력 오차는 무시할 만하고,
  `127 x 16383 x D` 가 int32 를 넘지 않게 한계를 둔다(D=1024 까지 안전).
- 임베딩(토큰 → 벡터)은 원래 float wte 를 그대로 쓴다. 바뀌는 것은 마지막 점수 계산뿐이다.
- `GPT2_HEAD=f32` 이면 원래 float. VTA 비트 대조는 이 설정으로 하고, int8 head 는 HF top-1 로 따로 본다.

**코드 수정** (`gen_glue.py` 템플릿, 두 실행기 공통)

```cpp
static void head_prep(const float *head) {        // 시작할 때 한 번: wte -> int8 + 행 스케일
  ...
  for (int k = 0; k < V; k++) {
    float m = max|w[k][:]|, sc = m > 0 ? m / 127 : 1; HS[k] = sc;
    for (int d = 0; d < D; d++) HQ[k * D + d] = (int8_t)lrint(w[k][d] / sc);
  }
}
static void head_logits(const float *head, const float *h, float *lg) {
  const int LIM = std::min(16383, (int)(2147483647.0 / (127.0 * D)));
  float sh = max|h| / LIM;  int16_t hq[d] = lrint(h[d] / sh);
  #pragma omp parallel for schedule(static)
  for (int k = 0; k < V; k++) {
    int32_t acc = 0; for (int d = 0; d < D; d++) acc += (int32_t)HQ[k * D + d] * hq[d];
    lg[k] = acc * HS[k] * sh;
  }
}
```

원래 두 곳에 있던 float 루프(`for k: s += w[d] * h[d]`)는 `head_logits(...)` 호출로 바꿨다.

### 4-b. 이중 버퍼 (`NESTC_VTA_FC=2`)

**왜.** 3단계는 버퍼가 한 벌이라 "읽기 → GEMM → 읽기" 가 차례로 돈다. 특히 KV 에서는 768 채널이
한 번에 다 읽혀서(kc = 48) 필터 묶음마다 읽기 → GEMM → ALU → 저장이 끝나야 다음 읽기를 시작한다.

**왜 이 방식인가.** 입력·가중치 SRAM 을 반으로 나눠 번갈아 쓰고, compute → load 빈 칸 토큰을 2개로
시작하면 다음 묶음 읽기가 앞 묶음의 GEMM·ALU·저장과 겹친다. 원래 런타임의 가상 스레드와 같은
원리지만, 연속 읽기(3단계) 위에 얹는다. 가중치 칸이 반(512)이 되므로 kc 는 절반 정도로 줄어든다
(768 채널이면 24 블록 = 6 KB 줄).

**코드 수정** (`conv_fc` 에 버퍼 수 nb 인자)

```cpp
  const uint32_t ACC = 2048, INP = 2048 / nb, WGT = 1024 / nb;
  ...
    if (nb == 1 || fg == 0) for (i = 0; i < nb; i++) VTADepPush(cmd, 2, 1);   // 빈 칸 토큰 nb 개
    for (cg ...; step++) {
      ib = (step % nb) * INP; wb = (step % nb) * WGT;                         // 칸 번갈아
      ... 읽기·GEMM 은 같고 SRAM 시작 주소만 ib, wb ...
    }
    if (nb == 1) VTADepPop(cmd, 2, 1);
  ...
  if (nb == 2) { VTADepPop(cmd, 2, 1); VTADepPop(cmd, 2, 1); }                // 남은 토큰 회수
```

런타임의 `DepPush`·`DepPop` 은 같은 방향 토큰이 겹치면 NOOP 명령을 넣어 처리한다
(`include/zcu102/dat_queue.h`), 그래서 토큰 2개로 시작해도 안전하다.

### 4단계 결과

| small, 보드 | 버퍼 한 벌 | 버퍼 두 벌 |
|---|---|---|
| KV 토큰당 (VTA 층) | **63.3 ms (54.5)** | 67.7 ms (57.7) |
| 창 단위 (VTA 층) | 434 ms (136) | **423 ms (125)** |
| 원래 런타임과 비트 일치 | 120/120, 20/20 | 120/120, 20/20 |

- **이중 버퍼:** 창(타일 32행)은 GEMM 이 커서 읽기와 겹치는 이득이 있다(-11 ms). KV(1행)는 GEMM 이
  거의 없어 겹칠 것이 없고, 가중치 칸이 반이 되어 한 줄이 짧아진(12 KB → 6 KB) 손해가 더 크다(+3 ms).
  → **타일이 1행이면 한 벌, 여러 행이면 두 벌을 자동으로 고른다**(5단계에서 기본값으로).
- **int8 lm_head:** head 시간 42.8 → **7.8 ms**(5.5배). 그러나 HF top-1 이
  **창 단위 102 → 94/120**(보드), 서버 CPU 110 → 93/120 으로 떨어졌다. **그대로는 쓰지 않는다.**

**int8 head 가 틀린 이유 (서버 시뮬레이션, 시험·보류 120창 x 32위치 = 3840위치).**
ln_f 뒤 은닉값 h 에 아주 큰 차원이 있다: |h| 최대 496번 307, 430번 253, 36번 195 (나머지는 대개 수 이하).
행 스케일 int8 은 이 열들의 가중치 오차(±스케일/2)에 300 배가 곱해져 점수가 흔들린다.
float head 와 다음 토큰이 같은 비율:

| 방식 | 3840위치 일치 | 창 끝 |
|---|---|---|
| 행 int8, h int16 (4단계) | 79.8 % | 100/120 |
| 행 int8, h float | 79.6 % | 100/120 (입력 int16 탓이 아니다) |
| wte 큰 열 16개 float | 85.0 % | 106/120 |
| SmoothQuant α=0.5 | 91.4 % | 110/120 |
| 행 x 64열 그룹 int8 | 88.9 % | 111/120 |
| 열 정규화 + 행 int8 | 95.3 % | 118/120 |
| h 큰 열 32개 float + 행 int8 | 98.8 % | 120/120 |
| **행 int8 로 후보 512 개 → 그 512 개만 float** | **100 %** | 120/120 (top-40 도 전부 후보 안) |

GPT-2 는 1등과 2등 점수 차가 작은 경우가 많아 어떤 int8 방식도 100 % 가 안 된다. 그래서 **int8 은
후보를 고르는 데만 쓰고 점수는 float 로 다시 계산**하는 2단계로 바꿨다(5단계).


## 5. lm_head 2단계 + 빠른 런타임 기본 (run 48824091864)

### 5-a. lm_head: int8 로 후보 512 개 → float 로 다시 계산

**왜 이 방식인가.** 4단계 표대로 int8 만으로는 다음 토큰이 바뀐다. 하지만 int8 점수의 상위 512 개 안에는
float 의 1등(3840/3840)과 상위 40 개(top-k 샘플링 후보)가 전부 들어 있었다. 512 행 x 768 float = 1.5 MB
만 더 읽으면 되므로 int8 의 속도(39 MB 읽기)를 거의 그대로 가져가면서 결과는 float 와 같다.
K 를 고른 근거: K=256 은 3840 중 1 위치에서 1등이 빠졌고, K=512 는 0.

**코드 수정** (`gen_glue.py` `head_logits` 끝에 추가)

```cpp
  const int HEAD_K = 512;
  static std::vector<int> idx(V);
  for (int k = 0; k < V; k++) idx[k] = k;
  std::nth_element(idx.begin(), idx.begin() + HEAD_K, idx.end(), [&](int a, int b) { return lg[a] > lg[b]; });
  #pragma omp parallel for schedule(static)
  for (int i = 0; i < HEAD_K; i++) {        // 후보만 원래 float 가중치로
    int k = idx[i]; const float *w = &head[(size_t)k * D]; float s = 0;
    for (int d = 0; d < D; d++) s += w[d] * h[d];
    lg[k] = s;
  }
```

후보 밖 점수는 int8 어림값으로 남는다(다음 토큰 선택과 top-k 샘플링에는 쓰이지 않는다).

### 5-b. 빠른 런타임을 기본으로

- `rt_patch.py`: `conv_fc` 를 기본으로 켠다. 버퍼 수는 `타일 행 수 > 1 ? 2 : 1` (4단계 실측).
  `NESTC_VTA_FC=0` 이면 끄고 원래 `conv_kernel`, 1·2 면 버퍼 수 고정.
- `board-gpt2.sh`: `gpt2_run`·`gpt2_kv` 를 빠른 런타임으로 링크한다(문장 폼 `gpt2_chat.py` 도 이것을 쓴다).
  원래 라이브러리로 링크한 `gpt2_run_ref`·`gpt2_kv_ref` 를 매번 같이 돌린다.
  1. 원래 런타임 + float head → 기준
  2. 빠른 런타임 + float head → 기준과 **logits 비트 일치** 확인 (`GPT2_HEAD=f32`)
  3. 빠른 런타임 + 2단계 head (실사용 설정) → HF top-1 (`inputs/`, `inputs_kv/`, CI 요약 표)

### 5단계 결과

| small, 보드 | 출발점 (원래 런타임, float head) | 5단계 (실사용 설정) |
|---|---|---|
| 문장 생성 토큰당 (head 포함) | 256~265 ms | **64 ms** |
| 프롬프트 4토큰 | 0.91 s | 0.22 s |
| KV 토큰당 (VTA 층) | 216 ms (205) | 63 ms (55) — head 는 창 끝에서만 9.2 ms |
| 창 단위 (VTA 층, head) | 807 ms (508, 42.8) | **388 ms** (124, 9.2) |
| HF top-1 창 / KV | 102/120, 17/20 | **102/120, 17/20** (같음) |
| 빠른 런타임 + float head 의 비트 일치 | | 120/120, 20/20 |
| 커널 oops, CMA | | 0, 누수 없음 |

- lm_head 2단계: 42.8 → **9.2 ms**, 정확도는 float 와 같다(4단계 int8 만일 때 94/120 → 102/120 회복).
- 같은 run 의 "빠른 런타임 + float head" KV 는 56.4 ms (VTA 46.5). 실사용 설정의 VTA 층이 54.5 ms 로
  더 큰 것은 head 와 무관한 실행 간 편차로 보인다(2단계 head 는 VTA 를 쓰지 않는다) — 다음에 다시 잰다.
- **남은 병목(생성 한 토큰 64 ms):** VTA 층 약 50 ms, head 9 ms, float 층 5 ms, 나머지 3 ms.
  창 단위는 ARM float 층 두 개(l4_fc, l7_fc2) 168 ms 가 가장 크다.

## 6. medium (355M) 에 적용 (b178170 · run 50989362997, 2026-12-22)

**찾은 것.** 1~5단계는 전부 크기와 무관하게 짜여 있어 `GPT2_MODEL=gpt2-medium` 으로 그대로 돈다.
`conv_fc` 의 분할도 medium 크기에서 조건을 만족한다(KV: 1024 채널은 nfl 16 x kc 64, fc2 의 4096 채널도 kc 64).
크기가 바뀌면 다시 확인해야 하는 것은 하나, lm_head 후보 수 512 였다. small 의 은닉값으로만 고른 값이기 때문이다.

**왜 이 방식인가.** medium 용 코드를 따로 만들지 않고 small 과 같은 런타임을 쓴다. 대신 (1) 후보 수는 보드에
올리기 전에 서버에서 확인하고, (2) medium 에만 있는 비용인 가중치 스트리밍(CMA 에 안 들어가 토큰마다 다시
올리는 41층, 125 MB)을 따로 재서 다음 병목을 알 수 있게 했다.

**코드 수정**
- `sim_head.py` (새 파일): 실행기와 같은 int8 식으로 후보 K 개를 뽑아 float 와 비교한다. 모델 크기를 가리지 않는다.
- `gen_glue.py` `lin()`: 스트리밍 시간을 잰다(VTA 층 시간 안에 포함된 값).

```cpp
  double tl = now();
  if (l.stream && l.load) l.load(l.c);
  double tr = now();
  int rc = l.run(l.c, l.m, l.a);
  double td = now();
  if (l.stream && l.dest) l.dest();
  if (l.stream) STREAM_MS += (tr - tl) + (now() - td);
```

**lm_head 후보 수 (서버, medium 3840위치)**

| 방식 | float 1등 포함 | float 상위 40개 전부 포함 |
|---|---|---|
| int8 만 | 3101/3840 (80.8 %) | - |
| 후보 256 | 3840 | 3839 |
| **후보 512** | **3840** | **3840** |

**결과 (보드)**

| medium | 원래 런타임, float head | 실사용 설정 |
|---|---|---|
| KV 토큰당 (VTA 층) | 925 ms (907) | **327 ms** (312) — 2.8배 |
| 그중 스트리밍 | 127 ms | 138 ms |
| 창 단위 (VTA 층, head) | 2420 ms (1973, 57.0) | **956 ms** (547, 12.0) — 2.5배 |
| 문장 생성 토큰당 (head 포함) | 0.95~1.0 s (예전 실행) | **0.32~0.34 s** |
| 프롬프트 4토큰 | - | 1.24 s |
| HF top-1 창 / KV | 107/120, 15/20 (예전 실행) | 107/120, 15/20 |
| 빠른 런타임 + float head 의 비트 일치 | | 창 120/120, **KV 19/20 (아래)** |
| 커널 oops, CMA | | 0, 누수 없음 |

**KV 19/20 은 계산이 아니라 SD 카드 쓰기 실패다.** 다른 한 창(x_t05)은 결과 파일이 섹터 경계(144,896 바이트)부터
끝까지 깨져 있고, 그 앞 36,224개 값은 원래 런타임과 비트까지 같다. 저장 31초 뒤 커널에 같은 크기(204,800 바이트)의
쓰기 실패(`I/O error 10 writing to inode`)가 있다. VTA 계산이 틀렸다면 뒤쪽만이 아니라 모든 값이 달라진다.
같은 창을 빠른 런타임으로 다시 돌린 실사용 설정 실행의 상위 40개 점수도 원래 런타임과 비트까지 같다.
다만 파일 전체 비교로 20/20 을 본 것은 아니므로, 카드를 바꾼 뒤 한 번 더 돌려 확인한다.

**남은 병목.** KV 의 VTA 층 312 ms 중 **138 ms(44 %)가 스트리밍**이다. small 에는 없던 비용이고, 이번 최적화로
줄지 않아 이제 가장 큰 단일 항목이다. 창 단위에서는 어텐션 등 나머지 239 ms 와 float 층 158 ms 도 크다.

---

## 재현

```
gpt2-board 워크플로 → Run workflow → 브랜치 gpt2-perf, model gpt2 (또는 gpt2-medium), min_tile 1
```

보드 로그에서 `최소 타일 ... (실험)` 아래 줄과 `logits 비트 일치` 를 본다. 런타임 패치는
`donghunyu/gpt2/rt_patch.py`, 빌드·대조는 `board-gpt2.sh` 의 `--min-tile` 부분, int8 head 는
`gen_glue.py` 의 `head_prep`·`head_logits` 다.
