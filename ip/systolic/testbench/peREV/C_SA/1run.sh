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
	"$rtlDir/pe/C_SA.v" \
	"tb_C_SA_pip.v" \
	-o out1
vvp out1
#gtkwave out.vcd &
