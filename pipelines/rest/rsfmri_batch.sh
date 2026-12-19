#!/bin/bash
###############################################################################
# rsfmri_batch.sh - batch resting-state preprocessing (wraps rsfmri_fslprep.sh)
#
# Finds every 4-D BOLD under FUNC_DIR, pairs each with its T1 under T1_DIR by
# subject ID, and preprocesses them in parallel. Results are written NEXT TO each
# BOLD (same folder). Staged on a fast disk; resumable.
#
# Usage:
#   rsfmri_batch.sh <FUNC_DIR> <T1_DIR> [NPAR]
#   rsfmri_batch.sh -n <FUNC_DIR> <T1_DIR>      # dry run: preview BOLD<->T1 pairing
#
# Subject ID = BOLD filename with a trailing run/modality token stripped
#   (default token regex: _(resting|rest|bold|func|REST|Rest) ... -> set BOLDSTRIP).
#   The matching T1 is the first raw T1 under T1_DIR whose path contains that ID
#   (DPABI/derived outputs are excluded).
#
# Env (passed through to rsfmri_fslprep.sh): VOX FWHM COMPCOR POLY HPF LPF DUMMY
#   STC STCREF GSR  | batch-only: NPAR(=4) STAGE_ROOT BOLDSTRIP
#
# Outputs per subject (beside the BOLD): <p>_preproc_bold_mni.nii.gz,
#   <p>_confounds.txt, <p>_motion.par, <p>_QC_summary.txt, QC/<p>_*.png/_FD.txt
# Cohort summary: <FUNC_DIR>/_rsfmri_QC_summary.csv  (mean/max FD per subject)
###############################################################################
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RSPREP="$HERE/rsfmri_fslprep.sh"
: "${FSLDIR:?FSLDIR not set}"; source "$FSLDIR/etc/fslconf/fsl.sh"; export FSLOUTPUTTYPE=NIFTI_GZ
BOLDSTRIP="${BOLDSTRIP:-_(resting|rest|bold|func|REST|Rest)}"
export STAGE_ROOT="${STAGE_ROOT:-$HOME/rsfmri_stage}"
T1_DIR_GLOBAL="${T1_DIR_GLOBAL:-}"

sid(){ local b; b="$(basename "$1")"; b="${b%.nii.gz}"; b="${b%.nii}"; echo "$b" | sed -E "s/${BOLDSTRIP}.*//"; }
find_t1(){ # $1 = subject id ; first raw T1 under T1_DIR_GLOBAL (exclude funct/derived)
  find "$T1_DIR_GLOBAL" -type f \( -iname '*.nii' -o -iname '*.nii.gz' \) \
     ! -path '*.anat/*' ! -path '*/work/*' \
     ! -iname '*_c?_*' ! -iname '*_wc?_*' ! -iname '*_mwc?_*' ! -iname '*_wT1*' \
     ! -iname '*_warpcoeff*' ! -iname '*_MNI*' ! -iname '*Filtered*' ! -iname '*preproc*' \
     ! -iname '*resting*' ! -iname '*rest*' ! -iname '*bold*' ! -iname '*func*' 2>/dev/null \
   | grep -E "/$1[/._]" | head -1; }

# ---------------- internal worker: __worker <bold> ----------------
if [ "${1:-}" = "__worker" ]; then
  BOLD="$2"; p="$(basename "$BOLD")"; p="${p%.nii.gz}"; p="${p%.nii}"; OUTDIR="$(dirname "$BOLD")"
  if [ -f "$OUTDIR/${p}_preproc_bold_mni.nii.gz" ] && [ -f "$OUTDIR/${p}_QC_summary.txt" ]; then echo -e "${p}\tSKIP"; exit 0; fi
  id="$(sid "$BOLD")"; T1="$(find_t1 "$id")"
  [ -z "$T1" ] && { echo -e "${p}\tNO_T1(id=$id)"; exit 3; }
  work="$STAGE_ROOT/$p"; rm -rf "$work"; mkdir -p "$work/in"; trap 'rm -rf "$work"' EXIT
  cp "$BOLD" "$work/in/${p}.nii" 2>/dev/null || cp "$BOLD" "$work/in/${p}.nii.gz"
  oj="${BOLD%.nii.gz}"; oj="${oj%.nii}.json"; [ -f "$oj" ] && cp "$oj" "$work/in/${p}.json"
  cp "$T1" "$work/in/t1.nii" 2>/dev/null || cp "$T1" "$work/in/t1.nii.gz"
  bin="$(ls "$work/in/${p}".nii* | head -1)"; tin="$(ls "$work/in/t1".nii* | head -1)"
  if ! bash "$RSPREP" "$bin" "$tin" "$work/out" >"$work/run.log" 2>&1; then
    cp "$work/out/${p}_rsfslprep.log" "$OUTDIR/" 2>/dev/null; echo -e "${p}\tFAIL"; exit 1; fi
  mkdir -p "$OUTDIR/QC"
  cp "$work/out/${p}_preproc_bold_mni.nii.gz" "$work/out/${p}_confounds.txt" \
     "$work/out/${p}_motion.par" "$work/out/${p}_QC_summary.txt" "$work/out/${p}_rsfslprep.log" "$OUTDIR/" 2>/dev/null
  cp "$work/out/QC/"* "$OUTDIR/QC/" 2>/dev/null
  [ -f "$OUTDIR/${p}_preproc_bold_mni.nii.gz" ] && echo -e "${p}\tOK" || { echo -e "${p}\tFAIL_COPY"; exit 1; }
  exit 0
fi

# ---------------- main ----------------
DRY=0; [ "${1:-}" = "-n" ] && { DRY=1; shift; }
FUNC_DIR="${1:?usage: rsfmri_batch.sh [-n] <FUNC_DIR> <T1_DIR> [NPAR]}"
T1_DIR="${2:?need T1_DIR}"; NPAR="${3:-${NPAR:-4}}"
export T1_DIR_GLOBAL="$T1_DIR" BOLDSTRIP
mkdir -p "$STAGE_ROOT"

echo "Scanning $FUNC_DIR for 4-D BOLD images ..."
mapfile -t CAND < <(find "$FUNC_DIR" -type f \( -iname '*.nii' -o -iname '*.nii.gz' \) \
   ! -path '*.anat/*' ! -path '*/work/*' ! -iname '*_preproc_bold_mni*' ! -iname '*_c?_*' \
   ! -iname '*_wc?_*' ! -iname '*_mwc?_*' ! -iname '*_wT1*' ! -iname '*_warpcoeff*' \
   ! -iname '*func_mni*' ! -iname '*Filtered*' ! -iname 'func.nii*' ! -iname 'func_*' | sort)
BOLDS=(); for f in "${CAND[@]}"; do [ "$(fslval "$f" dim4 2>/dev/null | tr -d ' ')" -gt 1 ] 2>/dev/null && BOLDS+=("$f"); done
echo "Found ${#BOLDS[@]} 4-D BOLD image(s).  NPAR=$NPAR  stage=$STAGE_ROOT"

if [ "$DRY" = "1" ]; then
  printf "%-9s %-40s %s\n" STATUS SUBJECT_ID "BOLD  ->  T1"
  for b in "${BOLDS[@]}"; do id="$(sid "$b")"; t1="$(find_t1 "$id")"
    p="$(basename "$b")"; p="${p%.nii.gz}"; p="${p%.nii}"
    st="TODO"; [ -f "$(dirname "$b")/${p}_preproc_bold_mni.nii.gz" ] && st="DONE"
    [ -z "$t1" ] && st="NO_T1"
    printf "%-9s %-40s %s\n" "$st" "$id" "$(basename "$b")  ->  ${t1:-<none>}"
  done
  exit 0
fi

RESULTS="$(mktemp)"
printf '%s\n' "${BOLDS[@]}" | xargs -P "$NPAR" -I{} bash "$0" __worker "{}" | tee "$RESULTS"

# cohort QC summary CSV
AGG="$FUNC_DIR/_rsfmri_QC_summary.csv"
echo "subject,TR_s,n_volumes,mean_FD_mm,max_FD_mm,vols_FD_gt_0.2,nuisance_regressors,grid" > "$AGG"
while IFS= read -r f; do
  p="$(basename "$f")"; p="${p%.nii.gz}"; p="${p%.nii}"; s="$(dirname "$f")/${p}_QC_summary.txt"
  [ -f "$s" ] || continue
  g(){ grep -E "^$1" "$s" | head -1 | sed -E 's/.*: *//'; }
  echo "$p,$(g TR_s),$(g n_volumes),$(g mean_FD_mm),$(g max_FD_mm),$(g vols_FD_gt_0.2mm),\"$(g nuisance_regressors)\",$(g normalization | grep -oE '\([0-9x]+\)' | tr -d '()')" >> "$AGG"
done < <(printf '%s\n' "${BOLDS[@]}")

ok=$(grep -cP '\tOK$' "$RESULTS" 2>/dev/null||true); sk=$(grep -cP '\tSKIP$' "$RESULTS" 2>/dev/null||true)
fl=$(grep -cP '\t(FAIL|NO_T1)' "$RESULTS" 2>/dev/null||true)
echo "------------------------------------------------------------"
echo "DONE  OK=${ok:-0} SKIP=${sk:-0} FAIL/NO_T1=${fl:-0}  (total ${#BOLDS[@]})"
[ "${fl:-0}" -gt 0 ] && echo "problems: $(grep -P '\t(FAIL|NO_T1)' "$RESULTS" | tr '\t' ' ' | tr '\n' ';')"
echo "cohort QC summary -> $AGG"
rm -f "$RESULTS"
