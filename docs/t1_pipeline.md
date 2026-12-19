# t1fslprep — Standalone T1 Structural Preprocessing (FSL)

A single, self-contained Bash script that takes T1-weighted structural MRI and
produces **SPM-style modulated, MNI-normalised tissue maps** (`mwc1`/`mwc2`/`mwc3`)
together with per-subject **QC** and **tissue-volume** measurements.

It runs on **one image** or auto-discovers and processes an **entire directory tree**
of subjects, in parallel.

- Script: [`t1fslprep.sh`](t1fslprep.sh)
- Requires: **FSL 6.x** (with `FSLDIR` set) on Linux / WSL2
- Tested with: FSL 6.0.7, Ubuntu under WSL2

---

## 1. What it computes

For each subject the script runs FSL's `fsl_anat` and then derives the tissue maps:

| Step | Tool | Purpose |
|------|------|---------|
| Reorient → crop | `fslreorient2std`, `robustfov` | put image in standard orientation, trim neck/FOV |
| Bias-field correction | `FAST` (`-B`) | remove intensity inhomogeneity |
| Brain extraction | `BET` (FNIRT-based) | skull-strip |
| Tissue segmentation | `FAST` | partial-volume maps: CSF / GM / WM |
| Spatial normalisation | `FLIRT` + `FNIRT` | nonlinear registration to **MNI152** |
| Warp to MNI | `applywarp` | bring each tissue map into standard space |
| **Modulation** | `fslmaths -mul <Jacobian>` | scale by the warp Jacobian (volume-preserving) |
| QC | `slicer`, `pngappend` | montage of extraction / segmentation / registration |
| Volumetry | `fslstats` | GM / WM / CSF / TIV in mL |

Sub-cortical segmentation (FIRST) is **skipped** (`--nosubcortseg`) for speed; it is
not needed for voxel-based-morphometry-style tissue maps.

### Tissue / naming convention
FSL `FAST` orders partial-volume maps by intensity, which for a T1 maps directly onto
the SPM convention:

| FSL `FAST` | Tissue | SPM class | Native | Warped (unmod.) | **Modulated** |
|------------|--------|-----------|--------|------------------|----------------|
| `pve_1` | Grey matter  | c1 | `_c1_GM`  | `_wc1_GM`  | **`_mwc1_GM`** |
| `pve_2` | White matter | c2 | `_c2_WM`  | `_wc2_WM`  | **`_mwc2_WM`** |
| `pve_0` | CSF          | c3 | `_c3_CSF` | `_wc3_CSF` | **`_mwc3_CSF`** |

### About "modulation"
Warping a tissue map into standard space changes local volume. **Modulation**
multiplies the warped map by the **Jacobian determinant** of the deformation so that
the *amount* of tissue is preserved — this is what makes `mwc1` suitable for
volumetric VBM. This implementation mirrors the FSL-VBM approach
(`fslvbm_3_proc`: warped tissue × FNIRT `--jout` Jacobian).

> **Note on SPM equivalence.** These are the **FSL/FNIRT analogue** of SPM's
> `mwc1/2/3` — equivalent in *meaning*, not numerically identical (different
> segmentation and registration engines). The absolute integral of a modulated map
> differs from the native tissue volume by a small, **consistent** offset (FNIRT vs.
> MNI152 template); because it is consistent across subjects it does not bias
> group VBM. Use the native `_c1/2/3` maps + `_volumes.csv` for absolute volumetry.

---

## 2. Outputs

Written per subject (prefix `<p>` = input file basename, e.g. `B001`):

```
<p>_mwc1_GM.nii.gz  <p>_mwc2_WM.nii.gz  <p>_mwc3_CSF.nii.gz   modulated, MNI    <- main VBM inputs
<p>_wc1_GM.nii.gz   <p>_wc2_WM.nii.gz   <p>_wc3_CSF.nii.gz    warped, unmodulated
<p>_c1_GM.nii.gz    <p>_c2_WM.nii.gz    <p>_c3_CSF.nii.gz     native-space segmentations
<p>_wT1.nii.gz                                                 bias-corrected T1 in MNI
<p>_warpcoeff.nii.gz                                           compact FNIRT warp (~117 KB)
<p>_fslproc.log                                               per-subject processing log
QC/<p>_QC.png                                                 QC montage (5 rows, see below)
QC/<p>_volumes.csv                                            GM/WM/CSF/TIV volumes (mL)
```

By default outputs are written **next to each input file**. Use `-o DIR` to collect
them under `DIR/<subj>/` instead.

All maps are in **MNI152 2 mm** space (91×109×91) unless you pass `-r 1` (1 mm,
193×229×193 — ~4× the disk and time).

### QC montage rows (`QC/<p>_QC.png`)
1. Brain-extraction mask outline on the bias-corrected T1
2. FAST segmentation boundaries on the T1
3. Subject-in-MNI with MNI template edges overlaid
4. MNI template with subject edges overlaid  *(rows 3–4 = registration check)*
5. Modulated GM (`mwc1`) in MNI with template edges

### `<p>_warpcoeff.nii.gz`
The compact FNIRT coefficient field. From it you can regenerate the full warp,
the Jacobian, or the inverse warp **without re-running `fsl_anat`**:
```bash
# forward field + Jacobian on a chosen reference grid
fnirtfileutils --in=<p>_warpcoeff --ref=$FSLDIR/data/standard/MNI152_T1_2mm --out=field --jac=jac
# inverse warp (MNI -> native), e.g. to pull atlas ROIs into native space
invwarp -w <p>_warpcoeff -o inv_field -r <native_T1>
```

---

## 3. Usage

```
t1fslprep.sh [options] <T1.nii|T1.nii.gz>     # one image
t1fslprep.sh [options] <directory>            # find & process every T1 below it
```

### Options
| Flag | Meaning | Default |
|------|---------|---------|
| `-r 1\|2` | MNI output resolution (mm) | `2` |
| `-j N` | parallel subjects (directory mode) | `8` |
| `-s DIR` | stage to ext4 scratch `DIR`, then copy results back | off (in place) |
| `-o DIR` | write outputs under `DIR/<subj>/` instead of beside inputs | beside input |
| `-p GLOB` | only process inputs whose **filename** matches `GLOB` | all |
| `-k` | keep the full `fsl_anat` workdir (~200 MB/subj) | keep only `warpcoeff` |
| `-n` | dry run — list what would be processed | off |
| `-h` | help | |

### Directory mode — how T1s are found
The script recursively finds every `*.nii` / `*.nii.gz` under the given folder,
**excluding** its own outputs (`*_mwc?_*`, `*_wc?_*`, `*_c?_*`, `*_wT1*`,
`*_warpcoeff*`) and anything inside `*.anat/` workdirs. Each remaining file is treated
as one subject. Narrow the match with `-p` if a folder contains several NIfTIs,
e.g. `-p '*T1*.nii*'`.

### Resume
A subject is **skipped** if its `<p>_mwc1_GM.nii.gz` and `QC/<p>_QC.png` already exist.
Stop and restart freely; only unfinished subjects are (re)processed.

---

## 4. Examples

```bash
# 1) single image, outputs land in the same folder
t1fslprep.sh /data/T1Img/S01/S01.nii

# 2) preview an entire study (no processing)
t1fslprep.sh -n /data/T1Img

# 3) whole study, 8 in parallel, staged on fast disk (recommended for /mnt drives)
t1fslprep.sh -s ~/scratch -j 8 /data/T1Img

# 4) collect outputs in one place at 1 mm, keep full workdirs
t1fslprep.sh -r 1 -k -o ~/derivatives /data/T1Img
```

### Long runs (detached, survives a closed WSL session)
```bash
wsl.exe -e bash -lc 'setsid bash /path/to/brainprobe-preproc/pipelines/t1/t1fslprep.sh \
    -s ~/scratch -j 8 /data/T1Img \
    > ~/t1fslprep.out 2>&1 < /dev/null & disown; echo started'

# monitor
wsl.exe -e bash -lc 'tail -n 20 ~/t1fslprep.out'
```

---

## 5. Performance notes

- Per subject ≈ **12–18 min**, dominated by single-threaded **FNIRT** (and FAST).
- Throughput scales with `-j` until cores/RAM saturate. Rule of thumb:
  `-j` ≈ number of **physical** cores; budget ~2–2.5 GB RAM per job.
  Example: 8-core / 32 GB box → `-j 8`, ~951 subjects in ~28 h.
- **Always use `-s` when inputs are on `/mnt/<drive>` (Windows mount).** The Windows
  filesystem is slow under heavy parallel I/O; staging to native ext4 and copying back
  the small results is markedly faster. Pick a scratch dir with tens of GB free
  (staging is transient: ~0.3–0.5 GB per subject, auto-cleaned).
- Disk for results: ≈ 6–8 MB/subject (2 mm) excluding `.anat`. With `-k`, add
  ~200 MB/subject (or ~80 MB compressed as `<p>.anat.tar.gz`).

---

## 6. Status codes (printed per subject)
`OK` processed · `SKIP` already done · `FAIL` pipeline error (see `<p>_fslproc.log`) ·
`FAIL_COPY` ran but results didn't land · `FAIL_STAGE` couldn't copy input to scratch.
A summary tally is printed at the end; failed subjects are listed by name.

---

## 7. Troubleshooting
- **`FSLDIR not set`** — `source $FSLDIR/etc/fslconf/fsl.sh` (or load your FSL module) first.
- **A subject FAILed** — open its `<p>_fslproc.log`; common causes are a corrupt/oblique
  input or a very poor FOV. Re-run after fixing; finished subjects are skipped.
- **Re-run from scratch for one subject** — delete its outputs (and `.anat/` if kept), then re-run.
- **Check registration** — eyeball `QC/<p>_QC.png` rows 3–4; the brain should fill the
  MNI outline with matching sulcal/gyral edges.
