#!/usr/bin/env bash
#End-to-end check: mnistBRAMTOP(systolicConv=0) vs mnistBRAMTOP(systolicConv=1) with random parameters.
set -euo pipefail

rootDir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
repoDir="$(cd "$rootDir/.." && pwd)"
currentDir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
rtlDir="$rootDir/rtl"
simDir="$repoDir/NNmodel/testbench/CNN_SNG1"
buildDir="$rootDir/.build/verilator_mnistSA"
seed="${SEED:-1}"

mkdir -p "$buildDir"
python3 "$currentDir/genParams.py" "$buildDir/data" "$seed"

verilator \
	--binary \
	--timing \
	-j "${BUILD_JOBS:-4}" \
	-Wno-fatal -Wno-lint -Wno-style \
	--top-module tb_mnistSA \
	--Mdir "$buildDir" \
	-o sim_mnistSA \
	-GPARAM_DIR="\"$buildDir/data\"" -GSEED="$seed" \
	"$rtlDir/functions.sv" \
	"$rtlDir/maxPool.sv" \
	"$rtlDir/convInputReader.sv" \
	"$rtlDir/convCore.sv" \
	"$rtlDir/systolicArray.sv" \
	"$rtlDir/windowGenerator.sv" \
	"$rtlDir/convCoreSA.sv" \
	"$rtlDir/paramMEM.sv" \
	"$rtlDir/fcInputReader.sv" \
	"$rtlDir/fcCore.sv" \
	"$rtlDir/rng/sng_lut.v" \
	"$rtlDir/rng/sng_mux.v" \
	"$rtlDir/dropChannelMask.sv" \
	"$rtlDir/mnistImageMEM.sv" \
	"$rtlDir/mnistBRAMTOP.sv" \
	"$repoDir/RO-TRNG/testbench/LUT6_sim.v" \
	"$simDir/xpm_memory_spram_sim.sv" \
	"$currentDir/tb_mnistSA.sv" > "$buildDir/build.log" 2>&1 || { tail -30 "$buildDir/build.log"; exit 1; }

(cd "$currentDir" && "$buildDir/sim_mnistSA")
