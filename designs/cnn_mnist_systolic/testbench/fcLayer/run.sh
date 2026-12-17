#!/usr/bin/env bash
#Bit-exact check of fcLayer (on a 9x8 systolic array) against fcCore.
set -euo pipefail

rootDir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
currentDir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
rtlDir="$rootDir/rtl"
refDir="$rootDir/testbench/reference"
buildDir="$rootDir/.build/verilator_fcLayer"

mkdir -p "$buildDir"
verilator \
	--binary \
	--timing \
	-j "${BUILD_JOBS:-4}" \
	-Wno-fatal -Wno-lint -Wno-style \
	--top-module tb_fcLayer \
	--Mdir "$buildDir" \
	-o sim_fcLayer \
	"$rtlDir/fcInputReader.sv" \
	"$refDir/fcCore.sv" \
	"$rtlDir/cial/adder.v" \
	"$rtlDir/cial/multiplier.v" \
	"$rtlDir/cial/tree.v" \
	"$rtlDir/cial/bka.v" \
	"$rtlDir/cialEEngine.sv" \
	"$rtlDir/fcLayer.sv" \
	"$currentDir/tb_fcLayer.sv" > "$buildDir/build.log" 2>&1 || { tail -30 "$buildDir/build.log"; exit 1; }

(cd "$currentDir" && "$buildDir/sim_fcLayer")
