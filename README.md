# udonghun/nest-compiler

[SOTA-PNU/nest-compiler](https://github.com/SOTA-PNU/nest-compiler)(ETRI NEST-C)의 개인 포크다.
NEST-C 로 만든 모델을 **ZCU102 보드의 VTA/EVTA NPU 에서 실제로 돌려 보고**, 그 과정을 GitHub Actions 로 자동화했다.

- **원래 코드:** NEST-C 원래 코드는 바꾸지 않았다.
- **내가 만든 것:** 전부 [`donghunyu/`](donghunyu/README.md) 폴더에 있다. `.github/workflows/` 에는 그 폴더의 스크립트를 부르는 짧은 "접수 카드" 3개만 있다.
- **NEST-C 설명:** 이 설명서 아래에 원래 NEST-C README 가 그대로 이어진다.

## 무엇을 했나

| 주제 | 내용 | 결과 |
|---|---|---|
| **ResNet 보드 CI** | 커밋마다 ResNet-18/50 을 컴파일해 보드 VTA 에서 추론하고, 정답·속도·CMA·커널 오류를 확인 | ResNet-18 단일 코어 장당 약 92 ms. 4코어 23.4~24.0 img/s (단일 코어 대비 약 2.2배). 정답 281/207/340, 확신도가 ETRI 기준값과 일치 |
| **GPT-2 on VTA** | GPT-2 small(124M)을 NEST-C 로 컴파일해 보드 VTA 에서 문장 이어 쓰기 | Linear 48개 중 46개 VTA int8. 다음 토큰이 원본과 85% 일치. 토큰당 0.8 초 (같은 보드 CPU 만으로는 창당 170 초) |

## 구성

![CI 구성: 왼쪽 GitHub, 가운데 AIP 서버, 오른쪽 ZCU102 보드](donghunyu/resnet/docs/ci-overview.png)

| GitHub | AIP 서버 (연구실) | ZCU102 보드 |
|---|---|---|
| nest-compiler 레포, udonghun fork | 러너 2개 (nest-compiler용, udonghun fork용) | 4코어 EVTA 비트스트림 (부팅 시 로드) |
| push·PR 시 job 생성 | model-compiler 빌드 (도커) | vtalib, 번들 빌드 (ARM) |
| 단위 테스트 build 7개 (nest-compiler만) | 보정 → int8 양자화 → 번들 생성 | VTA 추론 (단일 코어, 멀티코어) |
| 결과 요약 표, 로그 14일 보관 | 정답·속도 판정, 기준값 비교 | CMA·커널 오류 확인 |

- **흐름:** ① 서버 러너가 GitHub job 을 받는다 → ② SSH 로 보드에 번들을 보내 추론한다 → ③ 결과를 받아 판정한다 → ④ GitHub 에 결과를 올린다.
- **workflow 파일:** 그림의 `build.yml` 은 [CI 결과서](donghunyu/resnet/docs/zcu102-ci-report.pdf) 작성 당시 기준이다. 이 fork 에서는 지금 `resnet-board.yml` 이 같은 일을 한다.

- **러너 위치:** 보드는 교내망 안에 있어 GitHub 클라우드 러너로는 닿지 않는다. 그래서 같은 공유기 안의 연구실 서버에 러너를 두었다.
- **포트:** 러너가 GitHub 에 먼저 접속해 일을 가져가는 방식이라 외부 포트는 열지 않았다.
- **줄 세우기:** 보드는 한 대다. 보드를 쓰는 작업은 모두 `zcu102-board` 줄에 서서 하나씩 돈다.

## 사용법

| 하고 싶은 것 | 방법 |
|---|---|
| **GPT-2 로 문장 이어 쓰기** | [Actions → gpt2-chat → Run workflow](https://github.com/udonghun/nest-compiler/actions/workflows/gpt2-chat.yml) 에서 영어 문장과 토큰 수(최대 200)를 넣는다. 결과는 실행 페이지 Summary 에 나온다. 휴대폰 GitHub 앱에서도 된다 |
| 컴파일러를 고쳐 ResNet 으로 시험 | 이 저장소에 브랜치를 푸시하면 `resnet-board` 가 보드에서 돈다 (약 40분). 직접 돌리려면 [Actions → resnet-board → Run workflow](https://github.com/udonghun/nest-compiler/actions/workflows/resnet-board.yml) |
| GPT-2 를 고쳐 시험 | `donghunyu/gpt2/` 를 고쳐 `main` 에 푸시하면 `gpt2-board` 가 돈다 (약 8분). 직접 돌리려면 [Actions → gpt2-board → Run workflow](https://github.com/udonghun/nest-compiler/actions/workflows/gpt2-board.yml) |
| 실행 기록 | [Actions](https://github.com/udonghun/nest-compiler/actions) |

**지킬 것**
- **보드 단계에서는 취소하지 않는다.** "보드 실행", "코어 1개", "multi-EVTA" 같은 단계에서 취소하면 FPGA 메모리(CMA)가 반납되지 않아 보드를 재부팅해야 한다. 서버 단계(컴파일, 준비)에서는 취소해도 된다.
- **문서만 고칠 때는** 커밋 메시지에 `[skip ci]` 를 넣는다. `.md` 나 GPT-2 파일만 바뀐 푸시에는 ResNet 시험이 돌지 않는다.
- **교수님 저장소(SOTA-PNU)에는 직접 PR 한다.** 이 포크에서 성과(정확도 유지 + 속도·처리량·메모리 개선)를 확인한 뒤에만 올린다.

## ResNet 돌리는 법

### 모델

모델은 **ResNet-18, ResNet-50 두 개**다. 설정 파일은 코어 수별로 6개다.

| 폴더 | 설정 파일 | CI 기본 실행 |
|---|---|---|
| `donghunyu/resnet/단일코어/18` | resnet18.conf | ✅ |
| `donghunyu/resnet/단일코어/50` | resnet50.conf | ✅ |
| `donghunyu/resnet/멀티코어/18` | resnet18-2core.conf | |
| `donghunyu/resnet/멀티코어/18` | resnet18-4core.conf | ✅ |
| `donghunyu/resnet/멀티코어/50` | resnet50-3core.conf | ✅ |
| `donghunyu/resnet/멀티코어/50` | resnet50-4core.conf | |

- **CI 대상 목록:** CI 가 돌리는 4개는 [`board-test.sh`](donghunyu/resnet/ci/board-test.sh) 위쪽의 `SINGLE_MODELS` / `MULTI_MODELS` 두 줄이 정한다. 이 줄을 고치면 2코어나 R50 4코어도 돌릴 수 있다.
- **새 모델 추가:** 같은 모양으로 폴더와 `.conf` 를 만들고 위 목록에 넣는다.

### 실행

| 방법 | 언제 | 하는 일 |
|---|---|---|
| **버튼** | 코드 변경 없이 다시 돌릴 때 | [Actions → resnet-board → Run workflow](https://github.com/udonghun/nest-compiler/actions/workflows/resnet-board.yml) 에서 브랜치 `main` 그대로 Run workflow. 입력값은 없다. 휴대폰 GitHub 앱에서도 된다 |
| **푸시** | 컴파일러나 스크립트를 고쳤을 때 | 이 저장소의 아무 브랜치에나 푸시하면 자동으로 돈다 |

다만 아래 파일만 바뀐 푸시에는 돌지 않는다.
- `donghunyu/gpt2/`
- `.md` 문서
- `donghunyu/resnet/docs/`
- gpt2 카드 yml

### 단계

러너는 AIP 서버의 `sota-aip-fork` 이고, 카드가 [`donghunyu/resnet/ci/board-test.sh`](donghunyu/resnet/ci/board-test.sh) 를 단계마다 부른다.

| 단계 | 어디서 | 내용 | 취소 |
|---|---|---|---|
| setup | 서버 | 보드 연결·CMA 확인 | 가능 |
| compiler | 서버 | NEST-C 컴파일러 빌드 (같은 커밋이면 건너뜀) | 가능 |
| runtime | 보드 | 보드 런타임 빌드 (같은 커밋이면 건너뜀) | 가능 |
| single | 보드 VTA | 단일코어 R18·R50 | **금지** |
| multi | 보드 VTA | 멀티코어 R18 4코어, R50 3코어 | **금지** |
| summary | 서버 | 결과 표를 실행 페이지 Summary 에 출력 | 가능 |

- **걸리는 시간:** 다시 빌드할 게 없으면 약 5분이다. 컴파일러를 새로 빌드하면 약 40분이다.
- **결과 보는 곳:** 실행 페이지 맨 아래 **Summary** 에 나온다.
- **동시 실행:** gpt2-board, gpt2-chat 과 같은 보드를 쓰므로 `zcu102-board` 줄에서 하나씩 돈다.

기준값 (2026-12-11, run 48627950905):

| 모델 | 결과 |
|---|---|
| ResNet-18 단일코어 | 91.4~91.9 ms/장, 확신도 0.478113 |
| ResNet-50 단일코어 | 419.7~420.2 ms/장 |
| ResNet-18 4코어 | 23.99 img/s |
| ResNet-50 3코어 | 5.63 img/s |

### SOTA-PNU/nest-compiler 에서 돌리려면

- **현재 상태:** SOTA-PNU `main` 에는 `build.yml`(컴파일·단위 시험)만 있고 보드 시험 job 은 없다. 보드 러너 `sota-aip-zcu102`(라벨 `zcu102`)는 그 저장소에 등록되어 있다.

**하는 순서**
1. 다음 두 가지를 SOTA-PNU 쪽 브랜치에 넣는다.
   - `.github/workflows/resnet-board.yml`
   - `donghunyu/resnet/` 폴더 전체
2. `resnet-board.yml` 의 `if: github.repository == 'udonghun/nest-compiler'` 줄을 `'SOTA-PNU/nest-compiler'` 로 바꾸거나 지운다. 지금은 이 포크에서만 돌게 막혀 있다.
3. 브랜치를 **SOTA-PNU 저장소 안에** 푸시하고, 그 브랜치에서 `main` 으로 PR 을 연다. 포크에서 보낸 PR 에서는 보안 규칙 때문에 그쪽 self-hosted 러너가 돌지 않는다.

**주의**
- **보드 충돌:** `concurrency` 줄은 저장소마다 따로다. 포크와 SOTA-PNU 의 CI 가 같은 보드 한 대를 쓰므로 두 저장소에서 동시에 돌리지 않는다.
- **폴더 이름:** `donghunyu/` 대신 다른 이름(예: `zcu102/`)을 쓰려면 경로 두 곳을 같이 바꾼다.
  - `board-test.sh` 의 `R=` 줄
  - yml 의 `bash donghunyu/...` 줄

### 교수님이 SOTA-PNU 에서 우리 보드로 돌리실 때

위 PR 이 SOTA-PNU `main` 에 합쳐진 뒤부터 된다. GitHub 은 기본 브랜치(`main`)에 있는 workflow 에만 Run workflow 버튼을 보여 준다.

**미리 갖춰져 있어야 하는 것**

| 항목 | 상태 |
|---|---|
| 카드 | `resnet-board.yml` 이 SOTA-PNU `main` 에 있고, `if:` 줄이 SOTA-PNU 를 허용한다 |
| 러너 | SOTA-PNU → Settings → Actions → Runners 에 `sota-aip-zcu102` 가 **Idle**(초록)로 떠 있다. 연구실 AIP 서버에서 서비스로 돌기 때문에 서버가 켜져 있으면 늘 떠 있다 |
| 보드 | 연구실 ZCU102 가 켜져 있고 공유기에 연결되어 있다 |
| 권한 | 버튼은 SOTA-PNU 저장소 쓰기 권한이 있는 계정에서만 보인다 |

**돌리는 법**

| 방법 | 하는 일 |
|---|---|
| **버튼** | SOTA-PNU → **Actions** → 왼쪽 **resnet-board** → 오른쪽 **Run workflow** → 브랜치 `main` → 초록 **Run workflow**. 입력할 값은 없다 |
| **푸시** | 컴파일러를 고쳐 SOTA-PNU 안의 브랜치에 푸시하거나 PR 을 열면 자동으로 돈다 |

결과는 실행 페이지 맨 아래 **Summary** 표에 나온다. 정답, ms/장, img/s, CMA, oops 가 들어 있고, 위 기준값과 비교하면 된다.

**알아 두실 것**
- **대기:** 실행이 "Queued" 에 오래 머물면 두 가지 중 하나다.
  - 러너가 Offline 이다.
  - 이 포크의 보드 시험이 같은 보드를 쓰는 중이다.

  저장소가 다르면 서로 순서를 맞추지 못하므로 포크와 SOTA-PNU 를 동시에 돌리지 않도록 미리 말씀 주시면 좋다.
- **취소:** single·multi(보드 VTA) 단계 중에는 취소하지 않는다. 취소하면 FPGA 메모리가 반납되지 않아 보드를 재부팅해야 한다. setup·compiler 단계에서는 취소해도 된다.
- **이상할 때:** 러너 Offline, 보드 무응답, CMA 부족 같은 문제는 서버·보드를 관리하는 이 포크 주인(udonghun)에게 연락한다. 보드 접속 정보는 공개 저장소에 적지 않는다.
- **GPT-2:** `gpt2-board.yml`·`gpt2-chat.yml` 과 `donghunyu/gpt2/` 도 같은 방식으로 SOTA-PNU 에 올리면, 같은 러너로 문장 이어 쓰기 폼(gpt2-chat)을 쓰실 수 있다. 이 카드들은 AIP 서버의 `~/gpt2` 파이썬 환경과 보드의 `~/gpt2-vta` 를 쓴다. 두 저장소의 러너가 같은 서버 계정에서 돌아 그대로 쓸 수 있다.

## 폴더

```
donghunyu/
├── README.md     자료 안내 (문서 목록, 브랜치 설명, GitHub 밖의 작업 폴더)
├── gpt2/         GPT-2 코드와 문서 (ci/ 에 CI 스크립트)
│   ├── REPORT.md    전체 정리: 결과, 사양, 왜 small 인가, 변형 규칙 R1~R9, 단계별 수치, 남은 문제
│   ├── ACTIONS.md   GitHub Actions 설명 (workflow, 러너, 문장 폼, 주의할 것)
│   └── README.md    파일 설명과 사용법
└── resnet/       ResNet 보드 CI
    ├── README.md    운영·고장 복구 (CMA, SD 카드, 오프라인 fsck)
    ├── CI.md        CI 한눈에 보기
    ├── docs/        보드 CI 결과서 (PDF, Word)
    ├── scripts/, ci/   번들 생성·보드 실행 스크립트, 컴파일러 패치, CI 스크립트 (18·50 공통)
    ├── 단일코어/18, 단일코어/50      모델 설정
    └── 멀티코어/18, 멀티코어/50      모델 설정 (18: 2·4코어, 50: 3·4코어)

.github/workflows/   접수 카드만 (GitHub 은 이 폴더만 읽는다). 실제 작업은 위 폴더의 ci/ 스크립트
├── resnet-board.yml → donghunyu/resnet/ci/board-test.sh   ResNet 보드 시험
├── gpt2-board.yml   → donghunyu/gpt2/ci/board.sh          GPT-2 보드 설치·정확도 시험·데모
├── gpt2-chat.yml    → donghunyu/gpt2/ci/chat.sh           GPT-2 문장 이어 쓰기 입력 폼
└── build.yml          원래 NEST-C 것 그대로 (이 포크에서는 꺼 둠)
```

**먼저 볼 문서:** [GPT-2 전체 정리](donghunyu/gpt2/REPORT.md) · [보드 CI 결과서](donghunyu/resnet/docs/zcu102-ci-report.pdf) · [GitHub Actions 설명](donghunyu/gpt2/ACTIONS.md)

## 환경

| 장비 | 내용 |
|---|---|
| ZCU102 보드 | Ubuntu 18.04 (aarch64). 부팅 때 ETRI 4코어 EVTA 비트스트림을 올린다. CMA 256 MB |
| 연구실 AIP 서버 | 러너 `sota-aip-fork`. 도커(NEST-C SDK 이미지)에서 컴파일한다 |
| 컴파일러 | 이 저장소 커밋을 서버에서 증분 빌드 (`model-compiler`, `image-classifier`) |

---

# 원래 NEST-C README

<!---![NEST-C Logo](docs/nestc/logo_nestc.png)-->
<img src="./docs/nestc/logo_nestc.png" width="300">

## Partners

Contributions to NEST-C are welcomed and encouraged! We are proud to collaborate with the following companies on our open-source project:
| [<img src="https://mis-prod-koce-skhynixhomepage-cdn-01-ep.azureedge.net/img/content/img_ci01.png" height="80">](https://www.skhynix.com/) | [<img src="https://static.wixstatic.com/media/fcd3ed_8d00a2b4d2a544cbbbe4c260c105a0a6~mv2.png/v1/fill/w_322,h_80,al_c,q_85,usm_0.66_1.00_0.01,enc_auto/openEdges_logo_basic2.png" height="60">](https://www.openedges.com/) | [<img src="https://neowine.com/theme/a03/img/logo.gif" height="60">](https://neowine.com/) |
|---|---|---|
| [<img src="https://www.nextchip.com/images/common/footer_logo.png" height="60">](https://www.nextchip.com/) | [<img src="https://aimfuture.ai/wp-content/uploads/aimlogo_dark.svg" height="30">](https://aimfuture.ai/) | [<img src="https://surromind.ai/images/common/logoGrayFooter.png" height="30">](https://surromind.ai/) |

We appreciate their support and contributions to our project. Click on the logos to learn more about each partner and their involvement with our project.

## Contacts

### PI

- yongin.kwon@etri.re.kr

### Developers

- msyu@etri.re.kr
- yongin.kwon@etri.re.kr
- leejaymin@etri.re.kr
- jeman@etri.re.kr

## Overview

[![Video Label](https://img.youtube.com/vi/lxHYEtAfhrs/0.jpg)](https://youtu.be/lxHYEtAfhrs?t=0s)
[![ETRI Conference 2024, AI 컴파일러로 실용화에 한발짝 더 다가선 AI 반도체](https://img.youtube.com/vi/hQmy7vJVNEE/0.jpg)](https://www.youtube.com/watch?v=hQmy7vJVNEE&t=22724)

The NEST Compiler (NEST-C) is an open source project led by ETRI, which is based on [GLOW project] (https://github.com/pytorch/glow).

Glow is a machine learning compiler and execution engine for hardware
accelerators. It is designed to be used as a backend for high-level machine
learning frameworks. The compiler is designed to allow state of the art
compiler optimizations and code generation of neural network graphs.

The objective of NEST-C is to generate optimized code for various kinds of Neural-network Processing Uints (NPUs). Therefore, NEST-C provides automatic tuning functionalities and tools for each optimization step.

<center><b>Optimization modules and tools of NEST-Compiler</b>

<img src="docs/nestc/nestc_overview-1.png" width="800"></center>

<center><b> Input/output examples of NEST-C modules </b>

<img src="docs/nestc/nestc_overview-2.png" width="800"></center>

## Features

- NPU HW backend supporting EVTA series
- Automatic backend parameter tuning (under development)
- Profile-based dyanamic quantization for supporting various NPU backends
- C/C++ code generation for embedded HWs supporting gcc/llvm compilers
- Profile-based graph partitioning

## Documentation

- [Installation](docs/nestc/install.md)
- [Docker Setting](docs/nestc/DockerSetting.md)
- [Testing and Running](docs/nestc/testing.md)
- [EVTA](docs/nestc/evta.md)
- [Quantization](docs/nestc/quantization.md)
- [Profile-based Graph Partitioning](docs/nestc/NestPartitioner-kor.md)
- [C/C++ code generator](docs/nestc/KCC2020-ccodegen-publish.pdf)

## Research Papers

- [PartitionTuner: An operator scheduler for deep-learning compilers supporting multiple heterogeneous processing units](https://onlinelibrary.wiley.com/doi/full/10.4218/etrij.2021-0446)
  - ETRI Journal Vol. 45 No. 2 (JCR21 IF: 1.622) ISSN: 1225-6463, doi: https://doi.org/10.4218/etrij.2021-0446, Apr 2023.
- [Quantune: Post-training quantization of convolutional neural networks using extreme gradient boosting for fast deployment](https://www.sciencedirect.com/science/article/pii/S0167739X22000498?via%3Dihub)
  - Future Generation Computer Systems Vol. 132, 2022, pp. 124-135, July 01, 2022 (JCR21 IF: 7.307, Top 9.09%), Jul 2022
- [범용 AI 컴파일러의 비공개 NPU 코드생성을 위한 공통 인터페이스 설계 및 검증](https://paper.cricit.kr/user/listview/ieie2018/doc_rdoc.asp?catvalue=3&returnVal=RD_R&organCode=ieie&organCode2=ieie01&yearmonth=202310&page=1&dn=424671&step=&usernum=0&seid=)
  - 전자공학회논문지, v.60 no.10, pp.29-31, 2023.10.25, 우수등재지

## Demo

![Nestc-demo](docs/nestc/nestc_demo.gif)

## License

NEST-C is licensed under the [Apache 2.0 License](LICENSE).
