# rsfmri_fslprep — Resting-State fMRI Preprocessing with FSL

A self-contained **FSL** resting-state fMRI pipeline whose defaults are **matched to the
DPARSF / DPABI** protocol. It takes a 4-D BOLD `.nii` (+ a T1) and produces a
preprocessed 4-D image in MNI space on the **SPM/DPABI grid (61×73×61 @ 3 mm)**, plus
motion / framewise-displacement / confound / QC outputs — for **one subject** or an
**entire folder tree**.

- Single subject: [`rsfmri_fslprep.sh`](rsfmri_fslprep.sh)
- Batch over folders: [`rsfmri_batch.sh`](rsfmri_batch.sh)
- Helpers: [`acompcor.py`](acompcor.py) (anatomical CompCor), [`compare_to_dpabi.py`](compare_to_dpabi.py)
- Requires: **FSL 6.x** (`FSLDIR` set) + Python 3 with `numpy`, `nibabel`
  (`pip install --user nibabel numpy`)

> Not a replacement for fMRIPrep/HALFpipe; it is a transparent, FSL-only RS pipeline
> deliberately parameter-matched to DPARSF so results are comparable across toolboxes.

---

## 1. Pipeline (DPARSF-matched defaults)

| # | Step | Tool | Detail |
|---|------|------|--------|
| 1 | Drop dummy volumes | `fslroi` | first **5** volumes |
| 2 | Slice-timing | `slicetimer` | custom timings from the JSON sidecar, **reference = last slice** (DPARSF order: before realign) |
| 3 | Motion correction | `MCFLIRT` | 6-DOF, on the slice-timed data, registered to the mean volume |
| 4 | Brain extraction | `BET` | on the mean functional → brain mask |
| 5 | Grand-mean scaling | `fslmaths` | global mean → 10000 |
| 6 | T1: brain + seg + warp | `fsl_anat` | reorient → bias → BET → FAST → **FNIRT** to MNI |
| 7 | Coregistration | `epi_reg` | **BBR** func → T1 |
| 8 | Nuisance regressors *(native space)* | `acompcor.py`, `fslmeants` | **Friston-24** motion + **WM aCompCor (5 PC)** + **CSF aCompCor (5 PC)** (tissue thr 0.99) + **linear trend** |
| 9 | Denoising | `fsl_glm` | GLM residuals |
| 10 | Normalization | `applywarp` | func → MNI on **SPM bounding-box grid** `[-90 -126 -72]…[90 90 108]`, **3 mm** (61×73×61) |
| 11 | Band-pass *(after normalize)* | `fslmaths -bptf` | **0.01–0.10 Hz**, mean added back |
| 12 | Smoothing | — | **off** by default (suits atlas/ROI FC) |
| QC | FD + plots + montage + summary | `fsl_tsplot`, `slicer` | see Outputs |

FAST/sub-cortical (FIRST) segmentation is skipped (`--nosubcortseg`) for speed.

---

## 2. Outputs (written in the BOLD's folder; prefix `<p>` = BOLD basename)

```
<p>_preproc_bold_mni.nii.gz   preprocessed 4-D BOLD, MNI 3 mm, 61×73×61 (denoised, band-passed)
<p>_confounds.txt             nuisance design actually regressed (T × 35: 24 motion + 5 WM + 5 CSF + trend)
<p>_motion.par                MCFLIRT 6 motion parameters (rot rad, trans mm)
<p>_QC_summary.txt            human/machine-readable summary (TR, #vols, mean/max FD, regressors, grid, …)
<p>_rsfslprep.log             full processing log
QC/<p>_FD.txt                 framewise displacement (Power) per volume
QC/<p>_FD.png                 FD time-course plot
QC/<p>_motion.png             rotations/translations plot
QC/<p>_reg2mni.png            func↔MNI registration montage (sanity check)
```
`<p>_QC_summary.txt` reports **mean/max framewise displacement** and the count of volumes
exceeding 0.2 / 0.5 mm — the key motion-QC numbers for accept/exclude decisions.
The batch driver also writes a cohort table `_rsfmri_QC_summary.csv`.

---

## 3. Usage

### Single subject
```bash
rsfmri_fslprep.sh <bold.nii[.gz]> <T1.nii[.gz]> [out_dir]
# reads <bold>.json (RepetitionTime + SliceTiming) if present; else TR from header, STC skipped
```

### Batch (a folder of subjects)
```bash
rsfmri_batch.sh [-n] <FUNC_DIR> <T1_DIR> [NPAR]
```
- Finds every **4-D** BOLD under `FUNC_DIR` (3-D images and intermediates excluded).
- Subject ID = BOLD filename with a trailing run/modality token stripped
  (`_resting`/`_rest`/`_bold`/`_func`, configurable via `BOLDSTRIP`).
- Pairs each BOLD with the first **raw** T1 under `T1_DIR` whose path contains that ID.
- Runs `NPAR` subjects in parallel, **staged on a fast disk**, **resumable**; results land
  next to each BOLD.
- **`-n` = dry run**: print the BOLD↔T1 pairing table without processing — *always preview first*.

### Options (env vars; defaults shown = DPARSF-match)
| Var | Default | Meaning |
|---|---|---|
| `DUMMY` | 5 | dummy volumes dropped |
| `STC` / `STCREF` | 1 / last | slice-timing on; reference slice |
| `COMPCOR` | 5 | aCompCor PCs per tissue (`0` → use mean WM/CSF instead) |
| `POLY` | 1 | add linear detrend regressor |
| `THR` | 0.99 | WM/CSF tissue-mask threshold |
| `VOX` | 3 | MNI output voxel size (mm) — grid auto-sizes to SPM bbox |
| `FWHM` | 0 | spatial smoothing FWHM (mm); `0` = none |
| `HPF` / `LPF` | 0.01 / 0.10 | band-pass cut-offs (Hz) |
| `GSR` | 0 | add global-signal regressor |
| `CLEAN` | 0 | (single) delete intermediates after success, keep warp coeff |
| `NPAR` | 4 | (batch) subjects in parallel |
| `STAGE_ROOT` | `~/rsfmri_stage` | (batch) fast-disk scratch |

### Examples
```bash
# one subject
rsfmri_fslprep.sh /data/FunImg/S01/S01_resting.nii.gz /data/T1Img/S01/S01.nii.gz

# preview a whole study, then run 4-up
rsfmri_batch.sh -n /data/study /data/study
rsfmri_batch.sh    /data/study /data/study 4

# add 6 mm smoothing and global signal regression
FWHM=6 GSR=1 rsfmri_fslprep.sh bold.nii T1.nii
```
Long runs detached (survive a closed WSL session):
```bash
wsl.exe -e bash -lc 'setsid bash /path/rsfmri_batch.sh /data/study /data/study 4 \
   > ~/rsbatch.out 2>&1 < /dev/null & disown; echo started'
```

---

## 4. Comparison with DPARSF / DPABI

This pipeline mirrors the DPABI `PPL_add_template` resting-state protocol (TR 2.5 s,
200 vol, 43 slices, AAL-FC endpoint). **Everything substantive is matched**; the
remaining differences are the software engine and the (intentionally excluded) FC endpoint.

| Step | DPARSF / DPABI (SPM) | rsfmri_fslprep (FSL) | Match |
|---|---|---|---|
| Drop first timepoints | 5 | 5 | ✅ |
| Slice timing | SPM, ref = last slice | `slicetimer`, ref = last slice | ✅ |
| Motion correction | SPM Realign, 6-DOF | MCFLIRT, 6-DOF | ✅ |
| Func ↔ T1 | coregister (T1→func) | BBR `epi_reg` (func→T1) | ✅ equivalent |
| Tissue segmentation | SPM new-segment | FSL FAST (`fsl_anat`) | ✅ |
| Nuisance — motion | Friston-24 | Friston-24 | ✅ |
| Nuisance — WM | aCompCor 5 PC, thr 0.99 | aCompCor 5 PC, thr 0.99 | ✅ |
| Nuisance — CSF | aCompCor 5 PC, thr 0.99 | aCompCor 5 PC, thr 0.99 | ✅ |
| Nuisance — detrend | polynomial trend (1) | linear trend | ✅ |
| Nuisance — space/timing | native, after realign | native, after realign | ✅ |
| Global signal (GSR) | off | off | ✅ |
| Normalization | EPI→MNI via T1, **3 mm** | func→T1→MNI (FNIRT), **3 mm** | ✅ (engine differs) |
| Output grid | **61×73×61**, SPM bbox | **61×73×61**, same sform | ✅ identical grid |
| Temporal filter | 0.01–0.1 Hz, after normalize | 0.01–0.1 Hz, after normalize | ✅ |
| Smoothing | off | off | ✅ |
| Scrubbing | off (FD 0.2 configured) | off (FD reported in QC) | ✅ |
| Registration engine | SPM unified segmentation | FSL FNIRT + BBR | ⚠️ inherent |
| Endpoint | AAL ROI-to-ROI FC matrix | preprocessed BOLD | ⚠️ by design |

### Empirical agreement (one example subject, on the identical 61×73×61 grid)
`compare_to_dpabi.py` against DPABI's `FunImgARCWF/Filtered_4DVolume.nii`:

| Metric | Value | Note |
|---|---|---|
| ALFF (std-over-time) spatial r | **0.53** | confirms co-registration & amplitude agreement |
| voxelwise temporal r | median **0.21** | typical for SPM↔FSL (sub-voxel registration differences) |
| PCC/DMN seed-FC spatial r | **0.30** | modest — see caveats |

**Interpretation.** The pipelines are *parameter-equivalent* and spatially consistent, but
voxel-level/timeseries agreement is modest — expected because (a) SPM vs FSL normalization
differ by 1–2 mm, which strongly decorrelates high-pass-filtered RS time series, and (b)
the example subject moved a lot (high-motion scan), which amplifies divergence (different
realignment → different aCompCor PCs). Cross-toolbox pipelines rarely reproduce each other at
the voxel level even when **group/network** results agree. A fair validation needs several
**low-motion** subjects compared at the **group/network** level, not one high-motion scan.

```bash
# usage: compare two preprocessed 4-D images on the same MNI grid
compare_to_dpabi.py <fsl_preproc_4d> <dpabi_Filtered_4DVolume.nii>
```

---

## 5. Notes & caveats
- **Slice timing** needs a JSON sidecar (`RepetitionTime`, `SliceTiming`). Without one, TR is
  read from the header and STC is skipped. If you reuse slice timing from a matching protocol,
  document the assumption (for RS, the *reference-slice* choice is immaterial — only relative
  inter-slice correction matters).
- **No scrubbing** by default (matching DPABI). For motion-robust analyses add spike
  regressors / censoring; FD is reported per volume to support accept/exclude decisions.
- **FSL ≠ SPM**: outputs are *comparable*, not bit-identical, to DPABI.
- Intermediate `work/` and `<p>_T1.anat/` are kept (resume-friendly); set `CLEAN=1`
  (single) — the batch stages on scratch and copies back only deliverables.
- **Avoid spaces in file/folder names** — FSL tools fail on them.

## 6. Files
| File | Purpose |
|---|---|
| `rsfmri_fslprep.sh` | single-subject pipeline |
| `rsfmri_batch.sh` | batch driver (BOLD↔T1 pairing, parallel, resumable) |
| `acompcor.py` | anatomical CompCor (PCA of WM/CSF voxels) |
| `compare_to_dpabi.py` | FSL-vs-DPABI agreement metrics |
| `README.md` / `README.pdf` | this documentation |
