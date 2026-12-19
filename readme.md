<h1 align="center">SVC Lab Neural Processing Project</h1>

<p align="center">
  Neural-network accelerators, RTL designs, and FPGA implementations
</p>

---

## Overview

This repository contains neural-network models, RTL implementations, hardware
accelerators, and FPGA projects developed by the **SVC Lab**.

The project includes systolic-array architectures, UART communication modules,
ring oscillator–based true random number generators, and neural-network
accelerators intended for simulation and FPGA implementation.

## Repository Structure

```text
.
├── common/              # Shared by every design (one copy only)
│   ├── include/         # ceillog2.vh, parameter.vh, ascii.vh, sevenseg.vh
│   ├── rtl/             # UART (tickgen/receive/transmit), SYNCff/SYNCpulse, seg8Ascii, bin2decASCII
│   └── sim/             # Simulation models of vendor primitives (XPM SPRAM, LUT6)
├── ip/                  # Reusable blocks with their own testbenches
│   ├── systolic/        # Proposed systolic-array PE/array designs
│   ├── uart/            # UART development versions and testbenches
│   └── rng/             # Ring-oscillator TRNG and stochastic number generators
├── designs/             # Complete accelerators
│   ├── cnn_mnist/       # MNIST CNN with MC-dropout (original convCore)
│   ├── cnn_mnist_systolic/ # Same CNN, all layers on one cialEEngine (self-contained copy)
│   └── mlp_mnist/       # MNIST MLP RTL and testbenches
├── boards/              # Board-specific tops, constraints and memory setups
│   ├── nexysA7/         # Nexys A7-100T
│   └── axku062/         # AXKU062 (Kintex UltraScale)
├── models/              # PyTorch training, quantization and parameter export
└── scripts/             # runAll.sh, vivadoAddSources.tcl
```

| Directory | Description |
|---|---|
| `common/` | Single copy of the shared Verilog headers, UART/sync/display blocks and simulation models |
| `ip/systolic/` | Proposed systolic-array architecture (`rtl/`, revised `rtlREV/`, testbenches, Yosys schematics) |
| `ip/uart/` | UART development versions and their testbenches (the released versions live in `common/rtl/`) |
| `ip/rng/` | Ring Oscillator–based True Random Number Generator and SNG blocks |
| `designs/cnn_mnist/` | SystemVerilog MNIST CNN accelerator (conv–pool ×2 + FC) with UART host interface and MC-dropout channel masks |
| `designs/cnn_mnist_systolic/` | The same CNN with conv1, conv2 and FC all computed on one shared 9×9 `cialEEngine`: the proposed carry-save Booth/Dadda PE with the modified DiP input path (stride N/2+1); all needed files are copied into the folder. Includes the trained parameters and a Nexys A7-100T flow (`fpga/build.tcl`, `tools/host.py`) |
| `designs/mlp_mnist/` | MNIST MLP RTL and testbenches |
| `boards/` | Per-board FPGA designs (`rtl/<design>/`), constraints, memory setups and board testbenches |
| `models/` | Neural-network models, quantization and parameter export tools |
| `scripts/` | Repository-wide helper scripts |

### Source lists (`files.f`)

Shared blocks are no longer copied into each design folder. Every FPGA design
has a `files.f` that lists its own files plus the `common/` and `ip/` files it
uses (paths relative to the repository root). To add them to a Vivado project:

```tcl
source <repo>/scripts/vivadoAddSources.tcl
addSources designs/cnn_mnist/files.f
```

## Requirements

### Simulation and synthesis tools

- [Icarus Verilog](https://steveicarus.github.io/iverilog/)
- [Verilator](https://www.veripool.org/verilator/)
- [Yosys](https://yosyshq.net/yosys/)
- [AMD Vivado Design Suite](https://www.amd.com/en/products/software/adaptive-socs-and-fpgas/vivado.html)

> [!NOTE]
> AMD Vivado is required for FPGA synthesis, implementation, bitstream
> generation, and on-board testing.

## FPGA Platforms

### Nexys A7-100T

| Property | Value |
|---|---|
| FPGA family | AMD Artix-7 |
| Device | `XC7A100T-1CSG324` |
| Development environment | AMD Vivado Design Suite |

### AXKU062

| Property | Value |
|---|---|
| FPGA family | AMD Kintex UltraScale |
| Device | `XCKU060-2FFVA1156I` |
| Development environment | AMD Vivado Design Suite |

## Simulation

The RTL can be simulated with Icarus Verilog or Verilator. Individual modules
may provide their own testbenches and run scripts.

Example:

```bash
chmod +x run.sh
./run.sh
```

To run every testbench in the repository without opening waveform viewers:

```bash
scripts/runAll.sh             # all scripts
scripts/runAll.sh ip/systolic # one folder
```

> [!WARNING]
> Simulation-only memory models must not be added to the Vivado synthesis
> source set. Use the corresponding XPM primitives for FPGA implementation.

## Author

**Siyeol Lee**  
Department of Intelligent Semiconductor
Incheon National University
