#!/usr/bin/env bash
# Run every testbench/diagram script in the repository without opening viewers,
# and print a pass/fail summary. Logs go to .build/runAll/.
#
#   scripts/runAll.sh            # everything
#   scripts/runAll.sh ip/systolic   # only scripts under one folder
#
# gtkwave/eog are replaced by no-op stubs for the run. Python export scripts under
# models/ are skipped (they need PyTorch and the datasets).
set -uo pipefail

repoDir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
filter="${1:-}"
logDir="$repoDir/.build/runAll"
stubDir="$logDir/stubs"
mkdir -p "$stubDir"
for viewer in gtkwave eog xdg-open; do
	printf '#!/bin/sh\nexit 0\n' > "$stubDir/$viewer"
	chmod +x "$stubDir/$viewer"
done
export PATH="$stubDir:$PATH"

cd "$repoDir"
pass=0; fail=0
while read -r script; do
	[[ -n "$filter" && "$script" != "$filter"* ]] && continue
	log="$logDir/$(echo "$script" | tr '/' '_').log"
	( cd "$(dirname "$script")" && timeout 600 bash "$(basename "$script")" ) > "$log" 2>&1
	rc=$?
	if [[ $rc -eq 0 ]]; then pass=$((pass+1)); echo "PASS  $script"
	else fail=$((fail+1)); echo "FAIL  $script (exit $rc, log: ${log#$repoDir/})"; fi
done < <(git ls-files '*.sh' | grep -v -E '(^|/)(clean|gtkwave)\.sh$|^models/|^scripts/')

echo "----"
echo "$pass passed, $fail failed"
