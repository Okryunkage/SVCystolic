#!/usr/bin/env bash
#End-to-end check: original mnistBRAMTOP (designs/cnn_mnist) vs cnnAccel (this folder), random parameters.
#Sub-modules come from this folder; they are copies of the originals.
set -euo pipefail

rootDir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
originalDir="$(cd "$rootDir/../cnn_mnist" && pwd)"
currentDir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
rtlDir="$rootDir/rtl"
refDir="$rootDir/testbench/reference"
simDir="$rootDir/sim"
buildDir="$rootDir/.build/verilator_cnnAccel"
seed="${SEED:-1}"

mkdir -p "$buildDir"
python3 "$currentDir/genParams.py" "$buildDir/data" "$seed"

verilator \
	--binary \
	--timing \
	-j "${BUILD_JOBS:-4}" \
	-Wno-fatal -Wno-lint -Wno-style \
	+define+RNG_SIMULATION \
	--top-module tb_cnnAccel \
	--Mdir "$buildDir" \
	-o sim_cnnAccel \
	-GPARAM_DIR="\"$buildDir/data\"" -GSEED="$seed" \
	"$rtlDir/functions.sv" \
	"$rtlDir/maxPool.sv" \
	"$refDir/convInputReader.sv" \
	"$refDir/convCore.sv" \
	"$rtlDir/cial/adder.v" \
	"$rtlDir/cial/multiplier.v" \
	"$rtlDir/cial/tree.v" \
	"$rtlDir/cial/bka.v" \
	"$rtlDir/cialEEngine.sv" \
	"$rtlDir/convWindow.sv" \
	"$rtlDir/convLayer.sv" \
	"$rtlDir/paramMEM.sv" \
	"$rtlDir/fcInputReader.sv" \
	"$refDir/fcCore.sv" \
	"$rtlDir/fcLayer.sv" \
	"$rtlDir/rng/rngSource.sv" \
	"$rtlDir/rng/sng_lut.v" \
	"$rtlDir/rng/sng_mux.v" \
	"$rtlDir/dropChannelMask.sv" \
	"$rtlDir/mnistImageMEM.sv" \
	"$originalDir/rtl/mnistBRAMTOP.sv" \
	"$rtlDir/cnnAccel.sv" \
	"$simDir/LUT6_sim.v" \
	"$simDir/xpm_memory_spram_sim.sv" \
	"$currentDir/tb_cnnAccel.sv" > "$buildDir/build.log" 2>&1 || { tail -30 "$buildDir/build.log"; exit 1; }

(cd "$currentDir" && "$buildDir/sim_cnnAccel")
