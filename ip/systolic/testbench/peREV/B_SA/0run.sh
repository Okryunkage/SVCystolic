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
	"$rtlDir/elem/accumulator.v" \
	"$rtlDir/elem/tree.v" \
	"$rtlDir/elem/bka.v" \
	"$rtlDir/pe/B_SA.v" \
	"tb_B_SA.v" \
	-o out
vvp out
#gtkwave out.vcd &
