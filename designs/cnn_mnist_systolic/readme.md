# cnn_mnist_systolic

`designs/cnn_mnist`(원본 CNN)의 **conv1, conv2, FC 세 레이어를 systolic array 하나로** 계산하는 버전입니다.
이 폴더 안에 필요한 파일이 모두 복사되어 있어서, 원본 폴더와 파일을 공유하지 않습니다.

## 구조

```text
cnnAccel
 ├── convLayer  conv1 ─┐
 ├── convLayer  conv2 ─┼─ 지금 실행 중인(busy) 레이어만 연결 ─▶ systolicArray sharedArray (9 x 8)
 └── fcLayer    FC    ─┘
```

- 배열은 `cnnAccel` 안에 **하나만** 있습니다 (`sharedArray`).
- 이름: `cnnTop`(보드 top) → `cnnAccel`(가속기) → `convLayer`·`fcLayer`(레이어 제어) → `systolicArray`(`pe` 9×8개).
  `convWindow`는 conv 입력 3×3 윈도우를 만드는 블록입니다.
- 세 레이어는 원래처럼 conv1 → conv2 → FC 순서로 하나씩 실행되므로, 배열을 차례로 빌려 씁니다.
- 배열 입력은 9비트 signed로 통일했습니다. conv1(signed)은 부호 확장, conv2·FC(unsigned)는 0 확장해서 넣습니다.

| 레이어 | 배열 row 9개 | 배열 column | 한 번에 넣는 것 |
|---|---|---|---|
| conv1 | 3×3 kernel 위치 | 출력 채널 8개 | 출력 픽셀 하나의 3×3 윈도우 (매 클록) |
| conv2 | 3×3 kernel 위치 | 출력 채널 8개 | 입력 채널 하나씩 8번 나눠서 누적 |
| FC | 입력 9개 | 출력 5개 (column 3개는 0) | 입력 9개 묶음 (9클록마다) |

## 원본과 무엇이 다른가

| 파일 | 설명 (원본 `designs/cnn_mnist`와 비교) |
|---|---|
| `rtl/cnnAccel.sv` | 가속기. 원본 `mnistBRAMTOP.sv`에서 conv1·conv2·FC 블록을 바꾸고, 공유 배열과 연결 선택 로직을 추가 |
| `rtl/cnnTop.sv` | 보드 top. 원본 `topTOP.sv`와 같고 `cnnAccel`을 사용 |
| `rtl/systolicArray.sv` | **새 파일.** 9×8 PE 배열 (가중치 고정, 입력은 오른쪽, 부분합은 아래로) |
| `rtl/convWindow.sv` | **새 파일.** feature map을 한 번 훑으며 3×3 윈도우를 매 클록 생성 |
| `rtl/convLayer.sv` | **새 파일.** conv 레이어 제어 (가중치 로드 → 윈도우 스트리밍 → 누산 → requant/mask/maxPool) |
| `rtl/fcLayer.sv` | **새 파일.** FC 레이어 제어 (입력 9개 묶음 + 가중치를 배열이 도는 중에 미리 교체) |
| 나머지 `rtl/*.sv` | 원본을 그대로 복사 (`maxPool`, `paramMEM`, `fcInputReader`, `functions`, …) |
| `testbench/reference/` | 원본 `convCore`, `convInputReader`, `fcCore`. **합성에는 쓰지 않고** 비교 테스트의 기준으로만 사용 |
| `rtl/rng/` | `ip/rng/rtl`을 그대로 복사 |
| `constraints/constraints.xdc` | 원본과 같음 |
| `sim/` | 시뮬레이션 전용 모델 (`xpm_memory_spram_sim.sv`, `LUT6_sim.v`). 합성에는 넣지 않음 |

## 사이클 (추론 1회, Verilator)

| | 원본 | 이 버전 |
|---|---|---|
| conv1 | 10,983 | 884 |
| conv2 | 30,197 | 4,189 |
| FC | 1,586 | 1,634 |
| 전체 | 42,775 | 6,716 |

## 테스트

```bash
testbench/convLayer/run.sh   # convLayer vs 원본 convCore, 비트 단위 비교 (conv1, conv2, 기타 형태)
testbench/fcLayer/run.sh     # fcLayer vs 원본 fcCore, 비트 단위 비교
testbench/cnnAccel/run.sh     # 원본 mnistBRAMTOP vs cnnAccel 전체 추론 (결정적 + MC)
```

`cnnAccel` 테스트만 비교 기준으로 `designs/cnn_mnist/rtl/mnistBRAMTOP.sv`를 함께 읽습니다.

## Vivado

```tcl
source <repo>/scripts/vivadoAddSources.tcl
addSources designs/cnn_mnist_systolic/files.f
```

top 모듈은 `cnnTop`입니다. `dropChannelMask`가 쓰는 `rngSource` 모듈은 아직 저장소에 없습니다.
