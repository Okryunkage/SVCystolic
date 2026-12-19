# cnn_mnist_systolic

`designs/cnn_mnist`(원본 CNN)의 **conv1, conv2, FC 세 레이어를 엔진 하나(`cialEEngine`)로** 계산하는 버전입니다.
이 폴더 안에 필요한 파일이 모두 복사되어 있어서, 원본 폴더와 파일을 공유하지 않습니다.

## 구조

```text
cnnTop (보드 top)
└─ cnnAccel (가속기)
   ├─ convLayer  conv1 ─┐
   ├─ convLayer  conv2 ─┼─ 지금 실행 중인(busy) 레이어만 연결 ─▶ cialEEngine (9 x 9)
   └─ fcLayer    FC    ─┘
```

세 레이어는 원래처럼 conv1 → conv2 → FC 순서로 하나씩 실행되므로, 엔진 하나를 차례로 빌려 씁니다.

## cialEEngine

`ip/systolic`의 제안 구조로 만든 weight-stationary systolic array입니다.

| 요소 | 내용 | 출처 |
|---|---|---|
| PE 곱셈 | radix-4 Booth 인코더 → 부분곱 → Dadda 트리, 곱을 **두 벡터**로 출력 (최종 덧셈 없음) | `rtlREV/elem` `booth_encoder`, `ppgen`, `dadda8` |
| 부분합 | **carry-save 두 벡터**로 아래로 전달, PE 안에서는 `csa`만 사용 | `rtlREV/pe/CPA_FSA.v` |
| 최종 덧셈 | column 맨 아래에만 `bka` 하나 (9개) | `rtlREV/elem/bka.v` |
| 데이터 흐름 | **수정된 DiP 경로**: 입력이 부분합과 함께 아래로 흐르며 row마다 `N/2+1 = 5`칸 회전 (DiP는 1칸) | `proposed.v` |

- 입력과 부분합이 같은 속도로 내려가서, 픽셀 하나는 한 클록에 한 row에만 있습니다. 그래서 **입력 skew와 출력 deskew 레지스터가 없습니다.** 입력에서 출력까지 10클록입니다.
- PE(r, c)는 tap `(c + 5r) mod 9`를 만나므로, 그 가중치가 **대각선으로** 놓입니다. 5와 9가 서로소라서 각 column이 tap 9개를 빠짐없이 만납니다.
- 모든 입력 배선은 4칸 또는 5칸입니다 (DiP: 1칸 8개 + 8칸 되돌림 1개).
- **unsigned 입력** (conv2, FC의 0~255): 곱셈기가 signed 8×8이므로 입력 최상위 비트를 뒤집어 x-128로 넣고, PE가 `w×128`을 carry-save 벡터 하나로 더해 보정합니다. 곱셈기는 원래 코드 그대로입니다.
- **가중치 bank 2개**: PE마다 가중치 레지스터가 2개이고, 픽셀마다 쓸 bank(와 signed/unsigned 모드)가 픽셀과 함께 내려갑니다. FC는 묶음마다 bank를 번갈아 써서, 한 묶음이 계산되는 동안 다음 묶음의 가중치를 채웁니다.
- 곱셈기(`booth_encoder`+`ppgen`+`dadda8`)는 65,536가지 모든 입력에서 `signed(result0)+signed(result1)`이 정확한 곱이라, 두 벡터를 그대로 carry-save로 누적할 수 있습니다.

| 레이어 | 엔진 row 9개 | 엔진 column | 한 번에 넣는 것 |
|---|---|---|---|
| conv1 | 3×3 kernel tap | 출력 채널 8개 (column 8은 0) | 출력 픽셀 하나의 3×3 윈도우 (매 클록) |
| conv2 | 3×3 kernel tap | 출력 채널 8개 | 입력 채널 하나씩 8번 나눠서 누적 |
| FC | 입력 9개 | 출력 5개 (나머지 0) | 입력 9개 묶음 (9클록마다) |

## 파일

| 파일 | 설명 (원본 `designs/cnn_mnist`와 비교) |
|---|---|
| `rtl/cnnTop.sv` | 보드 top. 원본 `topTOP.sv`와 같고 `cnnAccel`을 사용 |
| `rtl/cnnAccel.sv` | 가속기. 원본 `mnistBRAMTOP.sv`에서 conv1·conv2·FC 블록을 바꾸고, 공유 엔진과 연결 선택 로직을 추가 |
| `rtl/cialEEngine.sv` | **새 파일.** `cialPE`(제안 PE)와 9×9 엔진 |
| `rtl/cial/` | 제안 구조의 연산 블록. `ip/systolic/rtlREV/elem`에서 그대로 복사 (`multiplier.v`, `tree.v`, `adder.v`, `bka.v`) |
| `rtl/convWindow.sv` | **새 파일.** feature map을 한 번 훑으며 3×3 윈도우를 매 클록 생성 |
| `rtl/convLayer.sv` | **새 파일.** conv 레이어 제어 (가중치 로드 → 윈도우 스트리밍 → 누산 → requant/mask/maxPool) |
| `rtl/fcLayer.sv` | **새 파일.** FC 레이어 제어 (입력 9개 묶음, 가중치 bank를 번갈아 채움) |
| 나머지 `rtl/*.sv` | 원본을 그대로 복사 (`maxPool`, `paramMEM`, `fcInputReader`, `functions`, …) |
| `rtl/rng/` | `ip/rng/rtl`을 그대로 복사. `rngSource.sv`만 새 파일 (RO 13개 → 2단 동기화 → XOR, `dropChannelMask`의 난수원) |
| `data/mcdc_int8_fixed/` | 학습된 파라미터 `.mem` 6개 (`tools/exportParams.py`로 생성) |
| `tools/` | `exportParams.py` (.pt → .mem, PyTorch 불필요), `golden.py` (하드웨어와 비트 단위로 같은 정수 모델), `host.py` (PC에서 보드 테스트) |
| `fpga/` | `build.tcl` (bitstream 생성), `program.tcl` (보드에 쓰기). 결과는 `fpga/build/` |
| `testbench/reference/` | 원본 `convCore`, `convInputReader`, `fcCore`. **합성에는 쓰지 않고** 비교 테스트의 기준으로만 사용 |
| `constraints/constraints.xdc` | 원본과 같음 |
| `sim/` | 시뮬레이션 전용 모델 (`xpm_memory_spram_sim.sv`, `LUT6_sim.v`). 합성에는 넣지 않음 |

## 사이클 (추론 1회, Verilator)

| | 원본 | 이 버전 |
|---|---|---|
| conv1 | 10,983 | 878 |
| conv2 | 30,197 | 4,093 |
| FC | 1,586 | 1,622 |
| 전체 | 42,775 | 6,602 |

## 테스트

```bash
testbench/cialEEngine/run.sh  # PE 전수 검사 (가중치 256 × 입력 256 × signed/unsigned) + 엔진 무작위 2,000픽셀 (bank·모드 섞어서)
testbench/convLayer/run.sh    # convLayer vs 원본 convCore, 비트 단위 비교 (conv1, conv2, 기타 형태)
testbench/fcLayer/run.sh      # fcLayer vs 원본 fcCore, 비트 단위 비교
testbench/cnnAccel/run.sh     # 원본 mnistBRAMTOP vs cnnAccel 전체 추론 (결정적 + MC)
testbench/cnnTop/run.sh       # 보드 전체(cnnTop)를 UART로 구동, 학습 파라미터 사용, 응답을 golden.py와 비교
```

`cnnAccel` 테스트만 비교 기준으로 `designs/cnn_mnist/rtl/mnistBRAMTOP.sv`를 함께 읽습니다.

## Nexys A7-100T에서 테스트

Windows PowerShell 기준입니다. 저장소는 Windows 드라이브에 두세요 (Vivado는 `\\wsl$` 경로를 잘 못 다룹니다).

```powershell
git clone -b rev2 https://github.com/Okryunkage/SVCystolic C:\work\SVCystolic
cd C:\work\SVCystolic

# 1. bitstream (합성 + 배치배선, 수십 분)
vivado -mode batch -source designs/cnn_mnist_systolic/fpga/build.tcl
# 2. 보드에 쓰기 (USB 연결, 전원 ON)
vivado -mode batch -source designs/cnn_mnist_systolic/fpga/program.tcl
# 3. PC에서 테스트 (장치 관리자에서 Nexys A7의 COM 포트 번호 확인)
pip install numpy pyserial
python designs/cnn_mnist_systolic/tools/host.py --port COM5 --sample
python designs/cnn_mnist_systolic/tools/host.py --port COM5 --mnist <MNIST 폴더> --count 1000 --mc 5
```

- `build.tcl`은 끝에 WNS/WHS를 출력합니다. 음수면 100 MHz 타이밍이 안 맞은 것이니 `fpga/build/timing_summary.rpt`를 확인하세요.
- `host.py`는 보드의 모든 응답(점수 10개, 예측, MC 마스크)을 `golden.py`와 비트 단위로 비교하고, MNIST 라벨로 정확도를 출력합니다.
- MNIST 폴더는 `t10k-images-idx3-ubyte`, `t10k-labels-idx1-ubyte`(.gz도 가능)가 들어 있는 곳이면 됩니다 (torchvision의 `MNIST/raw`).
- 보드 LED: `led[7:4]` 예측 숫자, `led[3]` 오류, `led[2]` 결과 유효, `led[1]` 계산 중, `led[0]` 수신 중. 리셋은 CPU RESET 버튼.
- 학습 모델을 바꾸면 `python tools/exportParams.py --model <.pt>`로 `.mem`을 다시 만든 뒤 다시 빌드합니다.
- MC dropout 확률은 RTL 고정값 2/16, 3/16입니다 (학습 시 0.1, 0.2에 가장 가까운 4비트 값).

## Vivado

```tcl
source <repo>/scripts/vivadoAddSources.tcl
addSources designs/cnn_mnist_systolic/files.f
```

top 모듈은 `cnnTop`입니다. GUI 프로젝트에서는 `data/mcdc_int8_fixed/*.mem`도 추가하고, `cnnTop`의 `parameterDir`을 그 폴더의 절대 경로로 지정하세요.
