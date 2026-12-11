# ZCU102 보드 메모리와 GPT-2 모델 크기

GPT-2 small 다음으로 어느 크기까지 보드 VTA 에 올릴 수 있는지 조사한 내용이다.
제약은 보드 메모리, 그중에서도 VTA 가 쓰는 CMA 다.

- **조사일:** 2026-12-11
- **확인 방법:** 보드에서 읽기만 했다 (`/proc/cmdline`, `/proc/meminfo`, `/proc/iomem`, `/proc/device-tree`).

## 1. 보드 메모리 현황

| 항목 | 값 | 출처 |
|---|---|---|
| 부팅 인자 | `earlycon console=ttyPS0,115200 clk_ignore_unused root=/dev/mmcblk0p2 rw rootwait` (`cma=` 없음) | `/proc/cmdline` |
| 리눅스가 아는 물리 메모리 | `0x0000_0000 ~ 0x6FFF_FFFF` **1.75 GB 하나** | `/proc/iomem`, `memory/reg` |
| 두 번째 메모리 뱅크 | 크기 0 (등록 안 됨) | `memory/reg` 두 번째 항목 |
| 예약 메모리 | `te_linux_shm@60000000` | `reserved-memory` |
| MemTotal | 1,523,928 kB (약 1.5 GB) | `/proc/meminfo` |
| CmaTotal | 262,144 kB (256 MB) | `/proc/meminfo` |
| CmaFree (실행 전) | 약 253,332 kB | `/proc/meminfo` |

- **실제 DDR:** ZCU102 의 PS DDR 은 4 GB 다. 그런데 디바이스 트리에 아래쪽 1.75 GB 만 등록되어 있다. 위쪽 2 GB(`0x8_0000_0000~`)는 리눅스가 모른다.
- **CMA 크기의 출처:** 부팅 인자에 `cma=` 가 없으므로 256 MB 는 커널 설정이나 디바이스 트리의 기본값이다.
- **CMA 와 일반 메모리:** CMA 는 1.75 GB 안에서 떼어 쓴다. CMA 를 늘리면 리눅스 일반 메모리가 그만큼 준다.

## 2. VTA 가 CMA 를 쓰는 방식

- **가중치:** 층 번들의 `<층>_load_module` 이 가중치를 `VTABufferAlloc`(CMA)에 올리고 복사한다. `<층>_destroy_module` 이 그것을 해제한다.
- **실행 중 임시 버퍼:** 층을 실행할 때마다 입출력 버퍼(수백 kB)를 잡았다 놓는다.
- **명령 큐:** VTA 런타임의 명령 큐가 약 45 MB 를 차지한다(`VTA_MAX_XFER` 를 `1<<24` 로 낮춘 값 기준).
- **페이지 캐시:** 페이지 캐시가 CMA 영역을 빌려 쓰면 CmaFree 가 바닥으로 보인다. 실행 전후로 `drop_caches` 를 한다.

## 3. 모델 크기별 필요 메모리

int8 가중치 = 블록 수 × 12 × 폭² (블록당 Linear 4개: qkv 3d², proj d², fc 4d², fc2 4d²).
lm_head 는 ARM 에서 float 로 계산한다 (어휘 50257 × 폭 × 4 바이트).

| 모델 | 블록 / 폭 / 헤드 | int8 가중치 | lm_head float | 토큰당 예상 시간 | 보드에서 |
|---|---|---|---|---|---|
| small 124M | 12 / 768 / 12 | 85 MB | 154 MB | 0.8 초 (실측) | 지금 설정으로 동작 (완료) |
| medium 355M | 24 / 1024 / 16 | 288 MB | 206 MB | 약 2~3 초 | 지금 CMA 256 MB + 스트리밍으로 가능 |
| large 774M | 36 / 1280 / 20 | 708 MB | 257 MB | 약 5~6 초 | 부팅 인자 `cma=768M` 필요 |
| XL 1.5B | 48 / 1600 / 25 | 1,475 MB | 322 MB | 약 10 초 이상 | 1.75 GB 안에 안 들어감. 디바이스 트리 수정 필요 |

예상 시간은 small 실측(창당 0.81 초)을 곱셈 수에 비례해 늘린 값이다.

## 4. 크기별 방법

### medium: CMA 를 바꾸지 않고 스트리밍

- **방식:** 실행기(`gen_glue.py` 가 만드는 `gpt2_run.cpp`)가 VTA 층 가중치를 앞에서부터 `GPT2_RESIDENT_MB`(기본 160 MB)까지만 CMA 에 계속 둔다.
  나머지 층은 실행할 때마다 `load_module` 로 올리고 실행 직후 `destroy_module` 로 내린다.
- **비용:** 창마다 약 130 MB 를 CMA 로 복사한다. 실제 비용은 보드 실측으로 확인한다.
- **설정:** `ci/board.sh` 의 medium 설정은 상주 160 MB, 실행 전 CmaFree 215,000 kB 이상이다.

### large: 부팅 인자 `cma=768M`

- **가중치:** 708 MB 가 전부 CMA 에 상주한다.
- **리눅스 쪽:** 약 1 GB 가 남는다. 다음 세 가지에 충분하다.
  - lm_head 257 MB
  - 보드에서 하는 컴파일·링크
  - python 토크나이저
- **`cma=1G` 이상은 권하지 않는다:** 리눅스 쪽이 0.7 GB 아래로 줄어 보드 빌드 중 메모리가 모자랄 수 있다.

### XL: 이 보드에서는 권하지 않음

- **메모리:** int8 만 1.47 GB 라 지금 1.75 GB 안에 들어가지 않는다.
- **필요한 일 1 — 디바이스 트리:** 메모리 노드에 위쪽 2 GB 뱅크를 넣는다. 부팅 인자가 아니라 디바이스 트리를 다시 만들어야 한다.
- **필요한 일 2 — DMA 주소:** VTA DMA 가 위쪽 주소를 쓸 수 있는지(32비트 주소) 확인한다. CMA 는 아래쪽 2 GB 안에 둬야 할 가능성이 크다.
- **실익:** 토큰당 10 초 이상이고, 텐서당 int8 정확도도 미지수다.

## 5. 부팅 인자를 바꿀 때의 절차

부팅 인자가 틀리면 보드가 부팅되지 않는다. 원격으로는 되돌릴 수 없으니 반드시 현장에서 한다.

1. UART 콘솔(ttyPS0, 115200)을 붙여 부팅 메시지를 볼 수 있게 한다.
2. SD 카드 백업이 있는지 확인한다. 교수님 원본 카드가 아니라 복제본으로 작업한다.
3. 부트 파티션에서 커널 부팅 인자에 `cma=768M` 을 넣는다. U-Boot `bootargs` 또는 부트 스크립트 중 이 카드가 실제로 쓰는 쪽에 넣는다.
4. 재부팅한 뒤 `grep Cma /proc/meminfo` 로 CmaTotal 이 786,432 kB 인지 확인한다.
5. ResNet 보드 시험(fork Actions → resnet-board)을 돌려 기준값이 그대로인지 확인한다.
   - 단일 코어 R18 약 91.7 ms
   - R50 약 420 ms
   - 4코어 23.99 img/s
6. `gpt2cfg.py` 의 `SPECS` 에는 large 가 이미 들어 있다. 다음 두 가지를 더하면 된다.
   - `ci/board.sh` 와 `ci/chat.sh` 에 large 설정: 상주 한도 800 MB, CmaFree 기준
   - workflow 선택지에 `gpt2-large` 추가
