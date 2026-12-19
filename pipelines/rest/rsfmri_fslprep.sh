#!/bin/bash
###############################################################################
# rsfmri_fslprep.sh - resting-state fMRI preprocessing with FSL (single subject)
#                     DEFAULTS MATCH the DPARSF/DPABI protocol (except endpoint:
#                     this outputs preprocessed BOLD, not the AAL FC matrix).
#
# Usage:  rsfmri_fslprep.sh <bold.nii[.gz]> <T1.nii[.gz]> [out_dir]
#   Reads <bold>.json sidecar for RepetitionTime + SliceTiming.
#
# DPARSF-matched pipeline:
#   drop 5 dummies -> slice-timing (ref = last slice) -> MCFLIRT -> BET ->
#   grand-mean(10000) -> fsl_anat(T1) -> BBR func->T1 -> nuisance regression in
#   NATIVE space [ linear detrend + Friston-24 motion + WM aCompCor(5) +
#   CSF aCompCor(5), tissue thr 0.99 ] -> normalize to MNI 3mm -> band-pass
#   0.01-0.10 Hz (after normalize) -> NO smoothing -> QC.
#
# Env overrides (defaults = DPARSF-match): DUMMY=5 STCREF=last COMPCOR=5
#   POLY=1 VOX=3 FWHM=0 HPF=0.01 LPF=0.10 GSR=0 STC=1
#   (set COMPCOR=0 to use mean WM/CSF; FWHM=6 to smooth; VOX=2 for 2mm.)
###############################################################################
set -uo pipefail

BOLD="${1:?usage: rsfmri_fslprep.sh <bold> <T1> [outdir]}"
T1="${2:?need T1 image}"
OUT="${3:-$(dirname "$BOLD")/rsfmri_out}"

DUMMY="${DUMMY:-5}"; STC="${STC:-1}"; STCREF="${STCREF:-last}"
COMPCOR="${COMPCOR:-5}"   # PCs per tissue (0 = mean signal instead)
POLY="${POLY:-1}"         # add linear detrend regressor
THR="${THR:-0.99}"        # WM/CSF tissue mask threshold
VOX="${VOX:-3}"           # MNI output voxel size (mm)
FWHM="${FWHM:-0}"         # 0 = no smoothing
HPF="${HPF:-0.01}"; LPF="${LPF:-0.10}"; GSR="${GSR:-0}"

: "${FSLDIR:?FSLDIR not set}"; source "$FSLDIR/etc/fslconf/fsl.sh"; export FSLOUTPUTTYPE=NIFTI_GZ
USPY="$(python3 -m site --user-site)"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MNIB="$FSLDIR/data/standard/MNI152_T1_2mm_brain"
MNIMASK="$FSLDIR/data/standard/MNI152_T1_2mm_brain_mask"

# dependency check (numpy + nibabel are needed for aCompCor and the SPM-grid reference)
PYTHONPATH="$USPY" python3 -c "import numpy, nibabel" 2>/dev/null || {
  echo "ERROR: Python 3 with numpy + nibabel required (pip install --user numpy nibabel)"; exit 1; }

p="$(basename "$BOLD")"; p="${p%.nii.gz}"; p="${p%.nii}"
mkdir -p "$OUT/work" "$OUT/QC"; W="$OUT/work"; LOG="$OUT/${p}_rsfslprep.log"
JSON="${BOLD%.nii.gz}"; JSON="${JSON%.nii}.json"
exec > >(tee "$LOG") 2>&1
echo "============ rsfmri_fslprep (DPARSF-match)  $p  $(date) ============"
echo "DUMMY=$DUMMY STC=$STC/$STCREF COMPCOR=$COMPCOR POLY=$POLY thr=$THR VOX=${VOX}mm FWHM=$FWHM band=${HPF}-${LPF}Hz GSR=$GSR"

TR="$(python3 -c "import json;print(json.load(open('$JSON'))['RepetitionTime'])" 2>/dev/null)"
[ -z "$TR" ] && TR="$(fslval "$BOLD" pixdim4)"; echo "TR = $TR s"

# 1. drop dummies
nvol=$(fslval "$BOLD" dim4); fslroi "$BOLD" "$W/func" "$DUMMY" $((nvol-DUMMY))
echo "[1] dropped $DUMMY dummies -> $((nvol-DUMMY)) volumes"

# 2. slice timing FIRST (DPARSF order: STC before realign; ref = last slice, global shift only)
if [ "$STC" = "1" ] && [ -f "$JSON" ] && python3 -c "import json,sys;sys.exit(0 if json.load(open('$JSON')).get('SliceTiming') else 1)" 2>/dev/null; then
  python3 -c "import json;TR=float($TR);st=json.load(open('$JSON'))['SliceTiming'];ref=(len(st)-1) if '$STCREF'=='last' else None;tref=st[ref] if ref is not None else TR/2.0;open('$W/tcustom.txt','w').write('\n'.join('%.6f'%((tref-t)/TR) for t in st)+'\n')"
  slicetimer -i "$W/func" -o "$W/func_st" --repeat="$TR" --tcustom="$W/tcustom.txt"
  echo "[2] slice-timing corrected (ref=$STCREF)"; STC_DONE="yes (ref=$STCREF)"
else
  imcp "$W/func" "$W/func_st"; echo "[2] slice-timing SKIPPED"; STC_DONE="no (skipped: STC=0, or no SliceTiming in the JSON sidecar)"
fi

# 3. motion correction (on slice-timed data) -> realigned series + motion params + mean
mcflirt -in "$W/func_st" -out "$W/func_mc" -meanvol -plots -rmsrel -rmsabs
echo "[3] MCFLIRT done"

# 4. functional brain extraction; brain-mask the realigned+slice-timed series
bet "$W/func_mc_mean_reg" "$W/func_brain" -R -f 0.3 -m
[ -f "$W/func_brain_mask.nii.gz" ] || { echo "ERROR: functional BET failed"; exit 1; }
fslmaths "$W/func_mc" -mas "$W/func_brain_mask" "$W/func_bet"
echo "[4] BET functional"

# 5. grand-mean scaling to 10000
gm=$(fslstats "$W/func_bet" -k "$W/func_brain_mask" -M)
scale=$(awk -v g="$gm" "BEGIN{print 10000/g}")
fslmaths "$W/func_bet" -mul "$scale" "$W/func_gms"
echo "[5] grand-mean scaled (x$scale)"

# 6. fsl_anat (resumable)
ANAT="$OUT/${p}_T1.anat"
if [ -f "$ANAT/T1_to_MNI_nonlin_field.nii.gz" ] && [ -f "$ANAT/T1_fast_pve_2.nii.gz" ]; then echo "[6] fsl_anat present -> skip"
else rm -rf "$ANAT"; fsl_anat -i "$T1" -o "$OUT/${p}_T1" --nosubcortseg --clobber; echo "[6] fsl_anat done"; fi
T1B="$ANAT/T1_biascorr_brain"; T1H="$ANAT/T1_biascorr"; WARP="$ANAT/T1_to_MNI_nonlin_field"

# 7. BBR func -> T1
fslmaths "$ANAT/T1_fast_pve_2" -thr 0.5 -bin "$W/wmseg"
epi_reg --epi="$W/func_brain" --t1="$T1H" --t1brain="$T1B" --wmseg="$W/wmseg" --out="$W/func2t1" >"$W/epi_reg.log" 2>&1
[ -f "$W/func2t1.mat" ] || { echo "ERROR: epi_reg (BBR func->T1) failed - see $W/epi_reg.log"; exit 1; }
convert_xfm -omat "$W/t12func.mat" -inverse "$W/func2t1.mat"
echo "[7] epi_reg (BBR) func->T1"

# 8. nuisance regressors (NATIVE space): trend + Friston-24 + WM/CSF (aCompCor or mean)
REGS=()
# WM/CSF masks (thr 0.99) -> func space
for t in 2:WM 0:CSF; do idx=${t%%:*}; nm=${t##*:}
  fslmaths "$ANAT/T1_fast_pve_${idx}" -thr "$THR" -bin "$W/${nm}_t1"
  flirt -in "$W/${nm}_t1" -ref "$W/func_brain" -applyxfm -init "$W/t12func.mat" -interp nearestneighbour -out "$W/${nm}_func"
done
if [ "$COMPCOR" -gt 0 ] 2>/dev/null; then
  PYTHONPATH="$USPY" python3 "$HERE/acompcor.py" "$W/func_gms" "$W/WM_func"  "$COMPCOR" "$W/wm_pc.txt"
  PYTHONPATH="$USPY" python3 "$HERE/acompcor.py" "$W/func_gms" "$W/CSF_func" "$COMPCOR" "$W/csf_pc.txt"
  REGS+=("$W/wm_pc.txt" "$W/csf_pc.txt"); nuis="WM aCompCor($COMPCOR)+CSF aCompCor($COMPCOR)"
else
  fslmeants -i "$W/func_gms" -m "$W/WM_func"  -o "$W/wm_pc.txt"
  fslmeants -i "$W/func_gms" -m "$W/CSF_func" -o "$W/csf_pc.txt"
  REGS+=("$W/wm_pc.txt" "$W/csf_pc.txt"); nuis="WM mean+CSF mean"
fi
# Friston-24 motion
python3 - "$W/func_mc.par" "$W/motion24.txt" <<'PY'
import sys
P=[[float(x) for x in l.split()] for l in open(sys.argv[1]) if l.strip()]
n=len(P);k=len(P[0]);d=[[0.0]*k]+[[P[i][j]-P[i-1][j] for j in range(k)] for i in range(1,n)]
open(sys.argv[2],"w").write("\n".join(" ".join("%.6f"%v for v in P[i]+d[i]+[x*x for x in P[i]]+[x*x for x in d[i]]) for i in range(n))+"\n")
PY
REGS=("$W/motion24.txt" "${REGS[@]}")
# linear detrend regressor
if [ "$POLY" = "1" ]; then python3 -c "T=$((nvol-DUMMY));open('$W/trend.txt','w').write('\n'.join('%.6f'%(-1+2*i/(T-1)) for i in range(T))+'\n')"; REGS+=("$W/trend.txt"); fi
# global signal (optional)
if [ "$GSR" = "1" ]; then fslmeants -i "$W/func_gms" -m "$W/func_brain_mask" -o "$W/gs.txt"; REGS+=("$W/gs.txt"); fi
paste -d" " "${REGS[@]}" > "$W/confounds.txt"
ncol=$(awk "NR==1{print NF}" "$W/confounds.txt")
Text2Vest "$W/confounds.txt" "$W/confounds.mat"
echo "[8] confounds: $ncol regressors (Friston-24 + $nuis$([ "$POLY" = 1 ] && echo " + linear trend")$([ "$GSR" = 1 ] && echo " + GSR"))"

# 9. GLM denoise
fsl_glm -i "$W/func_gms" -d "$W/confounds.mat" --demean --out_res="$W/func_clean"
echo "[9] nuisance regression done"

# 10. normalize -> MNI on the SPM/DPABI bounding-box grid
#     bbox [-90 -126 -72]..[90 90 108] @ VOX mm -> 61x73x61 at 3mm (matches SPM/DPABI)
PYTHONPATH="$USPY" python3 - "$VOX" "$W/MNIref.nii.gz" <<'PY'
import sys, numpy as np, nibabel as nib
v=float(sys.argv[1]); mn=np.array([-90.,-126,-72]); mx=np.array([90.,90,108])
dim=np.round((mx-mn)/v+1).astype(int)
aff=np.array([[-v,0,0,90.],[0,v,0,-126.],[0,0,v,-72.],[0,0,0,1.]])
nib.save(nib.Nifti1Image(np.zeros(dim,np.float32),aff), sys.argv[2])
PY
flirt -in "$MNIMASK" -ref "$W/MNIref" -applyxfm -usesqform -interp nearestneighbour -out "$W/MNIref_mask"  >/dev/null 2>&1
flirt -in "$MNIB"    -ref "$W/MNIref" -applyxfm -usesqform -interp trilinear        -out "$W/MNIref_brain" >/dev/null 2>&1
applywarp -i "$W/func_clean" -r "$W/MNIref" -w "$WARP" --premat="$W/func2t1.mat" --interp=trilinear -o "$W/func_mni"
fslmaths "$W/func_mni" -mas "$W/MNIref_mask" "$W/func_mni"
echo "[10] normalized to MNI ${VOX}mm on SPM/DPABI grid ($(fslval "$W/MNIref" dim1)x$(fslval "$W/MNIref" dim2)x$(fslval "$W/MNIref" dim3))"

# 11. band-pass (after normalize)
hp=$(awk -v f="$HPF" -v tr="$TR" "BEGIN{print 1/(2*f*tr)}"); lp=$(awk -v f="$LPF" -v tr="$TR" "BEGIN{print 1/(2*f*tr)}")
fslmaths "$W/func_mni" -Tmean "$W/tmean"
fslmaths "$W/func_mni" -bptf "$hp" "$lp" -add "$W/tmean" -mas "$W/MNIref_mask" "$W/func_filt"
echo "[11] band-pass ${HPF}-${LPF}Hz"

# 12. smoothing (off by default)
if awk "BEGIN{exit !($FWHM>0)}"; then
  sig=$(awk -v f="$FWHM" "BEGIN{print f/2.354820045}")
  fslmaths "$W/func_filt" -kernel gauss "$sig" -fmean "$OUT/${p}_preproc_bold_mni"
  echo "[12] smoothed FWHM=${FWHM}mm"
else
  imcp "$W/func_filt" "$OUT/${p}_preproc_bold_mni"; echo "[12] no smoothing (DPARSF-match)"
fi
[ -f "$OUT/${p}_preproc_bold_mni.nii.gz" ] || { echo "ERROR: final output not produced"; exit 1; }

cp "$W/confounds.txt" "$OUT/${p}_confounds.txt"; cp "$W/func_mc.par" "$OUT/${p}_motion.par"

# ---- QC: framewise displacement (Power) + plots + registration montage ----
read mFD xFD n02 n05 < <(python3 - "$W/func_mc.par" "$OUT/QC/${p}_FD.txt" <<'PY'
import sys
P=[[float(x) for x in l.split()] for l in open(sys.argv[1]) if l.strip()]
fd=[0.0]+[50*sum(abs(P[i][j]-P[i-1][j]) for j in range(3))+sum(abs(P[i][j]-P[i-1][j]) for j in range(3,6)) for i in range(1,len(P))]
open(sys.argv[2],"w").write("\n".join("%.5f"%x for x in fd)+"\n")
print("%.4f %.4f %d %d"%(sum(fd)/len(fd),max(fd),sum(x>0.2 for x in fd),sum(x>0.5 for x in fd)))
PY
)
echo "[QC] mean FD=$mFD mm  max FD=$xFD mm  vols FD>0.2=$n02  FD>0.5=$n05"
fsl_tsplot -i "$OUT/${p}_motion.par" -t "rotations(rad) & translations(mm)" -o "$OUT/QC/${p}_motion.png" 2>/dev/null
fsl_tsplot -i "$OUT/QC/${p}_FD.txt"  -t "framewise displacement (mm)"       -o "$OUT/QC/${p}_FD.png" 2>/dev/null
# registration QC from a REAL-intensity EPI (mean functional warped to MNI),
# not the mean-centred output (whose temporal mean is ~0 and useless for overlay)
applywarp -i "$W/func_brain" -r "$W/MNIref" -w "$WARP" --premat="$W/func2t1.mat" --interp=trilinear -o "$W/exfunc_mni" 2>/dev/null
( cd "$OUT/QC"; slicer "$W/exfunc_mni" "$W/MNIref_brain" -a "_r1.png"; slicer "$W/MNIref_brain" "$W/exfunc_mni" -a "_r2.png"
  pngappend _r1.png - _r2.png "${p}_reg2mni.png"; rm -f _r1.png _r2.png )

# ---- machine-readable QC summary (all key info, in the output folder) ----
GRID="$(fslval "$W/MNIref" dim1)x$(fslval "$W/MNIref" dim2)x$(fslval "$W/MNIref" dim3)"
cat > "$OUT/${p}_QC_summary.txt" <<EOF
subject              : $p
TR_s                 : $TR
n_volumes            : $((nvol-DUMMY))
dummies_dropped      : $DUMMY
slice_timing         : $STC_DONE
motion_correction    : MCFLIRT 6-DOF
mean_FD_mm           : $mFD
max_FD_mm            : $xFD
vols_FD_gt_0.2mm     : $n02
vols_FD_gt_0.5mm     : $n05
nuisance_regressors  : $ncol ($nuis + Friston-24$([ "$POLY" = 1 ] && echo " + linear trend")$([ "$GSR" = 1 ] && echo " + GSR"))
bandpass_Hz          : ${HPF}-${LPF}
coregistration       : BBR (epi_reg, func->T1)
normalization        : MNI ${VOX}mm SPM-bbox grid ($GRID)
smoothing_FWHM_mm    : $FWHM
output_4D            : ${p}_preproc_bold_mni.nii.gz
EOF
echo "[QC] summary -> ${p}_QC_summary.txt"

# ---- optional cleanup of intermediates (keep compact warp coefficients) ----
if [ "${CLEAN:-0}" = "1" ]; then
  imcp "$ANAT/T1_to_MNI_nonlin_coeff" "$OUT/${p}_T1_warpcoeff" 2>/dev/null
  rm -rf "$W" "$ANAT"
  echo "[QC] intermediates removed (CLEAN=1; kept ${p}_T1_warpcoeff)"
fi

echo "============ DONE $p $(date) ============"
echo "Output dir: $OUT"
echo "  preproc 4D : ${p}_preproc_bold_mni.nii.gz  (MNI ${VOX}mm ${GRID}, ${HPF}-${LPF}Hz, $([ "$FWHM" = 0 ] && echo unsmoothed || echo FWHM${FWHM}mm))"
echo "  confounds  : ${p}_confounds.txt   motion: ${p}_motion.par   summary: ${p}_QC_summary.txt"
echo "  QC images  : QC/${p}_{motion,FD,reg2mni}.png + QC/${p}_FD.txt"
