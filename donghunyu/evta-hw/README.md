# EVTA 하드웨어 — ZCU102 용 4코어 비트스트림을 직접 합성한다

지금 보드는 ETRI 가 배포한 완성 비트스트림(`zcu102_4_1x16_i8w8a32_16_15_18_17.bit`)을 쓴다.
설계 소스는 공개되지 않았다. 이 폴더는 그 비트스트림을 **우리 손으로 다시 만들고,
푸시하면 합성까지 자동으로 도는** 것을 목표로 한다.

## 자동화 구조

```
push (donghunyu/evta-hw/**)  ─▶  evta-synth.yml  ─▶  러너 sota-aip-synth (서버, 라벨 vivado-zcu)
                                                      └▶ docker exec vivado-zcu  (Vivado 2026.1)
                                                           └▶ 비트스트림·보고서 → Actions 산출물
```

| 무엇 | 어디 |
|---|---|
| 컨테이너 | 서버 `~/vivado-zcu` (Dockerfile·run.sh 는 `docker/`). CPU 12, 메모리 32 GB 로 제한 |
| 라이선스 | Vivado Enterprise 60일 평가판, 컨테이너 MAC `02:5a:43:55:39:01` 에 고정, **2027-02-15 만료** |
| 설치 | Vitis 2026.1 (Vivado + Vitis HLS), 장치는 Zynq UltraScale+ MPSoC 만 |
| 러너 | `sota-aip-synth` (라벨 `vivado-zcu`). 보드 러너와 따로 있어 합성이 길어도 보드 시험을 막지 않는다 |

수동 실행: Actions → evta-synth → Run workflow → target (`csim hls` / `csim` / `hls` / `smoke` / `evta`).
버튼은 이 워크플로가 포크 main 에 들어간 뒤에 보인다. 그 전에는 `evta-hw` 브랜치 푸시로 돈다.

## 왜 TVM VTA 를 고쳐 쓰나 (2026-12-17 조사)

ETRI EVTA 는 TVM VTA 를 조금 고친 것이다. NEST-C 런타임(`vta/vtalib/include/zcu102/vta/hw_spec.h`)과
TVM `3rdparty/vta-hw` 를 비교한 결과:

| 항목 | TVM VTA | ETRI EVTA |
|---|---|---|
| 레지스터 | 코어당 fetch/load/compute/store, `0xA0000000` 부터 0x1000 간격 | 같음, 코어 n 은 `0xA00n0000` |
| 명령 | 128 비트 | 256 비트 (필드 배치 같고 뒤에 빈 칸) |
| uop | 32 비트 | 64 비트 (필드 같고 칸만 넓음) |
| LOAD/STORE/GEMM/ALU(MIN·MAX·ADD·SHR) | 있음 | 같음 |
| ALU MUL | 인코딩만 있고 HLS 는 계산 안 함 | BNN 쪽 `conv_kernel_scale` 만 씀 |
| XP_GEMM, MEM_ID_MOVE | 없음 | 있음 — BNN 경로에서만 씀 (ResNet·GPT-2 는 안 씀) |
| GEM `gemm_from_output` 비트 | 없음 | 있지만 런타임이 항상 0 을 넣음 |

4코어 설정(입력 2048·가중치 1024·누산 2048 줄)에서는 uop 필드 폭도 TVM 과 같다.

참고로 ETRI **시뮬레이터**(`lib/simulator`, `include/simulator/hw_spec.h`)는 보드 형식이 아니라
TVM 형식(명령 128, uop 32, 메모리 id 2비트)이다. 보드용 런타임만 256/64 를 쓴다.

## C 모델 (`hls/`, 순서 1) — 2026-12-17 완료

`hls/vta.cc`·`vta.h` 는 TVM `hardware/xilinx/src` 를 가져와 고친 것이고, `hls/evta_spec.h` 가
ETRI 보드 형식(명령 256, uop 64, 기본값은 4코어 구성 16/15/18/17)이다. TVM 대비 바꾼 것:

| 바꾼 것 | 이유 |
|---|---|
| 명령·uop 형식 → `evta_spec.h` | ETRI 런타임이 보드에 보내는 바이트 그대로 받기 위해 |
| SHR: 시프트 양 32비트, 음수면 왼쪽 시프트 | TVM 은 하위 5비트를 **부호 있는** 값으로 읽어 16~31 시프트가 왼쪽 시프트가 된다. ETRI 시뮬레이터는 `x >> y` (y<0 이면 `x << -y`) |
| GEMM reset 때 출력 버퍼에도 0 | TVM 은 reset 전 합을 출력 버퍼에 남긴다. ETRI 시뮬레이터는 0 을 저장한다 |
| `vta()` 의 입력·가중치·출력 SRAM 을 static 으로 | FPGA 처럼 실행 사이에 내용이 남게 (시뮬레이션용 래퍼만 해당) |
| ALU MUL (32비트 곱) | ETRI BNN 시뮬레이터와 같게. 비교 기준(비 BNN 시뮬레이터)에는 없어 검증은 안 됨 |
| HLS `RESOURCE` → `BIND_OP` (BRAM 인자의 `RAM_1P` 는 삭제) | 2026.1 HLS 에서 `RESOURCE` 가 빠졌고, 최상위 인자의 저장소 지정은 무시된다 |

**검증** (`tb/`, `target=csim`): ETRI 커널 모양의 랜덤 프로그램(입력 패딩 로드, 가중치 로드, uop·bias 로드,
reset, GEMM, ALU, store, 의존 토큰)을 만들어 **같은 프로그램을 두 형식으로 인코딩**한다.

- ETRI 런타임의 zcu102 구조체(`include/zcu102/vta/hw_spec.h`)로 256/64 인코딩 → HLS C 모델 `vta()`
- ETRI 시뮬레이터 구조체로 128/32 인코딩 → `sim_driver.cc`

같은 DRAM 에서 출발해 저장된 출력이 바이트 단위로 같아야 통과다. 시드 1~4, 프로그램 3,200개(명령
약 9만 개)가 모두 일치했다. TVM 원래 SHR 로 되돌리면 첫 몇 프로그램에서 바로 불일치가 난다 — 시험이
차이를 잡는다는 확인이다. ETRI 소스는 저장소에 넣지 않는다. `ci/synth.sh` 가 실행 때 서버
`~/nestc-upstream/vta/vtalib` 에서 복사한다.

**ResNet-18 conv 비교** (`tb/resnet/`, 같은 `target=csim` 에서 돈다): NEST-C 가 실제로 부르는 ETRI conv 커널
`convolution_wo_tr`(`vta_lib lib/Bundle/VTABundle.cpp`)를 ResNet-18 의 VTA conv 10층 모양과 컴파일러의 타일
스케줄(`include/Backends/VTA/VTASchedules.h`)로 돌린다. 같은 소스를 두 번 빌드한다.

| 빌드 | 런타임 | 장치 |
|---|---|---|
| `resnet_board` | ETRI **보드** 런타임 (`lib/zcu102/api.cc`, 256비트 명령) | `fake_driver.cc` — `driver.h` 의 10개 함수를 HLS C 모델로 잇는다 |
| `resnet_sim` | ETRI 시뮬레이터 런타임 (`lib/simulator/runtime.cc`, 128비트) | `sim_driver.cc` |

입력이 같으므로 두 출력이 같아야 하고, VTA 레이아웃으로 짠 CPU 참조 conv(`(합 + bias) >> shift`, relu,
int8 자르기)와도 같아야 한다. 2026-12-17 에 10층 모두 세 쪽이 바이트 단위로 같았다(출력 0 아닌 값 46~100%,
값 128~256 가지 — 포화되지 않은 실제 결과). 보드 런타임이 보드에 보내는 명령 바이트를 그대로 HLS 모델이
받아 돌린 것이라, 명령 형식과 의존 토큰 처리까지 확인된다.

conv1(7×7, 입력 3채널)은 빠져 있다. 컴파일러는 입력 채널이 16 의 배수일 때만 conv 를 VTA 로 보내므로
(`VTASave.cpp` 의 `srcDims[3] % 16 == 0`) conv1 은 CPU 에서 돈다. 16채널로 채워 억지로 VTA 커널에 넣으면 ETRI
런타임이 두 쪽 다 segfault 한다 — HLS 모델과 무관하다.

알려진 차이 (ETRI 런타임은 이렇게 쓰지 않으므로 시험에서 피했다):

- ACC 로드 직후 GEMM/ALU 없이 바로 store 하면, HLS 는 출력 버퍼의 옛 값을, 시뮬레이터는 로드한 값을
  잘라 저장한다. ETRI 커널은 store 전에 항상 SHR·MIN·MAX 를 거친다.
- 시프트 양이 32 이상일 때의 값은 실제 ETRI 하드웨어에서 확인하지 않았다 (시뮬레이터 x86 동작에 맞춤).

## HLS 합성 (`hls/csynth.tcl`, `target=hls`) — 2026-12-17

TVM `hls.tcl` 처럼 fetch / load / compute / store 를 IP 4개로 따로 합성하고 IP 카탈로그(zip)로 내보낸다.
Vitis HLS 2026.1 은 `vitis_hls` 대신 `vitis-run --mode hls --tcl` 로 부르고, `-tclargs` 가 없어 인자는
환경 변수(`EVTA_OUT`, `EVTA_PERIOD`, `EVTA_TOPS`)로 받는다. 메모리 나눔과 HLS 클록 목표(2 ns)는 TVM 의
zcu104 설정을 따랐다 — 버퍼 크기가 ETRI 4코어 구성(15/18/17)과 같다.

[실행 50007329235](https://github.com/udonghun/nest-compiler/actions/runs/50007329235), 76초, IP 4개 모두 생성:

| 모듈 | 목표 / 추정 클록 | BRAM_18K | DSP | FF | LUT |
|---|---|---|---|---|---|
| fetch | 2.00 / 1.46 ns (685 MHz) | 15 | 0 | 1,628 | 1,609 |
| load | 2.00 / 2.48 ns (403 MHz) | 8 | 0 | 3,458 | 6,102 |
| compute | 2.00 / 2.50 ns (400 MHz) | 85 | 156 | 48,051 | 31,816 |
| store | 2.00 / 1.46 ns (685 MHz) | 0 | 0 | 1,427 | 1,487 |
| **코어 1개** | | 108 (5.9%) | 156 (6.2%) | 54,564 (10.0%) | 41,014 (15.0%) |

- **GEMM 루프 II=1** (매 클록 uop 하나 = 8비트 곱셈 256개, DSP 128개), ALU 루프 II=2. TVM 설계와 같다.
- 데이터·uop·명령·store 포트에서 AXI 버스트가 추론됐다.
- 내보낸 BRAM 포트: 입력·출력 128비트, 가중치 1024비트 × 2뱅크. load 와 compute 의 포트가 짝이 맞아
  블록 디자인에서 BRAM 을 공유할 수 있다 (TVM `vivado.tcl` 이 기대하는 모양).
- 추정 클록 2.5 ns 는 HLS 목표 2 ns 를 못 맞춘 값이지만 400 MHz 상당이라 300 MHz 근처 구현에는 여유가 있다.
  실제 타이밍은 배치배선 뒤에 본다.
- **표에 없는 것:** 코어 사이에 두는 입력·가중치·출력 BRAM 은 블록 디자인에서 생긴다. 대략 코어당
  BRAM_18K 150개(가중치 2 Mbit 가 대부분) — 합치면 코어당 ~260개, 4코어 ~1,040개(XCZU9EG 1,824개의 57%).
  LUT 는 4코어 ~165k(60%)에 인터커넥트가 더해진다. 4코어가 들어갈 것으로 보이지만 넉넉하지는 않다.

## 순서

1. ~~**C 모델 이식·검증**~~ — 위 절. 랜덤 프로그램과 ResNet-18 conv 10층 모두 일치.
2. ~~**HLS 합성**~~ — 위 절. IP 4개.
3. **4코어 블록 디자인** — TVM `vivado.tcl` 기반, VTA 4개를 `0xA00n0000` 에, coherent 포트. `target=evta`
   로 합성→배치배선→비트스트림.
4. **보드 시험** — 새 비트스트림으로 ResNet·GPT-2 를 돌려 ETRI 비트스트림 기준값과 비교.

푸시하면 `csim hls` 를 차례로 돈다(약 2분). `smoke` (라이선스·도구 확인)는 수동 실행으로 돌린다.
