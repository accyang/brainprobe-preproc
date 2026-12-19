# BrainProbe v3 preprocessing: T1 and resting-state fMRI

Packaged 10 December 2026. These are the scripts, unchanged, that produced every image used by the
BrainProbe version-3 models: the grey-matter map from the T1 image and the preprocessed resting-state BOLD
series. All processing is FSL (no SPM, no MATLAB). Code only: the package holds no images and no
participant data.

## Contents

| Path | What it is |
|---|---|
| `t1fslpreprocessing/t1fslprep.sh` | T1 pipeline (one image or a whole folder) |
| `t1fslpreprocessing/README.md`, `README.pdf` | full T1 documentation |
| `rsfmri_fslprep/rsfmri_fslprep.sh` | resting-state pipeline, one subject |
| `rsfmri_fslprep/rsfmri_batch.sh` | batch driver: pairs each BOLD with its T1, parallel, resumable |
| `rsfmri_fslprep/acompcor.py` | anatomical CompCor helper, called by `rsfmri_fslprep.sh` |
| `rsfmri_fslprep/compare_to_dpabi.py` | optional comparison with a DPABI output |
| `rsfmri_fslprep/README.md`, `README.pdf` | full resting-state documentation |

Keep the three files of `rsfmri_fslprep` in one folder; the scripts call each other by location.

## Requirements

Linux, or Ubuntu under WSL2 on Windows. The versions below are the ones used for v3.

| Software | Version used |
|---|---|
| FSL (with `FSLDIR` set and the MNI152 templates) | 6.0.7.22 |
| dcm2niix | v1.0.20260724 |
| Python 3 with `numpy` and `nibabel` | 3.14.4, numpy 2.4.6, nibabel 5.4.2 |
| Operating system | Ubuntu 26.04 LTS (WSL2) |

Run every script with `bash <script>` from a shell in which FSL is set up
(`source $FSLDIR/etc/fslconf/fsl.sh`).

## The three steps as run for v3

`<ID>` is the case ID. All settings are the script defaults; no option was overridden.

### 1. DICOM to NIfTI

```bash
dcm2niix -z y -b y -f out -o <tmp_dir> <DICOM_series_dir>
```

Run once for the T1 series and once for the resting-state series. Keep the largest `.nii.gz` of each
series together with its `.json` sidecar, and store them as:

```
T1Img/<ID>/<ID>.nii.gz
FunImg/<ID>/<ID>_resting.nii.gz
FunImg/<ID>/<ID>_resting.json
```

The names matter. The T1 pipeline names its output after the input file, and the batch driver finds the
T1 of a BOLD file by stripping `_resting` from its name.

### 2. T1

```bash
bash t1fslpreprocessing/t1fslprep.sh -o <Preprocessed/T1> -s ~/t1stage T1Img/<ID>/<ID>.nii.gz
```

Output used by the v3 grey-matter model: `<Preprocessed/T1>/<ID>/<ID>_mwc1_GM.nii.gz`
(modulated grey matter, MNI152 2 mm, 91 x 109 x 91). About 12 to 18 minutes per subject.

### 3. Resting-state fMRI

```bash
bash rsfmri_fslprep/rsfmri_batch.sh FunImg/<ID> T1Img/<ID> 1
```

The last argument is the number of subjects run in parallel. The result is written beside the BOLD file
as `<ID>_resting_preproc_bold_mni.nii.gz` (MNI 3 mm, 61 x 73 x 61, 195 volumes from a 200-volume scan).
For v3 it is then copied to `Preprocessed/Rest/<ID>/<ID>_preproc_bold_mni.nii.gz`.

Processing order: drop 5 volumes, slice-timing correction, MCFLIRT, brain extraction, grand-mean scaling
to 10000, boundary-based registration to the T1, regression of 24 motion parameters plus 5 white-matter
and 5 CSF components plus a linear trend, normalisation to MNI 3 mm, band-pass 0.01 to 0.10 Hz. No
smoothing, no scrubbing, no global signal regression.

## Points to check

- **Sidecar.** The resting-state script reads `RepetitionTime` and `SliceTiming` from the `.json` file.
  Without the file it takes the TR from the image header and skips slice-timing correction. The line
  `slice_timing` in `<p>_QC_summary.txt` is printed from the option and reads "yes" even then; the
  processing log `<p>_rsfslprep.log` shows what happened (`[2] slice-timing corrected` or `SKIPPED`).
- **Motion.** `<p>_QC_summary.txt` gives mean and maximum framewise displacement and the number of volumes
  above 0.2 and 0.5 mm. Look at `QC/<p>_reg2mni.png` and, for the T1, `QC/<p>_QC.png`.
- **Paths.** No spaces in file or folder names. On WSL, keep the staging folders (`-s` for the T1,
  `STAGE_ROOT` for the batch driver, default `~/rsfmri_stage`) on the Linux file system, not on `/mnt/<drive>`.
- **Reproducibility.** The nonlinear registration (FNIRT) can give numerically different results on a
  different machine or FSL build. To match existing v3 outputs, use the FSL version listed above and
  compare one case that has already been processed before running a batch.
- **Not included.** The steps after preprocessing (BOLD SD and functional connectivity density maps, and
  the v3 models themselves) are not part of this package.
