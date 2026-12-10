# udonghun fork 자료 안내

이 포크는 NEST-C 를 ZCU102 보드(VTA/EVTA)에서 시험하는 개인 작업 공간이다.
아래 표에서 찾고, 원래 NEST-C 설명은 이 안내 아래에 그대로 있다.

## 바로 쓰기

| 하고 싶은 것 | 어디서 |
|---|---|
| **GPT-2 로 문장 이어 쓰기** (보드 VTA) | [Actions → gpt2-chat → Run workflow](https://github.com/udonghun/nest-compiler/actions/workflows/gpt2-chat.yml). 결과는 실행 페이지 Summary 에 나온다 |
| GPT-2 를 보드에 다시 설치·시험 | [Actions → gpt2-board → Run workflow](https://github.com/udonghun/nest-compiler/actions/workflows/gpt2-board.yml) (브랜치 `nest-gpt2` 선택) |
| 실행 기록 보기 | [Actions](https://github.com/udonghun/nest-compiler/actions) |

## 문서

| 주제 | 문서 | 위치 |
|---|---|---|
| **GPT-2 전체 정리** (결과, 사양, 왜 small 인가, 변형 규칙, 단계별 수치, 남은 문제) | [REPORT.md](https://github.com/udonghun/nest-compiler/blob/nest-gpt2/zcu102/gpt2/REPORT.md) | `nest-gpt2` 브랜치 |
| GPT-2 파일 설명·사용법 | [README.md](https://github.com/udonghun/nest-compiler/blob/nest-gpt2/zcu102/gpt2/README.md) | `nest-gpt2` 브랜치 |
| **GitHub Actions 설명** (workflow, 러너, 문장 폼, 주의할 것) | [ACTIONS.md](https://github.com/udonghun/nest-compiler/blob/nest-gpt2/zcu102/gpt2/ACTIONS.md) | `nest-gpt2` 브랜치 |
| **보드 CI 결과서** (PDF) | [docs/zcu102-ci-report.pdf](docs/zcu102-ci-report.pdf) · [Word](docs/zcu102-ci-report.docx) | `main` |
| 보드 CI 한눈에 보기 | [zcu102/CI.md](zcu102/CI.md) | `main` |
| 보드 시험 운영·고장 복구 (CMA, SD 카드, 오프라인 fsck) | [zcu102/README.md](zcu102/README.md) | `main` |

## 브랜치

| 브랜치 | 내용 | 상태 |
|---|---|---|
| `main` | 원래 NEST-C + 보드 시험(`zcu102/`, `build.yml` test-board) + CI 문서 + 문장 폼 | 기본 |
| **`nest-gpt2`** | GPT-2 on ZCU102 VTA (코드 `zcu102/gpt2/`, `gpt2-board.yml`) | **GPT-2 작업은 여기** |
| `docs/ci-overview` | CI 문서 작업 브랜치 | `main` 에 합침 |
| `gpt2-vta` | GPT-2 첫 실험 브랜치 | `nest-gpt2` 로 대체됨 |
| `pr6-board-test` | SOTA-PNU PR #6(닫음)의 마지막 상태 보관 | 보관용 |
| `ci/board-test` | 보드 시험 초기 버전 (11/06) | 옛것 |
| `ci/github-actions`, `vtalib-mirror` | GitLab CI → GitHub Actions 이전 (10/29) | 옛것 |
| `feature/add-repvgg`, `feature/repvgg-imagenet-accuracy`, `feature/add-ssd300` | 모델 추가 작업 (10/29~30) | 옛것 |
| `mnist_square_2_test_250129` | 2025-02 시험 | 옛것 |

휴대폰 GitHub 앱에서 다른 브랜치의 파일을 직접 볼 때는 저장소 화면의 **"분기 변경"** 에서 브랜치를 고른다. 위 표의 링크는 브랜치를 바꾸지 않아도 바로 열린다.

---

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
