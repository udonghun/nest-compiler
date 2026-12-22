# FullyConnected / MatMul 을 VTA 로 보내기

2026-12-22, 브랜치 `fc-vta`. 서버 시뮬레이터까지 확인했고 **보드 측정은 아직 없다.**

## 무엇이 바뀌었나

NEST-C 의 VTA 백엔드는 Conv 만 FPGA 로 보내고 FullyConnected 는 ARM 에서 계산했다.
상수 가중치 MatMul 은 아예 컴파일되지 않았다. 이제 둘 다 1x1 Conv 로 바꿔 VTA 로 보낸다.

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

## 안 되는 것

- 3차원 MatMul `[1,S,K] x [K,N]`: Glow 가 Slice/Concat 으로 나누는데 VTA 백엔드에 int8 Concat 이 없다.
  ONNX 를 2차원(Gemm 또는 2D MatMul)으로 내보내야 한다.
- 두 입력이 모두 활성값인 MatMul(어텐션의 QK, AV): 오류를 내고 멈춘다. 전처럼 CPU 번들로 나눠야 한다.
- FC 뒤의 ReLU 는 Conv 에 합쳐지지 않고 ARM 에서 돈다.
- LayerNorm, GELU, Softmax 는 여전히 VTA 번들 밖이다. 트랜스포머 전체가 번들 하나로 나오는 것은 아니다.
