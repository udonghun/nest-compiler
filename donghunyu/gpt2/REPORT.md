# GPT-2 small 을 NEST-C 로 ZCU102 VTA 에서 실행 (2026-12-11)

## 1. 결과 요약

| 항목 | 결과 |
|---|---|
| 모델 | GPT-2 small (124M), 입력 32토큰 창 |
| 실행 위치 | ZCU102 보드: Linear 46개는 VTA int8(FPGA), 나머지는 ARM float |
| 다음 토큰 정확도 | 원본 PyTorch fp32 대비 **102/120 (85%)** (서버 CPU int8 예상 110/120) |
| 속도 | 창 하나 **0.81 초**, 생성 토큰당 **0.80 초** (같은 보드의 CPU 단일 번들은 170 초) |
| 안정성 | CMA 실행 전후 253,332 → 253,212 kB, 커널 oops 0 |
| 문장 이어 쓰기 | 보드에서 문장을 넣으면 이어 쓴다 (`gpt2_chat.py`) |
| 실행 방법 | 이 브랜치에 푸시하면 fork Actions `gpt2-board` 가 서버 컴파일 → 보드 실행까지 한다 |

보드 VTA 로 나온 문장 예 (greedy, 굵은 부분이 생성):

- we wish your merry **Christmas and Happy New Year to you all!**
- We wish you a merry **Christmas and a happy New Year." The group's Facebook page has been flooded with messages of support.**
- The meaning of life is **not determined by the laws of nature, but by the laws of nature.**
- Machine learning compilers **are not the only ones that are using this approach.**

### 1-1. GPT-2 medium (355M) 결과 (2026-12-11, run 48705092444)

같은 방식(층 번들 + 실행기, R8)에 크기만 바꿨다. `GPT2_MODEL=gpt2-medium` 하나로 모든 스크립트가 크기를 읽는다(`gpt2cfg.py`).

| 항목 | small | **medium** |
|---|---|---|
| 블록 / 폭 / 헤드 | 12 / 768 / 12 | 24 / 1024 / 16 |
| Linear (VTA / float) | 46 / 2 (`l4_fc`, `l7_fc2`) | **95 / 1** (`l3_fc2`) |
| VTA int8 가중치 | 85 MB | 288 MB (CMA 256 MB 초과) |
| CMA 사용 | 전부 상주 | 159 MB 상주 + 층 41개 125 MB 스트리밍 |
| 서버 CPU int8 (120창) | 110/120 | 111/120 |
| **보드 VTA (120창)** | 102/120 | **107/120** (시험 15/20, 보류 92/100) |
| 창당 시간 (보드) | 0.81 s | **2.44 s** (VTA 1.98, float 0.16, head 0.06, 나머지 0.24) |
| 생성 토큰당 | 0.80 s | **2.4 s** |
| 적재 | - | 8~14 s |
| 안정성 | oops 0 | CMA 실행 전후 253,332 → 253,332 kB, oops 0 |
| CI 전체 시간 | 약 8분 | 약 19분 |

- **스트리밍 비용은 작다.** VTA 시간 1.98 s 는 small 0.51 s 의 3.9배다. VTA 층 가중치 양이 3.7배이므로 순수 계산만이면 약 1.89 s 이고, 나머지 약 0.09 s(창당 125 MB 복사)가 스트리밍 몫으로 추정된다.
- **float 층 선택:** 서버 시뮬레이션에서 전부 int8 106/120, `l3_fc2` 만 float 111/120, float 2~8개는 109~111 로 늘지 않아 하나만 남겼다.
- 보드 VTA 로 나온 문장 예 (greedy): we wish your merry **Christmas and Happy New Year to all of our friends and family.** / We wish you a merry **Christmas and a happy New Year," he wrote.**
- 실행: Actions → gpt2-board → Run workflow → model `gpt2-medium`. 보드 `~/gpt2-medium-vta` 에 설치되고, gpt2-chat 에서도 model 을 고르면 된다.

### 1-2. KV 캐시 (2026-12-11, small run 48717442917, medium run 48713653841)

생성할 때 토큰마다 32토큰 창을 통째로 다시 계산하던 것을, 블록마다 지난 토큰의 K·V 를 저장해 두고 새 토큰 1개만 계산하도록 바꿨다.

- **번들:** 같은 층을 입력 1토큰(S=1)으로 한 벌 더 컴파일한다(`make_s1.py`, `compile_layers.sh` 의 `LAYERS=out/layers1`). 가중치·R8 스케일·보정 범위는 같다.
- **실행기:** `gen_glue.py --kv` 가 만드는 `gpt2_kv`. 위치는 절대 위치이고 문맥은 32토큰이 아니라 **최대 1024토큰**이다.
- **정확성:** 같은 시험 창을 한 토큰씩 넣으면 창 단위 실행기와 다음 토큰이 보드에서 small, medium 모두 **20/20 같다**. 서버 CPU int8 에서는 logits 까지 완전히 같았다(차이 0).

| 보드 VTA | small 창 단위 | **small KV** | medium 창 단위 | **medium KV** |
|---|---|---|---|---|
| 생성 토큰당 | 0.81 s | **0.26 s** (3.1배) | 2.42 s | **0.95~1.0 s** (2.5배) |
| 토큰 하나 계산 (head 제외) | - | 0.22 s (VTA 0.21) | - | 0.92 s (VTA 0.90) |
| 프롬프트 4~5토큰 | (창 1번) | 0.9~1.1 s | (창 1번) | 3.8~4.5 s |
| 시험 20창 / 창 단위와 같음 | 17/20 | 17/20 / 20/20 | 15/20 | 15/20 / 20/20 |

- **보드에서 서버(15배)만큼 안 빨라지는 이유:** 토큰 하나를 계산해도 VTA 는 층마다 가중치 전체를 읽는다. 창 단위에서는 이것을 32토큰이 나눠 썼다. 보드 KV 의 시간은 대부분 이 가중치 읽기다(small 80 MB 에 0.21 s).
- **medium 스트리밍 몫:** small 의 VTA 속도로 medium 가중치 양을 환산하면 0.76 s 이므로, 실측 0.90 s 와의 차이 약 0.14 s 가 CMA 에 안 들어가 매 토큰 다시 올리는 층 41개(125 MB)의 비용으로 추정된다.
- **문장 예 (medium KV, greedy):** 아래 1-1 절 문장과 같다(창 단위와 결과가 같으므로).

## 2. GPT-2 small 사양

| 항목 | 값 |
|---|---|
| 층 수 / 은닉 차원 / 헤드 | 12 / 768 / 12 (헤드 차원 64) |
| FFN 차원 | 3072 (GELU tanh 근사) |
| 어휘 / 최대 길이 | 50257 / 1024 |
| 구조 | pre-LayerNorm 디코더. 입력 = wte[토큰] + wpe[위치], 출력 = ln_f 뒤 wteᵀ (가중치 공유) |
| 블록 가중치 | c_attn 768→2304, c_proj 768→768, c_fc 768→3072, c_proj 3072→768 |
| int8 메모리 | 층 가중치 약 85 MB + VTA 명령 큐 약 45 MB. CMA 256 MB 안에 들어간다 |

HF 의 `Conv1D` 는 이름만 Conv 이고 계산은 `x @ W + b` 이다. 가중치는 `[in, out]` 으로 저장된다.

### 왜 GPT-2 small 인가

쓰는 체크포인트는 HuggingFace `gpt2` 이다. OpenAI 가 공개한 GPT-2 중 가장 작은 모델이다.

| 모델 | 파라미터 | 층 | 은닉 차원 | int8 가중치 | ZCU102 |
|---|---|---|---|---|---|
| **small (사용)** | 124M | 12 | 768 | 약 85 MB (+ lm_head 39 MB) | ✅ 돌아감 |
| medium | 355M | 24 | 1024 | 약 300 MB | 어려움 |
| large | 774M | 36 | 1280 | 약 700 MB | 불가 |
| xl | 1.5B | 48 | 1600 | 약 1.5 GB | 불가 |

- **CMA 가 한계다.** VTA 가 쓰는 연속 메모리(CMA)는 256 MB 다. small 은 층 가중치 약 85 MB 에 명령 큐 약 45 MB 를 더해도 여유 있게 들어간다. lm_head 는 ARM float 라 CMA 를 쓰지 않는다.
- **medium 은 int8 가중치만 약 300 MB 라 CMA 에 다 들어가지 않는다.** 층을 나눠 번갈아 올려야 하는데, 그러면 매번 메모리 복사가 생겨 훨씬 느려진다.
- **보드 전체 RAM 이 약 1.5 GB 다.** float 부분(임베딩·lm_head 약 155 MB, float 층)까지 생각하면 medium 이상은 무리다.
- **생성 문장의 질은 small 수준이다.** 그럴듯하게 시작해도 금방 엉뚱하게 흐르는 것은 모델이 작기 때문이다. int8 로 줄여 원본과 약 85% 같아진 영향도 조금 있다. 또 영어로만 학습해서 한국어는 이어 쓰지 못한다.

## 3. NEST-C 에서 그대로는 안 되는 이유

- **임포터:** opset 13 이상의 Squeeze/Unsqueeze 를 못 읽는다. 축을 속성에서만 읽기 때문이다.
- **VTA 번들 생성기:** MatMul, Gather, Tanh, Sqrt, Select, Slice 등이 하나라도 있으면 `llvm_unreachable` 로 죽는다.
- **VTA 하드웨어:** 실제로 도는 연산은 **Convolution 하나뿐**이다. FC 도 번들 안에서 ARM 함수로 돈다.
- **보드 런타임 결함:**
  - `softmax()` 행 인덱스가 `n*inDim0` 이다. `inDim1` 이어야 한다.
  - `fullyconnected_cpu` 는 입력이 1행일 때만 계산한다.
  - 이 구성에서는 둘 다 쓰지 않아 피해 간다.
- **양자화:** 텐서당 대칭, 2의 거듭제곱 스케일 int8 이다. 그대로 쓰면 GPT-2 활성값 이상치를 못 견딘다. 실측 0/20 이다. 이상치는 l2_fc2 출력 2342, l11_proj 출력 -2600 같은 것들이다.
- **전체 모델 단일 CPU 번들:** 임포트·컴파일은 된다. 다만 보드에서 창당 170 초로 느리다.

## 4. 변형 규칙

| 규칙 | 내용 | 없애는 문제 |
|---|---|---|
| R1 | ONNX opset 12, 길이 32 고정, KV 캐시 없음, eager 어텐션, onnxsim | Squeeze/Unsqueeze, Shape/Slice 사슬, 동적 shape |
| R2 | 인과 마스크를 상수로 (실행기에서 j ≤ i 만 계산) | Where, Equal, Cast |
| R3 | 임베딩 wte[ids]+wpe 는 호스트(실행기)가 계산 | Gather, int64 입력 |
| R4 | c_attn 을 q·k·v 로 나눠 2D Linear 로. 번들에서는 qkv 768→2304 하나로 | Split, 3D MatMul |
| R5 | Linear 를 1x1 Conv (`[1,1,S,K]` NHWC, 필터 `[N,1,1,K]`) 로. 768/2304/3072 는 16 의 배수 | VTA 가 Linear 를 하드웨어로 못 도는 문제 |
| R6 | **수동 파티션**: Linear 하나 = VTA 번들 하나. LN·어텐션·GELU·잔차·lm_head 는 실행기(ARM float, OpenMP) | 번들 생성기의 unreachable, NestPartitioner 미빌드 |
| R7 | 양자화 프로파일을 PyTorch 보정 통계로 직접 쓴다. 그래프 해시는 컴파일 오류 메시지에서 받는다 | 이미지 입력이 아니라 image-classifier 로 프로파일을 못 뜨는 문제 |
| R8 | **채널별 스케일 이동**: `x'=x/s`, `W'=W·s/t`, `b'=b/t`, `y=y'·t`. `s_k = max|x_k|^0.8 / max|W_:k|^0.2`, `t` 는 출력 채널·가중치 행 범위를 반씩 맞춤. 나누기·곱하기는 실행기가 한다 | 텐서당 int8 의 이상치 문제 (0/20 → 17/20) |
| R9 | int8 에 가장 민감한 층 2개(`l4_fc`, `l7_fc2`)는 ARM float 로 | 남은 정확도 손실 일부 (시뮬레이션 108 → 113/120) |

여러 VTA 번들은 전역 명령 큐 `vtaCmdH` 하나를 같이 쓴다. 그래서 한 프로세스에서 46개를 함께 올릴 수 있다. 번들은 `-bundle-api=dynamic` 으로 만들고, 실행기는 크기와 입출력 위치를 `<층>_config` 에서 읽는다.

## 5. 단계별 결과

| 단계 | 어디서 | 결과 |
|---|---|---|
| 0. ONNX (R1–R4) | 서버 | PyTorch 대비 최대 오차 1.1e-4, top-1 20/20 |
| 1. 전체 모델 CPU 번들 | 서버 x86 | 20/20, 창당 3.75 s |
| 2. 같은 번들 | 보드 aarch64 | 2/2, 창당 **170 s** |
| 3. 층 번들 + 실행기, float | 서버 | 120/120, greedy 생성 40토큰이 HF 와 40/40 같음 |
| 4. 층 번들 + 실행기, CPU int8, R8 | 서버 | 17/20 |
| 5. 보드 VTA 첫 실행 (48개 전부 VTA) | 보드 | 15/20, 창당 0.99 s, CMA 누수 0, oops 0 |
| 6. R9 (float 2개) + OpenMP + 120창 평가 | 서버 CPU int8 | 110/120 |
| 7. 같은 구성 | **보드 VTA** | **102/120, 창당 0.81 s, 토큰당 0.80 s** |

**보드 창당 0.81 초의 내역**

| 계산 | 시간 |
|---|---|
| VTA 층 46개 | 0.51 s |
| float 층 2개 | 0.17 s |
| lm_head | 0.04 s |
| LN·어텐션·GELU | 0.09 s |

**R8 값을 층마다 따로 고르기(`sim_search.py`)**
- 층 출력 MSE 는 1~42 배 줄었다.
- 전체 정확도는 그대로였다(보류 100창 89 → 88). 그래서 쓰지 않았다.

## 6. 사용법

**웹 폼으로 (권장, 휴대폰 GitHub 앱도 됨)**
- 위치: udonghun/nest-compiler → Actions → **gpt2-chat** → **Run workflow**
- 입력: 문장, 토큰 수(1~200), 방식(샘플링/greedy), 온도, 시드
- 결과: 실행 페이지 Summary 에 이어 쓴 문장이 나온다
- 동작: 보드 `~/gpt2-vta`(medium 은 `~/gpt2-medium-vta`) 의 모델을 그대로 쓴다. 보드 순서 줄(`zcu102-board`)에 서며, 한 번에 약 30초 + 토큰당 small 0.26초, medium 1.0초(KV 캐시) 걸린다
- 문맥: KV 캐시 실행기는 최대 1024토큰을 본다(예전 창 단위는 최근 32토큰). `gpt2_chat.py --window` 로 예전 방식을 쓸 수 있다

**fork CI 로 돌리기 (기본)**
- `main` 의 `donghunyu/gpt2/` 코드를 바꿔 푸시하면 `gpt2-board` workflow 가 돈다. Actions → gpt2-board → Run workflow 로 직접 돌릴 수도 있다.
- 데모 문장은 `donghunyu/gpt2/demo.txt` 에 한 줄에 하나씩 적는다.
- 결과는 Actions 실행 요약에 나온다.

**서버에서 (venv: torch cpu, transformers 4.49, onnx 1.16.2, onnxsim)**

```sh
python prep_vta.py --out out --float l4_fc,l7_fc2
python gen_glue.py --out out
./compile_layers.sh vta out/vta      # 보드용
./compile_layers.sh q8 out/q8        # 서버 int8 예상
./run_server.sh out/q8
```

**보드에서 직접 (CI 가 `~/gpt2-vta` 에 빌드해 둔 뒤, CI 가 돌지 않을 때만)**

```sh
cd ~/gpt2-vta
sudo python3 gpt2_chat.py "We wish you a merry" -n 30
```

문장 하나를 생성할 때마다 `gpt2_chat.py` 가 끝에서 페이지 캐시를 비우고 CmaFree 를 보여 준다. 손으로 청소할 필요는 없다.

생성 중에는 Ctrl+C 를 누르지 않는다. VTA 가 열린 채 끊기면 보드를 재부팅해야 한다.

## 7. 남은 문제

- **보드 VTA 가 같은 설정의 서버 CPU int8 보다 8창 낮다** (102 대 110).
  - VTA 의 재양자화(시프트) 반올림 차이로 추정한다. 확인하지 않았다.
- **CMA 가 마지막 실행에서 120 kB 줄었다.** 반복 실행 때 쌓이는지 봐야 한다.
- **보드에서 페이지 캐시가 CMA 를 차지한다.** 실행 뒤 CmaFree 가 바닥으로 보일 수 있다. `board-gpt2.sh` 가 실행 전후에 비운다.
- **KV 캐시 뒤에도 보드 생성은 가중치 읽기가 대부분이다.** 토큰마다 VTA 가 층 가중치 전체를 다시 읽는다(1-2 절). 더 줄이려면 VTA 쪽 가중치 재사용(여러 문장을 묶어 처리 등)이 필요하다.
- **프롬프트를 한 토큰씩 넣는다.** 긴 문장을 넣으면 그만큼 기다린다(medium 토큰당 약 0.9초). 프롬프트만 S=32 번들로 한 번에 넣으면 줄일 수 있다.
- **GPT-2 small 은 영어 전용이다.** 한국어는 이어 쓰지 못한다.

## 8. 파일

| 파일 | 하는 일 |
|---|---|
| `prep_vta.py` | 보정(GPT-2 생성 문장 64창), R8, 층 ONNX, 실행기 파라미터, 시험 입력(시험 20 + 보류 100) |
| `gen_profile.py` | Glow 양자화 프로파일 YAML 작성 |
| `compile_layers.sh` | 층 번들 컴파일 (`vta` / `q8` / `float`) |
| `gen_glue.py` | 실행기 `gpt2_run.cpp` 생성 (float 층, `--gen` 생성 모드, OpenMP) |
| `board-gpt2.sh` | 보드 빌드·정확도·데모, CMA·oops 확인 |
| `gpt2_chat.py` | 보드용 토크나이저와 문장 이어 쓰기 (표준 라이브러리만) |
| `run_server.sh`, `compare.py`, `check_gen.py` | 서버 검증 |
| `sim_smooth.py`, `sim_search.py`, `sim_float.py` | int8 시뮬레이션 (R8, 층별 탐색, float 층 고르기) |
| `export_gpt2.py`, `check_onnx.py`, `make_layers.py` | 전체 모델 ONNX, 층 ONNX 생성 함수 |
| `ci/board.sh`, `ci/chat.sh` | CI 스크립트: 보드 설치·시험, 문장 입력 폼 (`.github/workflows/gpt2-board.yml`, `gpt2-chat.yml` 카드가 부른다) |
