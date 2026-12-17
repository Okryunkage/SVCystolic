set -euo pipefail

rootDir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
currentDir="$(pwd)"
rtlDir="$rootDir/rtlREV"
tbDir="$rootDir/testbench"

echo $rootDir
echo $currentDir
echo $rtlDir
echo $tbDir

iverilog -g2012 -Wall \
	"$rtlDir/elem/multiplier.v" \
	"$rtlDir/elem/multiplierTOP.v" \
	"$rtlDir/elem/adder.v" \
	"$rtlDir/elem/tree.v" \
	"$rtlDir/elem/accumulator.v" \
	"$rtlDir/pe/CPA_FSA.v" \
	"tb_CPA_FSA_pip0.v" \
	-o out2
vvp out2
#gtkwave out.vcd &
