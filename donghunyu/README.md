# donghunyu: 동훈이 만든 자료

NEST-C 를 ZCU102 보드(VTA/EVTA)에서 시험하며 만든 것을 이 폴더에 모았다.
NEST-C 원래 코드는 건드리지 않았다. 이 폴더 밖에 있는 것은 GitHub 규칙상 위치가 정해진 workflow "접수 카드" 3개뿐이고, 카드는 이 폴더의 `ci/` 스크립트를 부르기만 한다.

```
donghunyu/
├── README.md        이 안내
├── gpt2/            GPT-2 small on ZCU102 VTA (코드, 정리 문서, Actions 설명, ci/ 에 CI 스크립트)
└── resnet/          ResNet 보드 시험 CI
    ├── README.md    운영·고장 복구 (CMA, SD 카드, 오프라인 fsck)
    ├── CI.md        CI 한눈에 보기
    ├── docs/        보드 CI 결과서 (PDF, Word)
    ├── scripts/     번들 생성, 보드 빌드·실행 (18·50 공통)
    ├── ci/          board-test.sh(CI 스크립트), 컴파일러 패치, 층별 덤프 도구 (18·50 공통)
    ├── 단일코어/
    │   ├── 18/      resnet18.conf
    │   └── 50/      resnet50.conf
    └── 멀티코어/
        ├── 18/      resnet18-2core.conf, resnet18-4core.conf
        └── 50/      resnet50-3core.conf, resnet50-4core.conf

.github/workflows/  (저장소 최상위, 옮길 수 없음. 접수 카드만)
├── resnet-board.yml → resnet/ci/board-test.sh   ResNet 보드 시험
├── gpt2-board.yml   → gpt2/ci/board.sh          GPT-2 보드 설치·정확도 시험·데모
├── gpt2-chat.yml    → gpt2/ci/chat.sh           GPT-2 문장 이어 쓰기 입력 폼
└── build.yml          원래 NEST-C 것 그대로 (이 포크에서는 꺼 둠)
```

## 바로 쓰기

| 하고 싶은 것 | 어디서 |
|---|---|
| **GPT-2 로 문장 이어 쓰기** (보드 VTA) | [Actions → gpt2-chat → Run workflow](https://github.com/udonghun/nest-compiler/actions/workflows/gpt2-chat.yml). 결과는 실행 페이지 Summary 에 나온다 |
| GPT-2 를 보드에 다시 설치·시험 | [Actions → gpt2-board → Run workflow](https://github.com/udonghun/nest-compiler/actions/workflows/gpt2-board.yml) |
| ResNet 보드 시험 | [Actions → resnet-board](https://github.com/udonghun/nest-compiler/actions/workflows/resnet-board.yml) (코드 푸시 때 자동, 버튼으로도) |
| 실행 기록 보기 | [Actions](https://github.com/udonghun/nest-compiler/actions) |

## 문서

| 주제 | 문서 |
|---|---|
| **GPT-2 전체 정리** (결과, 사양, 왜 small 인가, 변형 규칙, 단계별 수치, 남은 문제) | [gpt2/REPORT.md](gpt2/REPORT.md) |
| GPT-2 파일 설명·사용법 | [gpt2/README.md](gpt2/README.md) |
| **GitHub Actions 설명** (workflow, 러너, 문장 폼, 주의할 것) | [gpt2/ACTIONS.md](gpt2/ACTIONS.md) |
| **보드 CI 결과서** (ResNet) | [resnet/docs/zcu102-ci-report.pdf](resnet/docs/zcu102-ci-report.pdf) · [Word](resnet/docs/zcu102-ci-report.docx) |
| 보드 CI 한눈에 보기 | [resnet/CI.md](resnet/CI.md) |
| 보드 시험 운영·고장 복구 (CMA, SD 카드, 오프라인 fsck) | [resnet/README.md](resnet/README.md) |
| ResNet 모델 설정 | [단일코어 18](resnet/단일코어/18/resnet18.conf) · [단일코어 50](resnet/단일코어/50/resnet50.conf) · [멀티코어 18](resnet/멀티코어/18/) · [멀티코어 50](resnet/멀티코어/50/) |

## 브랜치

| 브랜치 | 내용 | 상태 |
|---|---|---|
| `main` | 원래 NEST-C + `donghunyu/` + workflow 카드 3개 | **기본, 여기만 보면 된다** |
| `nest-gpt2`, `gpt2-vta` | GPT-2 작업하던 브랜치 | `main` 의 `donghunyu/gpt2/` 로 합침 |
| `docs/ci-overview` | CI 문서 작업 브랜치 | `main` 에 합침 |
| `pr6-board-test` | SOTA-PNU PR #6(닫음)의 마지막 상태 보관 | 보관용 |
| `ci/board-test`, `ci/github-actions`, `vtalib-mirror` | 보드 시험 초기 버전, GitLab CI → Actions 이전 (10~11월) | 옛것 |
| `feature/add-repvgg`, `feature/repvgg-imagenet-accuracy`, `feature/add-ssd300` | 모델 추가 작업 (10/29~30) | 옛것 |
| `mnist_square_2_test_250129` | 2025-02 시험 | 옛것 |

## GitHub 밖에 있는 것

| 어디 | 내용 |
|---|---|
| 연구실 AIP 서버 `~/gpt2` | GPT-2 작업 폴더와 Python 환경. gpt2-board 가 쓴다 (지우지 않는다) |
| 연구실 AIP 서버 `~/nestc-sota` | 컴파일러 빌드 트리. 보드 CI 가 쓴다 |
| ZCU102 보드 `~/gpt2-vta` | 설치된 GPT-2 모델. 문장 폼이 쓴다 |
| ZCU102 보드 `~/nest-compiler-sota` | 보드 런타임(vtalib) 빌드 트리 |
