# cnn_mnist_systolic

`designs/cnn_mnist`(원본 CNN)의 conv1, conv2를 **systolic array**로 계산하는 버전입니다.
이 폴더 안에 필요한 파일이 모두 복사되어 있어서, 원본 폴더와 파일을 공유하지 않습니다.

## 원본과 무엇이 다른가

| 파일 | 원본(`designs/cnn_mnist`)과 비교 |
|---|---|
| `rtl/mnistBRAMTOPSA.sv` | 원본 `mnistBRAMTOP.sv`에서 **conv1, conv2 블록만** 바꿈: `convInputReader` + `convCore` → `convCoreSA`. 모듈 이름은 `mnistBRAMTOPSA` |
| `rtl/topTOPSA.sv` | 원본 `topTOP.sv`와 같고, `mnistBRAMTOPSA`를 사용. 모듈 이름은 `topTOPSA` |
| `rtl/convCoreSA.sv` | **새 파일.** conv 한 레이어 (가중치 로드 → 스트리밍 → 누산 → requant/mask/maxPool) |
| `rtl/systolicArray.sv` | **새 파일.** 9×8 PE 배열 (row = 3×3 kernel 위치, column = 출력 채널) |
| `rtl/windowGenerator.sv` | **새 파일.** feature map을 한 번 훑으며 3×3 윈도우를 매 클록 하나씩 생성 |
| 나머지 `rtl/*.sv` | 원본 파일을 그대로 복사 (`convCore`, `maxPool`, `fcCore`, `paramMEM`, …) |
| `rtl/rng/` | `ip/rng/rtl`을 그대로 복사 |
| `constraints/constraints.xdc` | 원본과 같음 (top 포트 이름이 같음) |
| `sim/` | 시뮬레이션 전용 모델 복사 (`xpm_memory_spram_sim.sv`, `LUT6_sim.v`). Vivado 합성에는 넣지 않음 |

## 테스트

```bash
testbench/convCoreSA/run.sh   # convCoreSA와 원본 convCore를 비트 단위로 비교 (conv1, conv2, 기타 형태)
testbench/mnistSA/run.sh      # 원본 mnistBRAMTOP과 mnistBRAMTOPSA 전체 추론 비교 (결정적 + MC)
```

`mnistSA` 테스트만 비교 기준으로 `designs/cnn_mnist/rtl/mnistBRAMTOP.sv`를 함께 읽습니다.

## Vivado

```tcl
source <repo>/scripts/vivadoAddSources.tcl
addSources designs/cnn_mnist_systolic/files.f
```

top 모듈은 `topTOPSA`입니다. `dropChannelMask`가 쓰는 `rngSource` 모듈은 아직 저장소에 없습니다.
