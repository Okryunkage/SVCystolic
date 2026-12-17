#!/usr/bin/env bash
#cialEEngine checks: single PE exhaustive (signed/unsigned) and the whole 9x9 engine with random data.
set -euo pipefail

rootDir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
currentDir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
rtlDir="$rootDir/rtl"
buildDir="$rootDir/.build/verilator_cialEEngine"

mkdir -p "$buildDir"
verilator \
	--binary \
	--timing \
	-j "${BUILD_JOBS:-4}" \
	-Wno-fatal -Wno-lint -Wno-style \
	--top-module tb_cialEEngine \
	--Mdir "$buildDir" \
	-o sim_cialEEngine \
	"$rtlDir/cial/adder.v" \
	"$rtlDir/cial/multiplier.v" \
	"$rtlDir/cial/tree.v" \
	"$rtlDir/cial/bka.v" \
	"$rtlDir/cialEEngine.sv" \
	"$currentDir/tb_cialEEngine.sv" > "$buildDir/build.log" 2>&1 || { tail -30 "$buildDir/build.log"; exit 1; }

(cd "$currentDir" && "$buildDir/sim_cialEEngine")
