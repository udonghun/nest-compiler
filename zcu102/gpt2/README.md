# GPT-2 small on ZCU102 VTA

GPT-2 small(124M)을 NEST-C 로 컴파일해 ZCU102 보드 VTA 에서 돌리는 실험이다.
`.github/workflows/gpt2-board.yml` 이 udonghun fork 의 `gpt2-vta` 브랜치에서 돌린다.

## 구조

- **VTA int8 (번들 48개)**: Linear 층. 블록마다 qkv 768→2304, proj 768→768, fc 768→3072, fc2 3072→768. 각 층을 1x1 Conv ONNX 로 바꿔 층마다 번들 하나로 만든다.
- **ARM float (실행기 `gpt2_run`)**: LayerNorm, 어텐션(softmax, 인과 마스크), GELU, 잔차 덧셈, lm_head.
  - lm_head 는 wte 이고 마지막 위치 하나만 계산한다.
  - 임베딩 `wte[ids] + wpe` 는 호스트가 미리 계산해 입력 `x[32,768]` 으로 넣는다.

VTA 번들들은 전역 명령 큐 `vtaCmdH` 하나를 같이 쓴다. 그래서 한 프로세스에 48개를 함께 올릴 수 있다.

## 변형 규칙

| 규칙 | 내용 |
|---|---|
| R1 | opset 12, 길이 32 고정, KV 캐시 없음, eager 어텐션 |
| R2 | 인과 마스크를 상수로 바꾼다 (실행기 안에서 처리) |
| R3 | 임베딩은 호스트에서 계산한다. Gather 와 int64 입력이 사라진다 |
| R4 | c_attn 을 q, k, v 로 나눠 2D Linear 로 만든다. 번들에서는 qkv 하나로 다시 합친다 |
| R5 | Linear 를 1x1 Conv 로 바꾼다 (`[1,1,S,K]` NHWC). VTA 는 Conv 만 하드웨어로 돌린다 |
| R8 | 채널별 스케일 이동. 텐서당 2의 거듭제곱 int8 의 한계를 넘기 위한 것이다 (아래) |

**R8 식.** `x' = x/s`, `W' = W·s/t`, `b' = b/t`, `y = y'·t` 이다.

- `s_k = max|x_k|^0.8 / max|W_:k|^0.2`
- `t` 는 출력 채널 범위와 가중치 행 범위를 반씩 맞춘다.

나누기와 곱하기는 실행기가 양자화 앞뒤에서 한다. 이 규칙이 없으면 int8 정확도가 0/20 이다(서버 CPU int8 실측). 적용하면 17/20 이다.

## 파일

| 파일 | 하는 일 |
|---|---|
| `prep_vta.py` | 보정(GPT-2 가 생성한 문장 64창), R8, 층 ONNX, 실행기 파라미터, 시험 입력 |
| `gen_profile.py` | PyTorch 통계로 Glow 양자화 프로파일 YAML 을 직접 쓴다 (해시는 컴파일 오류 메시지에서 받는다) |
| `compile_layers.sh` | 층 48개를 `vta`, `q8`(CPU int8), `float` 번들로 만든다 |
| `gen_glue.py` | 실행기 소스 `gpt2_run.cpp` 를 생성한다 |
| `run_server.sh` | 서버에서 CPU 번들로 실행기를 검증한다 |
| `board-gpt2.sh` | 보드에서 빌드·실행하고, CMA 와 커널 oops 를 확인한다 |
| `compare.py` | HF fp32 와 비교한다 |
| `export_gpt2.py`, `check_onnx.py` | 전체 모델 ONNX 를 만들고 검증한다 (CPU 단일 번들 시험용) |
| `sim_smooth.py` | int8 양자화 시뮬레이션 |

## 지금까지의 결과 (2026-12-11, 서버)

| 구성 | top-1 (20창) | 창당 시간 (x86) |
|---|---|---|
| 전체 모델 CPU 단일 번들 (float) | 20/20 | 3.75 s |
| 같은 번들을 보드 aarch64 에서 | 2/2 | 170 s |
| 층 번들 + 실행기, CPU float | 20/20 | 87 ms |
| 층 번들 + 실행기, CPU int8, R8 | 17/20 | 148 ms |
