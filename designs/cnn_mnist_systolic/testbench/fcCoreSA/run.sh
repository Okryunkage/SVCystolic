#!/usr/bin/env bash
#Bit-exact check of fcCoreSA (on a 9x8 systolic array) against fcCore.
set -euo pipefail

rootDir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
currentDir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
rtlDir="$rootDir/rtl"
buildDir="$rootDir/.build/verilator_fcCoreSA"

mkdir -p "$buildDir"
verilator \
	--binary \
	--timing \
	-j "${BUILD_JOBS:-4}" \
	-Wno-fatal -Wno-lint -Wno-style \
	--top-module tb_fcCoreSA \
	--Mdir "$buildDir" \
	-o sim_fcCoreSA \
	"$rtlDir/fcInputReader.sv" \
	"$rtlDir/fcCore.sv" \
	"$rtlDir/systolicArray.sv" \
	"$rtlDir/fcCoreSA.sv" \
	"$currentDir/tb_fcCoreSA.sv" > "$buildDir/build.log" 2>&1 || { tail -30 "$buildDir/build.log"; exit 1; }

(cd "$currentDir" && "$buildDir/sim_fcCoreSA")
