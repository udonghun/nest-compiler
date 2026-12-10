# CI 구성 한눈에 보기

2026-12-02 기준. 단계별 자세한 설명과 운영 규칙은 [README.md](README.md) 를 본다.

> **2026-12-11 이후 바뀐 점** (아래 본문은 12/02 기록)
> - 보드 시험은 `build.yml` 의 `test-board` job 에서 떼어 `.github/workflows/resnet-board.yml` 카드 + `ci/board-test.sh` 로 옮겼다. `build.yml` 은 원래 NEST-C 것 그대로이고 이 포크에서는 꺼 두었다.
> - 파일은 `donghunyu/resnet/` 아래로 옮겼다. 모델 설정은 `단일코어/{18,50}`, `멀티코어/{18,50}`.
> - SOTA-PNU PR #6 은 닫았다(병합 안 함). 마지막 상태는 이 포크의 `pr6-board-test` 브랜치에 보관.

최종 결과서: [docs/zcu102-ci-report.pdf](docs/zcu102-ci-report.pdf) (Word 원본 [docx](docs/zcu102-ci-report.docx), 2026-12-11).

## 1. CI 는 두 개, 설정 파일은 하나

두 저장소가 같은 `.github/workflows/build.yml` 을 쓴다. 포크에는 포크 전용 커밋
"Run test-board directly in the fork" 하나가 더 얹혀 있어 도는 조건만 다르다.

| | 공식 SOTA-PNU/nest-compiler | 포크 udonghun/nest-compiler |
|---|---|---|
| 언제 도나 | main 푸시, 이 저장소 브랜치의 PR, 수동 실행 | 아무 브랜치 푸시, PR, 수동 실행 |
| 단위 테스트 `build` (7개) | 돈다 (러너 `compute-nestc`, label `nestc`) | 건너뜀 (러너 없음) |
| 보드 시험 `test-board` | 돈다 (러너 `sota-aip-zcu102`, label `zcu102`) | 돈다 (러너 `sota-aip-fork`, label `zcu102`) |
| 전체 시험 `test-all` | 수동 실행에서 `test_all` 을 켰을 때만 | 돌지 않음 |
| 새 푸시 때 이전 실행 | main 이 아니면 취소 | 취소 안 함 |
| 용도 | 성과가 확인된 것만 올린다 | 실험 |

- 포크에서 온 PR 은 어느 job 도 self-hosted 러너에서 돌지 않는다(남의 코드가 서버에서 돌지 않게).
- 보드 시험에 필요한 스크립트·모델 설정·패치는 전부 이 저장소의 `donghunyu/resnet/` 에 있다.
  예전의 별도 저장소(nestc-zcu102)는 쓰지 않는다.
- **고치는 순서:** 포크에 브랜치를 푸시해 보드 시험을 본다 → 성과가 있으면 그 커밋만
  공식 main 위로 cherry-pick 해 공식 저장소에 브랜치로 올리고 PR 을 연다.
  성과 = 정확도(세 장의 확신도)는 그대로이면서 장당 시간·처리량·CMA 중 하나가 ±2% 밖으로 나아짐.

## 2. job 셋

| job | 러너 | 하는 일 |
|---|---|---|
| `build` | compute-nestc, SDK 도커 `onesai1/nest-compiler-sdk:1.0.0` | GitLab CI 의 build 스테이지. 구성 7개(release, debug, multievta, vtaconv, bnn, without-vta, all)를 빌드하고 단위 테스트. without-vta·all 은 실패해도 통과로 친다 |
| `test-board` | 연구실 서버 sota-AIP | `build` 가 실패하지 않으면 돈다. 아래 4절 |
| `test-all` | compute-nestc | 전체 빌드 + `ninja check`. 수동, 실패해도 통과로 친다 |

## 3. 기계 셋

```
개인 PC ──git push──▶ GitHub ◀── 러너가 먼저 접속해 일을 받아 감(나가는 HTTPS)
                                     │
             연구실 서버 sota-AIP 192.168.1.150 ──SSH 22──▶ ZCU102 보드 192.168.1.40
             (러너 2개, 컴파일, 번들 생성)                  (런타임 빌드, FPGA 추론)
                      └──── USB 시리얼 /dev/ttyUSB0 ─────────────┘ (고장 났을 때 콘솔)
```

| 기계 | 하는 일 | 준비된 것 |
|---|---|---|
| 개인 PC | 코드 수정·푸시. 꺼져 있어도 CI 는 돈다 | — |
| 연구실 서버 (Ubuntu 24.04, 공용) | 러너, 컴파일러 증분 빌드, 번들 생성, 보드에 SSH 로 지시 | `~/actions-runner-nc`, `~/actions-runner-fork`, `~/nestc-sota`, 도커 `leejaymin/nestc-ssh`, `~/.ssh/zcu102_key` |
| ZCU102 보드 (PYNQ 2.4 / Ubuntu 18.04) | vtalib 빌드, 번들 빌드, FPGA 추론 | `~/nest-compiler-sota`(`build_aarch64_multi`), `~/bundles`, CMA 256 MB |

- CI 때문에 열어 둔 포트는 없다. 러너가 GitHub 에 먼저 붙는다.
- GitHub 클라우드 러너는 교내망 안의 보드에 닿지 않으므로 보드 시험은 self-hosted 다.
- 시크릿은 쓰지 않는다. 보드 키는 서버에만 있다.

## 4. test-board 한 번

| 단계 | 어디서 | 하는 일 |
|---|---|---|
| ① checkout | 서버 | `donghunyu/resnet/` 만 받는다 |
| ② 보드 접속 준비 | 서버 | job 전용 ssh 설정, 보드 `CmaFree` 출력 |
| ③ 컴파일러 빌드 | 서버 | `~/nestc-sota` 를 그 커밋으로 → `patch_tiling` → 도커에서 `model-compiler` 증분 빌드(약 2분) |
| ④ 보드 런타임 빌드 | 보드 | 같은 커밋을 받아 보드 패치 3개 → `build_aarch64_multi` 에서 vtalib 빌드 |
| ⑤ 코어 1개 | 서버 → 보드 | 4코어 회로를 올리고 코어 0~3 응답 확인. ResNet-18/50 마다 보정 → int8 양자화 → 번들 → scp → 보드 빌드·추론 |
| ⑥ multi-EVTA | 서버 → 보드 | ResNet-18 4코어, ResNet-50 3코어. 처리량·CMA·커널 oops |
| ⑦ 요약 | GitHub | Actions 요약 표, `logs/` 14일 보관 |

- 판정: 고양이·개·얼룩말 세 장이 `281 / 207 / 340` 이면 통과. 멀티코어는 정답 + oops 0건.
- 보드 작업은 `concurrency: zcu102-board` 로 한 번에 하나씩, 취소하지 않는다.
  VTA 추론 중에 끊기면 CMA 가 새서 보드를 재부팅해야 한다.
- 이 순서 장치는 저장소마다 따로다. **공식과 포크가 동시에 돌면 부딪힌다.** 한쪽이 도는 동안
  다른 쪽에 푸시하지 않는다.

## 5. 기준값과 최근 결과

기준값(공식 `214c04b`, 2026-11-06):

| ResNet-18 | ResNet-50 | R18 4코어 | R50 3코어 | R50 4코어 |
|---|---|---|---|---|
| 91.5 ms (확신도 0.478113) | 418~420 ms | 24.00 img/s | 5.59 img/s | 6.71 img/s |

4코어 회로로 고정한 뒤의 결과. 정답·확신도는 모두 기준값과 같다.

| 실행 | ResNet-18 | ResNet-50 | R18 4코어 | R50 3코어 |
|---|---|---|---|---|
| 공식 PR #6 `56751ce` (2026-11-30) | 91.7 ms | 420~425 ms | 23.93 img/s | 5.37 img/s |
| 포크 `19e6d30`, 보드 복구 뒤 (2026-12-02) | 91.2~92.2 ms | 419~420 ms | 23.44 img/s | 5.59 img/s |

## 6. 지금 상태 (2026-12-02)

- 보드는 부팅 때 `rc.local` 이 4코어 EVTA 회로를 올린다. 2026-12-02 재부팅으로 확인했다
  (코어 0~3 응답, 커널 oops 0건). CI 는 ⑤ 에서 같은 회로를 한 번 더 올린다.
- 2026-11-30~12-02 에 SD 루트 파일시스템이 다시 깨졌다(11/11 에 이어 두 번째). 11/30 에
  쓴 파일들이 카드에 엉뚱한 내용으로 남았고, 두 파일이 같은 블록을 쓰는 겹침이 생겼다.
  U-Boot 에서 루트를 올리지 않은 채 `e2fsck` 로 고쳤고, 보드의 `nest-compiler-sota` 는
  서버 `~/nestc-sota` 를 복사해 새로 만들었다(옛것은 보드 `/home/xilinx/git-bad-20261130/`).
  복구 뒤 포크 CI 가 통과했다(위 표). 운영에서 지킬 것은 [README.md](README.md) 5절.
- `build_aarch64`(단일 회로용)는 설정 파일(CMakeCache)만 있고 빌드하지 않았다. CI 는 쓰지 않는다.
- 공식 PR #6(보드 시험 추가)은 CI 를 통과했고 병합을 기다린다.
