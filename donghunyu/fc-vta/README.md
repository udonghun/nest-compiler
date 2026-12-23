# FullyConnected / MatMul 을 VTA 로 보내기

2026-12-22 ~ 23, 브랜치 `fc-vta`. 서버 시뮬레이터까지 확인했고 **보드 측정은 아직 없다.**

## 무엇이 바뀌었나

NEST-C 의 VTA 백엔드는 Conv 만 FPGA 로 보내고 FullyConnected 는 ARM 에서 계산했다.
MatMul 은 아예 컴파일되지 않았다. 이제 FC 와 상수 가중치 MatMul 을 1x1 Conv 로 바꿔 VTA 로 보낸다.

```
전:  x[S,K] ─ fullyconnected()            (ARM)
후:  x[S,K] ─ Reshape[1,1,S,K] ─ Conv1x1 ─ Reshape[S,N]     Conv 는 convolution_wo_tr() (FPGA)
```

GPT-2 때는 `make_layers.py` 가 층마다 ONNX 를 손으로 1x1 Conv 로 바꿔야 했다.
이제 Gemm 이나 MatMul 이 든 ONNX 를 그대로 넣으면 컴파일러가 한다.

## 왜 이 방식인가

| 결정 | 이유 |
|---|---|
| 문장 길이 S 를 폭으로 (`[1,1,S,K]`) | Glow 에 있는 `ConvertFullyConnectedToConvolution` 은 S 를 배치로 둔다. VTA 런타임은 이미지 한 장을 타일로 나누므로 S 행을 한 번에 못 보낸다 |
| bias 에 `2^(shift-1)` 을 더함 | VTA 는 결과를 버림, CPU FC 는 반올림한다. 그대로 바꾸면 층마다 평균 반 칸씩 작아진다 |
| 양자화가 끝난 뒤에 변환 | 그래프 해시와 노드 이름이 그대로라 기존 프로파일(yaml)을 계속 쓴다 |
| 기본 타일을 폭 128 까지 | 상류 기본값 14 는 S=32 를 세 번으로 쪼갠다. 최소 타일 높이 7 x 128 이 입력 버퍼 절반(1024)에 들어간다 |

## CPU 에 남는 경우

입력 K 나 출력 N 이 16 의 배수가 아닐 때, 스케일 비율이 2 의 거듭제곱이 아니거나 1 이하일 때,
offset 이 0 이 아닐 때, 가중치나 bias 가 상수가 아닐 때. ResNet-18 의 마지막 FC(출력 1000)도 여기 해당한다.
전부 끄려면 `-vta-fc-to-conv=false`.

## 확인한 것

같은 ONNX 를 변환을 켜고 끈 채 컴파일해, 생성된 번들을 VTA 시뮬레이터에서 돌려 비교했다.

| 모델 | 출력 개수 | 다른 값 | 최대 차이 |
|---|---|---|---|
| GPT-2 small `l0_fc` (32x768 → 3072, 실제 가중치) | 98,304 | 97 | 1 단계 |
| Gemm S=1 / 8 / 32 / 100 / 200 | 32 ~ 16,384 | 0 / 1 / 14 / 11 / 11 | 1 단계 |
| MatMul (bias 없음) | 1,024 | 0 | 0 |
| Gemm-ReLU-Gemm | 512 | 0 | 0 |
| Gemm 출력 1000 (CPU 에 남음) | 4,000 | 0 | 0 |

다른 값은 음수의 정확한 절반값(-2.5 등)이다. CPU 는 -3, VTA 는 -2 로 반올림한다.
float 대비 평균 오차는 켜나 끄나 같다.

- 단위 시험 `VTASaverTest` 에 셋을 추가했다(`fcToVTAConv`, `matMulToVTAConv`, `fcStaysOnCPU`). 35/35 통과.
  `NESTVTABackendTest` 12/12, `VTABundleOpsTest` 16/16, `NESTVTAInterpreterBackendTest` 통과.
- 이미 Conv 인 모델은 그대로다. ResNet-18 과 GPT-2 Conv 층 3개의 생성 코드·가중치가 이전 컴파일러와 같다.
- `NESTC_EVTA_GRAPH_OPT=ON` 빌드에서도 단위 시험 35/35 통과, GPT-2 층과 Gemm-ReLU-Gemm 의 출력이 기본 빌드와 같다.

## MatMul 확장 (2026-12-23)

| MatMul | 전 | 후 |
|---|---|---|
| 3차원 `[B,S,K]` x 상수 가중치 | 컴파일 실패 | 배치를 행으로 합쳐 1x1 Conv 하나로 VTA |
| 계산값 x 계산값 (어텐션의 QK, AV) | 컴파일 실패 | `vta_matmul()`: 실행할 때 오른쪽 값을 VTA 가중치 배치로 옮겨 1x1 Conv 로 계산 |
| 스케일이 VTA 에 안 맞는 int8, 양자화가 안 된 float | 컴파일 실패 | `cpu_matmul()`, `cpu_matmul_f32()` |

- K, N 이 16 의 배수가 아니면 0 으로 채운다. 상수 가중치 FC 는 아직 채우지 않고 CPU 에 남긴다.
- 이 함수들은 vtalib(서브모듈)이 아니라 생성된 번들 코드에 들어간다. MatMul 이 없는 모델의 코드는 그대로다.
- `-vta-matmul=false` 로 CPU 에서 계산할 수 있다. 반올림 규칙이 같아 결과는 비트까지 같다.
- Glow 의 BatchMatMul 분해(Slice/Concat)를 VTA 에서는 하지 않는다. int8 Concat 이 없어 막혔던 부분이다.

**함께 찾은 버그:** vtalib 의 `softmax()` 는 다음 행의 위치를 열 수가 아니라 행 수로 계산한다.
한 행짜리(분류 모델)에서만 맞고, 여러 행이면 결과가 틀리고 메모리를 넘어 쓴다.
서브모듈은 고치지 않고, 여러 행이면 한 행씩 호출하는 코드를 만들게 했다.

시뮬레이터 결과:

| 모델 | VTA 와 CPU MatMul 비교 |
|---|---|
| `[1,32,64]`, `[4,16,64]` x 상수 | Conv 로 변환됨. CPU FC 와 0.3% 가 1 단계 차이(절반값) |
| 계산값끼리: 3x32x64x32, 3x20x64x20, 2x16x24x16, 2x150x32x150, 2D | 비트까지 같음 |
| 어텐션 블록(3 헤드, 192 차원, 32 토큰: QKV-MatMul-Softmax-MatMul-출력층) | 곱셈 6 개가 모두 VTA. MatMul 을 CPU 로 돌린 것과 비트까지 같음 |

어텐션 블록에서 층까지 전부 CPU 로 돌린 것과는 9% 가 최대 3 단계 다르다. FC 의 절반값 반올림 차이가
softmax 를 거치며 커진 것이다. float 대비 평균 오차는 0.0646(VTA)과 0.0640(CPU)이다.

그 밖의 확인: VTASaverTest 36/36, NESTVTABackendTest 12/12(둘 다 기본과 NESTC_EVTA_GRAPH_OPT=ON),
VTABundleOpsTest 16/16, NESTVTAInterpreterBackendTest 4/4. GRAPH_OPT 빌드로 만든 번들도 결과가 같다.
ResNet-18 과 GPT-2 층 3 개(l0_fc, l5_proj, l11_fc2)는 원래 컴파일러와 코드, 가중치가 똑같다.

**속도는 모른다.** 어텐션 MatMul 은 작아서(32x64x32) 버퍼 준비와 동기화가 계산보다 오래 걸릴 수 있다.
보드에서 `-vta-matmul` 을 켜고 꺼서 재고, 느리면 크기 기준을 둬야 한다.

## 안 되는 것

- FC 뒤의 ReLU 는 Conv 에 합쳐지지 않고 ARM 에서 돈다.
- 트랜스포머 전체를 번들 하나로 만들려면 LayerNorm 과 GELU(또는 SiLU)가 더 필요하다. VTA 백엔드에
  직접 지원하는 코드가 없다. Mul 은 float 로 ARM 에서만 된다.
