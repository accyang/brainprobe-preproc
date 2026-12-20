#!/bin/bash
###############################################################################
# fetch_packages.sh - download the packages of the slim FSL environment one
# at a time with retries, and check each against its md5. Files already in the
# folder with the right md5 are skipped, so an interrupted run can be resumed.
#
# The container build runs this itself (install.sh). Run it yourself to
# download the packages beforehand, for example for a build node without
# internet access or for several builds, and mount the folder at /pkgcache:
#
#   bash container/fetch_packages.sh ~/bp_pkgcache
#   apptainer build --bind ~/bp_pkgcache:/pkgcache brainprobe-preproc_3.1.0.sif container/brainprobe-preproc.def
#
# The files come from the URLs in fsl_slim_explicit.txt; nothing else changes.
###############################################################################
set -uo pipefail
DIR="${1:?usage: fetch_packages.sh <download folder>}"
LIST="$(dirname "$(readlink -f "$0")")/fsl_slim_explicit.txt"
mkdir -p "$DIR"; n=0; bad=0
while IFS= read -r line; do
  case "$line" in http*) ;; *) continue;; esac
  url="${line%%#*}"; md5="${line##*#}"; f="$DIR/${url##*/}"; n=$((n+1))
  for try in $(seq 1 40); do
    [ -f "$f" ] && [ "$(md5sum < "$f" | cut -c1-32)" = "$md5" ] && break
    curl -fsSL --connect-timeout 30 --retry 5 --retry-all-errors --retry-delay 3 -o "$f.part" "$url" && mv -f "$f.part" "$f"
    sleep 2
  done
  if [ -f "$f" ] && [ "$(md5sum < "$f" | cut -c1-32)" = "$md5" ]; then :; else echo "FAILED: $url"; bad=$((bad+1)); fi
done < "$LIST"
rm -f "$DIR"/*.part
echo "packages: $n, failed: $bad, folder: $DIR ($(du -sh "$DIR" | cut -f1))"
[ "$bad" = 0 ]
