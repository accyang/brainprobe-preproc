#!/bin/bash
###############################################################################
# t1fslprep.sh  --  Standalone T1 structural preprocessing with FSL
#
# Segments GM/WM/CSF, normalises to MNI152, and writes SPM-style modulated
# tissue maps (mwc1/mwc2/mwc3) + QC. Works on ONE image or a whole TREE.
#
# Modes (auto-detected from the argument):
#   FILE : a .nii/.nii.gz            -> process that single image
#   DIR  : a folder                  -> recursively find every T1 and process all
#
# Pipeline (per subject): fsl_anat [reorient -> crop -> bias-correct -> BET ->
#   FAST seg -> nonlinear reg to MNI152] -> applywarp tissues to MNI ->
#   Jacobian modulation -> QC montage + tissue-volume CSV.
#
# See README.md for full documentation.  Requires FSL 6.x (FSLDIR set).
###############################################################################
set -uo pipefail

# ---- defaults (env-overridable so the internal worker inherits them) --------
RES="${RES:-2}"               # MNI resolution mm (1 or 2)
JOBS="${JOBS:-8}"             # parallel subjects (directory mode)
STAGE_ROOT="${STAGE_ROOT:-}"  # empty = process in place; set an ext4 dir to stage (faster on /mnt)
KEEP_ANAT="${KEEP_ANAT:-0}"   # 1 = keep/-archive the full fsl_anat workdir
OUTBASE="${OUTBASE:-}"        # empty = outputs next to each input; else OUTBASE/<subj>/
PATTERN="${PATTERN:-}"        # extra basename glob filter (directory mode)
DRYRUN="${DRYRUN:-0}"
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"

usage() {
cat <<'EOF'
t1fslprep.sh - standalone FSL T1 preprocessing (single image or whole tree)

USAGE
  t1fslprep.sh [options] <T1.nii|T1.nii.gz>     # one image
  t1fslprep.sh [options] <directory>            # find & process every T1 below it

OPTIONS
  -r 1|2     MNI output resolution in mm            (default 2)
  -j N       parallel subjects (directory mode)     (default 8)
  -s DIR     stage to ext4 scratch DIR then copy results back
             (strongly recommended when inputs live on /mnt/<drive>)
  -o DIR     write outputs under DIR/<subj>/ instead of next to each input
  -p GLOB    only process inputs whose filename matches GLOB (directory mode)
  -k         keep the full fsl_anat workdir (~200 MB/subj); default keeps only
             the 117 KB warp-coefficient file
  -n         dry run: list what would be processed, do nothing
  -h         show this help

OUTPUTS (per subject, prefix = input basename)
  <p>_mwc1_GM <p>_mwc2_WM <p>_mwc3_CSF   modulated, MNI-normalised (SPM mwc1/2/3)
  <p>_wc1_GM  <p>_wc2_WM  <p>_wc3_CSF    warped, UN-modulated
  <p>_c1_GM   <p>_c2_WM   <p>_c3_CSF     native-space segmentations
  <p>_wT1                                bias-corrected T1 in MNI
  <p>_warpcoeff                          compact FNIRT warp (regenerates field/jac)
  QC/<p>_QC.png  QC/<p>_volumes.csv      QC montage + tissue volumes (mL)
  <p>_fslproc.log                        per-subject log

EXAMPLES
  t1fslprep.sh /data/T1Img/B001/B001.nii
  t1fslprep.sh -s ~/scratch -j 8 /mnt/l/BrainProbe/TAMI/T1Img
  t1fslprep.sh -n /mnt/l/BrainProbe/TAMI/T1Img        # preview
EOF
}

# =============================================================================
# core: process exactly one subject into <out_dir>
# =============================================================================
proc_subject() {                 # <in_nii> <out_dir> <res>
  local IN="$1" OUT="$2" R="$3"
  local base REF REFB ANAT WARP JAC T1BC MASK SEG LOG vcsv m nv vol v gm wm csf tiv T
  base="$(basename "$IN")"; base="${base%.nii.gz}"; base="${base%.nii}"
  REF="$FSLDIR/data/standard/MNI152_T1_${R}mm"
  REFB="$FSLDIR/data/standard/MNI152_T1_${R}mm_brain"
  ANAT="$OUT/${base}.anat"
  LOG="$OUT/${base}_fslproc.log"
  mkdir -p "$OUT/QC"
  local -A PVE=( [GM]=1 [WM]=2 [CSF]=0 )   # fsl_anat FAST pve index for T1
  local -A CN=(  [GM]=1 [WM]=2 [CSF]=3 )   # SPM-style class number

  {
    echo "=== $base  start $(date)  res=${R}mm ==="
    # 1. fsl_anat (resumable)
    if [ -f "$ANAT/T1_to_MNI_nonlin_jac.nii.gz" ] && [ -f "$ANAT/T1_fast_pve_1.nii.gz" ]; then
      echo "[1/4] fsl_anat outputs present -> skipping"
    else
      echo "[1/4] fsl_anat (bias+BET+FAST+FNIRT) ..."
      rm -rf "$ANAT"
      fsl_anat -i "$IN" -o "$OUT/${base}" --nosubcortseg --clobber || { echo "fsl_anat FAILED"; return 1; }
    fi

    # warp field + Jacobian (FNIRT writes them in 2mm MNI space)
    if [ "$R" = "2" ]; then
      WARP="$ANAT/T1_to_MNI_nonlin_field"; JAC="$ANAT/T1_to_MNI_nonlin_jac"
    else
      flirt -in "$ANAT/T1_to_MNI_nonlin_jac" -ref "$REF" -applyxfm -usesqform \
            -out "$ANAT/T1_to_MNI_nonlin_jac_${R}mm" || return 1
      WARP="$ANAT/T1_to_MNI_nonlin_field"; JAC="$ANAT/T1_to_MNI_nonlin_jac_${R}mm"
    fi
    T1BC="$ANAT/T1_biascorr"; MASK="$ANAT/T1_biascorr_brain_mask"; SEG="$ANAT/T1_fast_seg"

    # 2. native segmentations
    echo "[2/4] native segmentations (c1/c2/c3)"
    for T in GM WM CSF; do imcp "$ANAT/T1_fast_pve_${PVE[$T]}" "$OUT/${base}_c${CN[$T]}_${T}"; done

    # 3. warp to MNI + modulate
    echo "[3/4] warp to MNI + Jacobian modulation"
    applywarp -i "$T1BC" -r "$REF" -w "$WARP" -o "$OUT/${base}_wT1" --interp=spline || return 1
    for T in GM WM CSF; do
      applywarp -i "$ANAT/T1_fast_pve_${PVE[$T]}" -r "$REF" -w "$WARP" \
                -o "$OUT/${base}_wc${CN[$T]}_${T}" --interp=trilinear || return 1
      fslmaths "$OUT/${base}_wc${CN[$T]}_${T}" -mul "$JAC" \
               "$OUT/${base}_mwc${CN[$T]}_${T}" -odt float || return 1
    done

    # 4. QC montage + volumes
    echo "[4/4] QC montage + volumes"
    ( cd "$OUT/QC"
      slicer "$T1BC"             "$MASK" -a _a.png
      slicer "$T1BC"             "$SEG"  -a _b.png
      slicer "$OUT/${base}_wT1"  "$REFB" -a _c.png
      slicer "$REFB" "$OUT/${base}_wT1"  -a _d.png
      slicer "$OUT/${base}_mwc1_GM" "$REFB" -a _e.png
      pngappend _a.png - _b.png - _c.png - _d.png - _e.png "${base}_QC.png"
      rm -f _a.png _b.png _c.png _d.png _e.png )

    vcsv="$OUT/QC/${base}_volumes.csv"; echo "subject,tissue,volume_mL" > "$vcsv"
    for T in GM WM CSF; do
      read -r m nv vol <<< "$(fslstats "$ANAT/T1_fast_pve_${PVE[$T]}" -M -V)"
      v=$(awk -v m="$m" -v vv="$vol" 'BEGIN{printf "%.1f", m*vv/1000}')
      echo "${base},${T},${v}" >> "$vcsv"
      case $T in GM) gm=$v;; WM) wm=$v;; CSF) csf=$v;; esac
    done
    tiv=$(awk -v a="$gm" -v b="$wm" -v c="$csf" 'BEGIN{printf "%.1f", a+b+c}')
    echo "${base},TIV,${tiv}" >> "$vcsv"
    echo "=== $base DONE $(date)  GM=$gm WM=$wm CSF=$csf TIV=$tiv ==="
  } >> "$LOG" 2>&1
  return 0
}

# =============================================================================
# internal worker (invoked by this same script via xargs):  __worker <in_nii>
# =============================================================================
if [ "${1:-}" = "__worker" ]; then
  : "${FSLDIR:?FSLDIR not set}"; source "$FSLDIR/etc/fslconf/fsl.sh"; export FSLOUTPUTTYPE=NIFTI_GZ
  IN="$2"
  base="$(basename "$IN")"; base="${base%.nii.gz}"; base="${base%.nii}"
  if [ -n "$OUTBASE" ]; then OUTDIR="$OUTBASE/$base"; else OUTDIR="$(dirname "$IN")"; fi
  mkdir -p "$OUTDIR/QC"

  # resume guard
  if [ -f "$OUTDIR/${base}_mwc1_GM.nii.gz" ] && [ -f "$OUTDIR/QC/${base}_QC.png" ]; then
    echo -e "${base}\tSKIP"; exit 0
  fi

  if [ -n "$STAGE_ROOT" ]; then
    # stage onto fast disk, process there, copy results back
    work="$STAGE_ROOT/$base"; rm -rf "$work"; mkdir -p "$work"
    trap 'rm -rf "$work"' EXIT
    cp "$IN" "$work/" 2>/dev/null || { echo -e "${base}\tFAIL_STAGE"; exit 1; }
    SIN="$work/$(basename "$IN")"
    if ! proc_subject "$SIN" "$work" "$RES"; then echo -e "${base}\tFAIL"; exit 1; fi
    cp "$work"/${base}_mwc?_*.nii.gz "$work"/${base}_wc?_*.nii.gz \
       "$work"/${base}_c?_*.nii.gz   "$work"/${base}_wT1.nii.gz \
       "$work"/${base}_fslproc.log   "$OUTDIR"/ 2>/dev/null
    cp "$work"/QC/* "$OUTDIR/QC"/ 2>/dev/null
    cp "$work/${base}.anat/T1_to_MNI_nonlin_coeff.nii.gz" "$OUTDIR/${base}_warpcoeff.nii.gz" 2>/dev/null
    [ "$KEEP_ANAT" = "1" ] && tar -C "$work" -czf "$OUTDIR/${base}.anat.tar.gz" "${base}.anat" 2>/dev/null
  else
    # process in place
    if ! proc_subject "$IN" "$OUTDIR" "$RES"; then echo -e "${base}\tFAIL"; exit 1; fi
    cp "$OUTDIR/${base}.anat/T1_to_MNI_nonlin_coeff.nii.gz" "$OUTDIR/${base}_warpcoeff.nii.gz" 2>/dev/null
    [ "$KEEP_ANAT" = "0" ] && rm -rf "$OUTDIR/${base}.anat"
  fi

  [ -f "$OUTDIR/${base}_mwc1_GM.nii.gz" ] && echo -e "${base}\tOK" || { echo -e "${base}\tFAIL_COPY"; exit 1; }
  exit 0
fi

# =============================================================================
# main
# =============================================================================
while getopts ":r:j:s:o:p:knh" opt; do
  case "$opt" in
    r) RES="$OPTARG";;  j) JOBS="$OPTARG";;  s) STAGE_ROOT="$OPTARG";;
    o) OUTBASE="$OPTARG";;  p) PATTERN="$OPTARG";;  k) KEEP_ANAT=1;;
    n) DRYRUN=1;;  h) usage; exit 0;;
    \?) echo "unknown option: -$OPTARG" >&2; usage; exit 1;;
    :)  echo "option -$OPTARG requires an argument" >&2; exit 1;;
  esac
done
shift $((OPTIND-1))
INPUT="${1:-}"
[ -z "$INPUT" ] && { echo "ERROR: provide a T1 file or a directory" >&2; usage; exit 1; }
case "$RES" in 1|2) ;; *) echo "ERROR: -r must be 1 or 2" >&2; exit 1;; esac

: "${FSLDIR:?FSLDIR not set - install/source FSL first}"
source "$FSLDIR/etc/fslconf/fsl.sh"; export FSLOUTPUTTYPE=NIFTI_GZ
export RES JOBS STAGE_ROOT KEEP_ANAT OUTBASE

# build the input list
declare -a FILES=()
if [ -f "$INPUT" ]; then
  FILES=("$INPUT")
elif [ -d "$INPUT" ]; then
  while IFS= read -r f; do
    [ -n "$PATTERN" ] && { case "$(basename "$f")" in $PATTERN) ;; *) continue;; esac; }
    FILES+=("$f")
  done < <(
    find "$INPUT" -type f \( -name '*.nii' -o -name '*.nii.gz' \) \
      ! -path '*.anat/*' \
      ! -name '*_mwc?_*' ! -name '*_wc?_*' ! -name '*_c?_*' \
      ! -name '*_wT1.*' ! -name '*_warpcoeff.*' ! -name '*_MNI.*' | sort )
else
  echo "ERROR: not a file or directory: $INPUT" >&2; exit 1
fi

n=${#FILES[@]}
[ "$n" -eq 0 ] && { echo "No T1 images found under: $INPUT" >&2; exit 1; }
echo "Found $n T1 image(s)  |  res=${RES}mm  jobs=$JOBS  stage=${STAGE_ROOT:-<in-place>}  keep_anat=$KEEP_ANAT  out=${OUTBASE:-<beside input>}"

if [ "$DRYRUN" = "1" ]; then
  echo "DRY RUN - would process:"
  for f in "${FILES[@]}"; do
    b="$(basename "$f")"; b="${b%.nii.gz}"; b="${b%.nii}"
    if [ -n "$OUTBASE" ]; then od="$OUTBASE/$b"; else od="$(dirname "$f")"; fi
    if [ -f "$od/${b}_mwc1_GM.nii.gz" ] && [ -f "$od/QC/${b}_QC.png" ]; then st="DONE(skip)"; else st="TODO"; fi
    printf "  %-11s %s\n" "$st" "$f"
  done
  exit 0
fi

[ -n "$STAGE_ROOT" ] && mkdir -p "$STAGE_ROOT"
RESULTS="$(mktemp)"
printf '%s\n' "${FILES[@]}" | xargs -P "$JOBS" -I{} bash "$SELF" __worker "{}" | tee "$RESULTS"

ok=$(grep -cP '\tOK$'   "$RESULTS" 2>/dev/null || true)
sk=$(grep -cP '\tSKIP$' "$RESULTS" 2>/dev/null || true)
fl=$(grep -cP '\tFAIL'  "$RESULTS" 2>/dev/null || true)
echo "------------------------------------------------------------"
echo "DONE  OK=${ok:-0}  SKIP=${sk:-0}  FAIL=${fl:-0}   (total $n)"
[ "${fl:-0}" -gt 0 ] && echo "FAILED: $(grep -P '\tFAIL' "$RESULTS" | cut -f1 | tr '\n' ' ')"
rm -f "$RESULTS"
