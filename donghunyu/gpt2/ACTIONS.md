# GitHub Actions 설명 (이 저장소 기준)

GitHub Actions 는 **"GitHub 에 무슨 일이 생기면, 정해 둔 컴퓨터가 정해 둔 명령을 자동으로 실행해 주는 기능"** 이다.

## 1. 기본 개념 네 가지

| 용어 | 뜻 | 이 저장소에서 |
|---|---|---|
| **workflow** | "언제, 어디서, 무엇을" 적은 설명서. `.github/workflows/*.yml` 파일 하나가 workflow 하나 | `gpt2-chat.yml`, `gpt2-board.yml`, `resnet-board.yml` |
| **트리거** (`on:`) | 언제 실행할지 | 푸시할 때, PR 열 때, **버튼 눌렀을 때**(`workflow_dispatch`) |
| **러너** (runner) | 실제로 명령을 실행하는 컴퓨터 | 연구실 **AIP 서버**에 설치한 러너 `sota-aip-fork` (label `zcu102`) |
| **step** | 실행할 명령 하나하나 | "보드 접속" → "모델 실행" → "결과 기록" |

## 2. 문장 폼(gpt2-chat)을 누르면 일어나는 일

```
① 휴대폰/웹에서 Actions → gpt2-chat → "Run workflow" 클릭 (문장 입력)
        ↓
② GitHub 이 "gpt2-chat 할 일이 생겼다"고 대기열에 올린다
        ↓
③ AIP 서버의 러너가 GitHub 에 "할 일 있어?" 하고 물어보다가 가져간다
        ↓
④ AIP 서버가 SSH 로 ZCU102 보드에 접속해 문장을 보낸다
        ↓
⑤ 보드가 VTA 로 GPT-2 를 실행해 이어 쓴 문장을 돌려준다
        ↓
⑥ AIP 서버가 결과를 GitHub 에 올린다 → 실행 페이지 Summary 에 표시
```

핵심은 **③** 이다.
- GitHub 이 보드에 직접 접속하는 것이 아니다.
- **연구실 서버가 GitHub 에 먼저 물어보고 일을 가져온다.**
- 그래서 보드가 교내망 안에 있어도, 외부 포트를 열지 않아도 동작한다.

## 3. 이 저장소(udonghun fork)의 workflow

| workflow | 언제 도나 | 하는 일 | 걸리는 시간 |
|---|---|---|---|
| **resnet-board** (`resnet-board.yml`) | 브랜치에 푸시할 때 (GPT-2·문서만 바뀌면 안 돎), 또는 수동 | ResNet-18/50 보드 시험 (`donghunyu/resnet/ci/board-test.sh`) | 약 40분 |
| **gpt2-board** (`gpt2-board.yml`) | `main` 의 `donghunyu/gpt2/` 코드가 바뀔 때, 또는 수동 | GPT-2 컴파일 → 보드에 설치(`~/gpt2-vta`) → 정확도 120창 → 데모 (`donghunyu/gpt2/ci/board.sh`) | 약 8분 |
| **gpt2-chat** (`gpt2-chat.yml`) | **버튼을 누를 때만** | 이미 설치된 GPT-2 로 문장 이어 쓰기 (`donghunyu/gpt2/ci/chat.sh`) | 30초 + 토큰당 small 0.26초, medium 1.0초 |
| build (`build.yml`) | 꺼 둠 | 원래 NEST-C 의 단위 테스트. SOTA-PNU 빌드 서버 전용이라 이 포크에서는 Actions 설정에서 껐다 | - |

- **gpt2-board 가 모델을 보드에 만들어 두고**, gpt2-chat 은 그것을 꺼내 쓰기만 한다.
- **모델 고르기:** 두 workflow 모두 Run workflow 화면에 `model` 칸이 있다. `gpt2`(small, 기본) 또는 `gpt2-medium`.
  medium 은 보드 `~/gpt2-medium-vta` 에 따로 설치되며 gpt2-board 약 19분, gpt2-chat 토큰당 약 1.0초다(KV 캐시). 푸시로 도는 실행은 항상 small 이다.
- `donghunyu/gpt2/` 나 문서(.md)만 바뀐 푸시에는 ResNet 시험이 돌지 않는다(`resnet-board.yml` 의 `paths-ignore`).
- "Run workflow" 버튼은 **기본 브랜치(`main`)에 있는 workflow** 에만 생긴다. 세 workflow 모두 `main` 에 있다.

**workflow 는 "접수 카드"만 둔다.** GitHub 은 `.github/workflows/` 의 파일만 workflow 로 읽는다. 그래서 그 파일에는 언제·어디서 돌지와 단계 순서만 적고, 실제 작업은 각 폴더의 `ci/` 스크립트가 한다.

| 카드 (`.github/workflows/`) | 실제 작업 | 하는 일 |
|---|---|---|
| `resnet-board.yml` | `donghunyu/resnet/ci/board-test.sh` | ResNet 보드 시험 |
| `gpt2-board.yml` | `donghunyu/gpt2/ci/board.sh` | GPT-2 보드 설치·시험 |
| `gpt2-chat.yml` | `donghunyu/gpt2/ci/chat.sh` | GPT-2 문장 이어 쓰기 폼 |
| `build.yml` | (원래 NEST-C 것, 고치지 않음) | SOTA-PNU 빌드 서버용 단위 테스트. 이 포크에는 그 러너가 없어 Actions 설정에서 꺼 두었다 |

## 4. 화면에서 보는 법

- **Actions 탭**: 저장소 위쪽 메뉴, 휴대폰 앱에서는 저장소 화면의 **"작업"**. 지금까지의 실행 목록이 나온다.
- **실행 상태 아이콘**

  | 아이콘 | 뜻 |
  |---|---|
  | 🟡 노란 원 | 실행 중이거나 대기 중 |
  | ✅ 초록 체크 | 성공 |
  | ❌ 빨간 X | 실패 |
  | ⚪ 회색 | 취소되었거나 건너뜀 |

- **실행 하나를 누르면**
  - **Summary**: 결과 요약. GPT-2 문장도 여기에 나온다.
  - **job 이름 클릭**: 단계별 로그. 어디서 실패했는지 볼 때 쓴다.

## 5. 문장 폼 입력값

| 입력 | 뜻 |
|---|---|
| 이어 쓸 영어 문장 | GPT-2 small 은 영어로만 학습했다 |
| 토큰 수 | 1~200. 토큰당 small 약 0.26초, medium 약 1.0초 |
| 방식 | 샘플링(top-k 40, 매번 다양하게) 또는 greedy(가장 그럴듯한 것만, 항상 같은 결과) |
| 온도 | 0.1~2.0. 높을수록 자유롭게 쓴다 (샘플링일 때만) |
| 시드 | 바꾸면 다른 문장이 나온다 (샘플링일 때만) |

- KV 캐시로 **최대 1024토큰**을 본다(예전에는 최근 32토큰).
- 길게 생성할수록 앞 내용을 잊고 같은 말을 반복하기 쉽다.
- 입력 문장 + 생성 토큰이 1024를 넘으면 입력 앞부분을 버린다. 입력은 한 토큰씩 넣으므로 긴 문장은 그만큼 오래 걸린다.

## 6. 알아 둘 것

- **보드는 한 대라 줄을 선다.** 보드를 쓰는 workflow 는 모두 `zcu102-board` 라는 같은 줄에 서서 하나씩 돈다. 버튼을 눌렀는데 노란 원으로 오래 있으면 앞의 작업을 기다리는 중이다.
- **보드 실행 중에는 취소하지 않는다.** "보드 실행 (VTA)" 이나 "문장 이어 쓰기 (보드 VTA)" 단계에서 Cancel 을 누르면 보드 메모리(CMA)가 반납되지 않아 재부팅해야 한다. 서버 단계(준비, 컴파일)에서는 취소해도 된다.
- **러너가 꺼져 있으면 돌지 않는다.** AIP 서버가 꺼지거나 러너가 멈추면 계속 대기만 한다. Settings → Actions → Runners 에서 Idle(대기) / Active(실행 중) / Offline(꺼짐) 을 볼 수 있다.
- **커밋 메시지에 `[skip ci]` 를 넣으면** 푸시해도 workflow 가 돌지 않는다. 문서만 고칠 때 쓴다.
- **보드에 모델이 없으면** gpt2-chat 이 "먼저 gpt2-board 를 한 번 돌리세요" 라고 알려 준다. Actions → gpt2-board → Run workflow 로 다시 만든다.
