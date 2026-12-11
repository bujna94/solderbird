#!/usr/bin/env bash
# Download KiCad STEP models and convert them to .pcbmesh files.
#
#   Tools/stepconvert/convert-all.sh LIST OUT_DIR [stepconvert options...]
#
# LIST is a text file with one KiCad model path per line, relative to the
# kicad-packages3D repository, e.g.
#
#   Resistor_SMD.3dshapes/R_0603_1608Metric
#   Package_TO_SOT_SMD.3dshapes/SOT-23.step     # a .step/.wrl suffix is ignored
#
# Blank lines and '#' comments are ignored. Each model is downloaded (once) into
# the cache directory and converted to OUT_DIR/<Name>.pcbmesh. Existing outputs are
# skipped. Failures are logged and the run continues; the script exits 1 if any
# model failed, and failed entries are written to OUT_DIR/failed.txt.
#
# Environment:
#   CACHE_DIR    STEP download cache (default: ~/.cache/simplepcb/kicad-packages3D)
#   KICAD_3D_REF git ref of kicad-packages3D to download from (default: master;
#                pin a release tag such as 9.0.0 for reproducible library builds)
#   STEPCONVERT  converter binary (default: build/stepconvert next to this script)

set -uo pipefail

if [[ $# -lt 2 ]]; then
  sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'
  exit 2
fi

list=$1
out_dir=$2
shift 2
extra_args=("$@")

script_dir=$(cd "$(dirname "$0")" && pwd)
converter=${STEPCONVERT:-$script_dir/build/stepconvert}
cache_dir=${CACHE_DIR:-$HOME/.cache/simplepcb/kicad-packages3D}
ref=${KICAD_3D_REF:-master}
base_url="https://gitlab.com/kicad/libraries/kicad-packages3D/-/raw/$ref"

if [[ ! -x $converter ]]; then
  echo "error: converter not found at $converter (run 'make' in $script_dir or set STEPCONVERT)" >&2
  exit 2
fi
if [[ ! -r $list ]]; then
  echo "error: cannot read list file $list" >&2
  exit 2
fi
mkdir -p "$out_dir" "$cache_dir" || exit 2

log() { printf '%s\n' "$*" >&2; }

converted=0 skipped=0 failed=0
failed_file="$out_dir/failed.txt"
: > "$failed_file"

while IFS= read -r line || [[ -n $line ]]; do
  entry=${line%%#*}                                   # strip comments
  entry=$(printf '%s' "$entry" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
  [[ -z $entry ]] && continue
  entry=${entry%.step}
  entry=${entry%.stp}
  entry=${entry%.wrl}

  if [[ $entry != *.3dshapes/* || $entry == *..* || $entry == /* ]]; then
    log "skip: malformed entry '$entry' (expected <Lib>.3dshapes/<Name>)"
    printf '%s\n' "$entry" >> "$failed_file"
    failed=$((failed + 1))
    continue
  fi

  name=${entry##*/}
  output="$out_dir/$name.pcbmesh"
  if [[ -s $output ]]; then
    skipped=$((skipped + 1))
    continue
  fi

  step="$cache_dir/$entry.step"
  if [[ ! -s $step ]]; then
    mkdir -p "$(dirname "$step")"
    url="$base_url/${entry// /%20}.step"
    # Espressif's own library, for modules KiCad has no model of; its files
    # end in .STEP, a few in .step.
    if [[ $entry == Espressif.3dshapes/* ]]; then
      url="https://raw.githubusercontent.com/espressif/kicad-libraries/${ESPRESSIF_REF:-main}/3dmodels/espressif.3dshapes/$name.STEP"
      curl -fsSLI --connect-timeout 20 "$url" >/dev/null 2>&1 || url="${url%.STEP}.step"
    fi
    log "download: $entry"
    if ! curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 20 -o "$step.part" "$url"; then
      log "FAILED download: $url"
      rm -f "$step.part"
      printf '%s\n' "$entry" >> "$failed_file"
      failed=$((failed + 1))
      continue
    fi
    mv "$step.part" "$step"
  fi

  log "convert: $entry"
  if "$converter" "$step" "$output.part" ${extra_args[@]+"${extra_args[@]}"} > "$output.log" 2>&1 \
      && mv "$output.part" "$output"; then
    rm -f "$output.log"
    converted=$((converted + 1))
  else
    log "FAILED convert: $entry (see $output.log)"
    rm -f "$output.part"
    printf '%s\n' "$entry" >> "$failed_file"
    failed=$((failed + 1))
  fi
done < "$list"

[[ -s $failed_file ]] || rm -f "$failed_file"
log "done: $converted converted, $skipped skipped (already present), $failed failed"
[[ $failed -eq 0 ]]
