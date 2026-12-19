#!/usr/bin/env bash
#Board-level check before the FPGA: cnnTop with the trained parameters (data/mcdc_int8_fixed),
#driven over UART with host.py's request frames; every reply must match tools/golden.py bit-exactly.
set -euo pipefail

rootDir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
currentDir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
rtlDir="$rootDir/rtl"
simDir="$rootDir/sim"
buildDir="$rootDir/.build/verilator_cnnTop"
paramDir="$rootDir/data/mcdc_int8_fixed"

mkdir -p "$buildDir"
frames=$(python3 "$currentDir/check.py" make "$buildDir/request.hex")

verilator \
	--binary \
	--timing \
	-j "${BUILD_JOBS:-4}" \
	-Wno-fatal -Wno-lint -Wno-style \
	+define+RNG_SIMULATION \
	--top-module tb_cnnTop \
	--Mdir "$buildDir" \
	-o sim_cnnTop \
	-GPARAM_DIR="\"$paramDir\"" -GREQUEST_FILE="\"$buildDir/request.hex\"" \
	-GREPLY_FILE="\"$buildDir/reply.hex\"" -GFRAMES="$frames" \
	"$rtlDir/functions.sv" \
	"$rtlDir/maxPool.sv" \
	"$rtlDir/cial/adder.v" \
	"$rtlDir/cial/multiplier.v" \
	"$rtlDir/cial/tree.v" \
	"$rtlDir/cial/bka.v" \
	"$rtlDir/cialEEngine.sv" \
	"$rtlDir/convWindow.sv" \
	"$rtlDir/convLayer.sv" \
	"$rtlDir/paramMEM.sv" \
	"$rtlDir/fcInputReader.sv" \
	"$rtlDir/fcLayer.sv" \
	"$rtlDir/rng/rngSource.sv" \
	"$rtlDir/rng/sng_lut.v" \
	"$rtlDir/rng/sng_mux.v" \
	"$rtlDir/dropChannelMask.sv" \
	"$rtlDir/mnistImageMEM.sv" \
	"$rtlDir/cnnAccel.sv" \
	"$rtlDir/UART.sv" \
	"$rtlDir/cnnTop.sv" \
	"$simDir/LUT6_sim.v" \
	"$simDir/xpm_memory_spram_sim.sv" \
	"$currentDir/tb_cnnTop.sv" > "$buildDir/build.log" 2>&1 || { tail -30 "$buildDir/build.log"; exit 1; }

"$buildDir/sim_cnnTop"
python3 "$currentDir/check.py" check "$buildDir/request.hex" "$buildDir/reply.hex"
