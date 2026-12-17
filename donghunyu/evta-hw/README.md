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

수동 실행: Actions → evta-synth → Run workflow → target (`smoke` / `evta`).

## 왜 TVM VTA 를 고쳐 쓰나 (2026-12-17 조사)

ETRI EVTA 는 TVM VTA 를 조금 고친 것이다. NEST-C 런타임(`vta/vtalib/include/zcu102/vta/hw_spec.h`)과
TVM `3rdparty/vta-hw` 를 비교한 결과:

| 항목 | TVM VTA | ETRI EVTA |
|---|---|---|
| 레지스터 | 코어당 fetch/load/compute/store, `0xA0000000` 부터 0x1000 간격 | 같음, 코어 n 은 `0xA00n0000` |
| 명령 | 128 비트 | 256 비트 (필드 배치 같고 뒤에 빈 칸) |
| uop | 32 비트 | 64 비트 (필드 같고 칸만 넓음) |
| LOAD/STORE/GEMM/ALU(MUL 포함) | 있음 | 같음 |
| XP_GEMM, MEM_ID_MOVE | 없음 | 있음 — BNN 경로에서만 씀 (ResNet·GPT-2 는 안 씀) |

4코어 설정(입력 2048·가중치 1024·누산 2048 줄)에서는 uop 필드 폭도 TVM 과 같다.

## 순서

1. **C 모델 이식·검증** — TVM `vta.cc` 를 ETRI 폭(명령 256, uop 64)으로 고치고, NEST-C 런타임이
   내는 명령 흐름으로 ETRI 시뮬레이터와 비트 단위로 비교.
2. **4코어 블록 디자인** — TVM `vivado.tcl` 기반, VTA 4개를 `0xA00n0000` 에, coherent 포트.
3. **합성** — `target=evta` 로 이 워크플로가 돈다.
4. **보드 시험** — 새 비트스트림으로 ResNet·GPT-2 를 돌려 ETRI 비트스트림 기준값과 비교.

지금은 `target=smoke` (라이선스·도구 확인)만 있다.
