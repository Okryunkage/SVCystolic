#!/usr/bin/env bash
#Bit-exact check of convLayer against convInputReader+convCore.
#Usage: ./run.sh [conv1|conv2|odd|all]   (default: all)
set -euo pipefail

rootDir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
currentDir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
rtlDir="$rootDir/rtl"
refDir="$rootDir/testbench/reference"
simDir="$rootDir/sim"
buildRoot="$rootDir/.build"

topModule="tb_convLayer"
buildJobs="${BUILD_JOBS:-4}"

#name : -G overrides (layer shapes used in mnistBRAMTOP, plus an odd shape for coverage)
declare -A configs=(
	[conv1]="-GTILE=8 -GIN_CH=1 -GOUT_CH=8 -GH=28 -GW=28 -GLANES=1 -GIN_SIGNED=1 -GRQ_SHIFT=7 -GB_SHIFT=5"
	[conv2]="-GTILE=8 -GIN_CH=8 -GOUT_CH=16 -GH=14 -GW=14 -GLANES=8 -GIN_SIGNED=0 -GRQ_SHIFT=8 -GB_SHIFT=5"
	[odd]="-GTILE=4 -GIN_CH=3 -GOUT_CH=8 -GH=7 -GW=9 -GLANES=2 -GIN_SIGNED=0 -GRQ_SHIFT=9 -GB_SHIFT=3 -GPOOL_K=3 -GPOOL_S=2"
)
selected="${1:-all}"
if [[ "$selected" == "all" ]]; then names=(conv1 conv2 odd); else names=("$selected"); fi

for name in "${names[@]}"; do
	buildDir="$buildRoot/verilator_convLayer_$name"
	mkdir -p "$buildDir"
	echo "===== $name ====="
	verilator \
		--binary \
		--timing \
		-j "$buildJobs" \
		-Wno-fatal -Wno-lint -Wno-style \
		--top-module "$topModule" \
		--Mdir "$buildDir" \
		-o "sim_$name" \
		${configs[$name]} \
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
		"$simDir/xpm_memory_spram_sim.sv" \
		"$currentDir/tb_convLayer.sv" > "$buildDir/build.log" 2>&1 || { tail -30 "$buildDir/build.log"; exit 1; }
	(cd "$currentDir" && "$buildDir/sim_$name")
done
