#!/bin/zsh
# Runs the app's snapshot self-test: renders every UI scenario offscreen,
# checks the menus, Undo titles, routing and export, the 3D pointer math, and
# a mouse drag in the live 3D view. Fails if any check fails or doesn't report.
#
# The live 3D pass shows a nearly invisible window for a few seconds (RealityKit
# only draws on screen); it never takes focus and real clicks pass through it.
set -u
app=${1:-build/DerivedData/Build/Products/Debug/Solderbird.app}
out=${2:-build/selftest}
rm -rf "$out" && mkdir -p "$out"

run() {
    "$app/Contents/MacOS/Solderbird" --snapshot "$out" "$@" >> "$out/log.txt" 2>&1 &
    local pid=$!
    for _ in {1..90}; do kill -0 $pid 2>/dev/null || return 0; sleep 1; done
    kill $pid 2>/dev/null
    echo "selftest: timed out" >> "$out/log.txt"
}
run
run --live-3d
run --keys

grep "^snapshot: " "$out/log.txt" | grep -v "^snapshot: /" 
expected=("menus OK" "undo titles .* OK" "3D picking .* OK" "live 3D camera .* OK" "live 3D drag .* OK" "dimensions .* OK" "inspector widths .* OK" "3D fit .* OK" "3D orbit tumbles .* OK" "return to submit .* OK" "placement feedback .* OK" "corner resize .* OK" "hover bubble .* OK" "library drop on 2D .* OK" "bubble turns its part .* OK" "double-check finds .* OK" "part descriptions .* OK")
failed=0
for pattern in $expected; do
    grep -Eq "snapshot: $pattern" "$out/log.txt" || { echo "selftest: missing: $pattern"; failed=1; }
done
grep -Eq "WRONG|FAILED|timed out" "$out/log.txt" && failed=1
count=$(ls "$out"/*.png 2>/dev/null | wc -l | tr -d ' ')
echo "selftest: $count images in $out"
if (( failed )); then echo "selftest: FAILED"; exit 1; fi
echo "selftest: passed"
