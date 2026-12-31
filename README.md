# brainprobe-preproc

Web page of the tool: <https://precisionpsychiatry.org/tools/mri-preprocessing/> (Laboratory of Precision Psychiatry, National Yang Ming Chiao Tung University and Taipei Veterans General Hospital)

Preprocessing of structural T1 and resting-state fMRI exactly as used for the **BrainProbe version-3** brain-age
models, packaged so that it can be run anywhere: one command, a slim container recipe, and a check that tells you
whether your environment reproduces v3.

- **T1** → modulated grey-matter map in MNI152 2 mm (`<ID>_mwc1_GM.nii.gz`, 91 × 109 × 91), plus white matter,
  CSF, native segmentations, the normalised T1, a compact warp and QC.
- **Resting-state BOLD** → preprocessed 4-D series in MNI 3 mm (`<ID>_preproc_bold_mni.nii.gz`, 61 × 73 × 61),
  plus confounds, motion, framewise displacement and QC.

All processing is FSL (no SPM, no MATLAB). Version 3.1 changes no processing step; see [CHANGELOG.md](CHANGELOG.md).

## Processing steps

**T1** (`pipelines/t1/t1fslprep.sh`): `fsl_anat` (reorientation, cropping, bias correction, brain extraction,
FAST segmentation, FLIRT + FNIRT registration to MNI152; no subcortical segmentation) → tissue maps warped to
MNI152 2 mm → Jacobian modulation (SPM-style mwc1/mwc2/mwc3) → QC montage and tissue volumes.

**Resting state** (`pipelines/rest/rsfmri_fslprep.sh`, run per subject by `rsfmri_batch.sh`): drop 5 volumes →
slice-timing correction (from the JSON sidecar; reference = last slice) → MCFLIRT → brain extraction → grand-mean
scaling to 10000 → boundary-based registration to the subject's T1 → regression in native space of 24 motion
parameters, 5 white-matter and 5 CSF CompCor components and a linear trend → normalisation to MNI 3 mm →
band-pass 0.01–0.10 Hz. No smoothing, no scrubbing, no global-signal regression.

Full documentation of each pipeline: [docs/t1_pipeline.md](docs/t1_pipeline.md),
[docs/rest_pipeline.md](docs/rest_pipeline.md).

## Requirements

- x86-64 CPU with AVX2 (any Intel or AMD CPU since about 2013), Linux, or Windows with WSL2.
- Docker **or** Apptainer/Singularity to build the container (recommended), or a native FSL 6.0.7.22 install.
- About 4 GB of RAM per subject processed in parallel. The image is about 0.5 GB as an Apptainer `.sif`
  (the slim FSL environment is 131 packages, 0.8 GB installed, instead of 711 packages and 10 GB).
- Time per subject (Intel i7-10700KF): T1 about 15 min; resting state about 18 min (it runs its own
  `fsl_anat`). Subjects run in parallel (`-j`).

## Quick start

Build the image once (FSL is downloaded from FSL's servers during the build; read [NOTICE-FSL.md](NOTICE-FSL.md)):

```bash
git clone https://github.com/accyang/brainprobe-preproc.git && cd brainprobe-preproc
# Docker
docker build -f container/Dockerfile -t brainprobe-preproc:3.1.0 .
# or Apptainer (HPC, or Linux/WSL without Docker)
apptainer build brainprobe-preproc_3.1.0.sif container/brainprobe-preproc.def
```

The build downloads the FSL packages one at a time with retries and md5 checks, because FSL's package server
drops many connections on some networks; expect 10 to 30 minutes. To download them beforehand (for example for
a build node without internet access, or for several builds), fetch them once and mount them into the
Apptainer build:

```bash
bash container/fetch_packages.sh ~/bp_pkgcache
apptainer build --bind ~/bp_pkgcache:/pkgcache brainprobe-preproc_3.1.0.sif container/brainprobe-preproc.def
```

Run it on a BIDS dataset or a v3-layout folder:

```bash
# Docker (files are written as your own user)
docker run --rm --user "$(id -u):$(id -g)" -v /path/to/bids:/in:ro -v /path/to/out:/out \
  brainprobe-preproc:3.1.0 /in /out
# Apptainer (add -B /path if the data are outside your home folder)
apptainer run -B /path brainprobe-preproc_3.1.0.sif /path/to/bids /path/to/out
```

Useful options: `--participant 01,02`, `--t1-only`, `--rest-only`, `-j N` (subjects in parallel), `-n` (dry run).
Run `brainprobe-prep --help` for all of them. Re-running the same command resumes and skips finished subjects.

Check an environment without processing anything:

```bash
docker run --rm --entrypoint brainprobe-preflight brainprobe-preproc:3.1.0
apptainer exec brainprobe-preproc_3.1.0.sif brainprobe-preflight
```

## Inputs

**BIDS**: `sub-<label>[/ses-<label>]/anat/*_T1w.nii[.gz]` and `func/*task-rest*_bold.nii[.gz]` with its `.json`
sidecar (a dataset-level `task-rest_bold.json` is used if there is no subject-level one). The subject ID becomes
`sub-<label>` or `sub-<label>_ses-<label>`. If there are several T1w images or resting-state runs, the first in
alphabetical order is used and a note is printed.

**v3 layout**:

```
T1Img/<ID>/<ID>.nii.gz
FunImg/<ID>/<ID>_resting.nii.gz
FunImg/<ID>/<ID>_resting.json
```

To create it from DICOM with the v3 conversion rule (dcm2niix, keep the largest image and its sidecar):

```bash
brainprobe-dcm2nii t1   /dicom/<T1 series>   <ID> /path/to/v3root
brainprobe-dcm2nii rest /dicom/<rest series> <ID> /path/to/v3root
```

**Check the sidecar.** Repetition time and slice timing are read from the BOLD `.json`. Without it the TR comes
from the image header and slice-timing correction is skipped; `slice_timing` in the QC summary then says so.
No spaces are allowed in file or folder names.

## Outputs

```
<out>/T1/<ID>/<ID>_mwc1_GM.nii.gz        grey matter (input of the v3 GM model)
             <ID>_mwc2_WM, _mwc3_CSF, _wc1-3, _c1-3, _wT1, _warpcoeff, _fslproc.log, QC/
<out>/Rest/<ID>/<ID>_preproc_bold_mni.nii.gz   preprocessed BOLD
             <ID>_confounds.txt, _motion.par, _QC_summary.txt, _rsfslprep.log, QC/
<out>/brainprobe_prep_summary.tsv        per subject: outputs present, TR, slice timing, mean/max FD
<out>/brainprobe_prep_provenance.txt     versions, settings and script checksums of the run
<out>/inputs/                            staged inputs (keep them to resume)
```

Look at `QC/<ID>_QC.png` (T1), `QC/<ID>_reg2mni.png` and the framewise displacement in the summary table.

## Reproducing BrainProbe v3

Nonlinear registration (FNIRT) can give numerically different results on a different machine or FSL build, so
"same scripts" is not the same as "same output". The container recipe was built to remove that difference:

- the FSL packages are the md5-pinned subset of the v3 FSL 6.0.7.22 install that these pipelines use
  (`container/fsl_slim_explicit.txt`);
- Python, numpy, nibabel and dcm2niix are the v3 versions;
- `OPENBLAS_CORETYPE=Haswell` fixes the numerical kernels to those of the v3 workstation.

The slim package set was taken from traced v3 runs: every FSL file the two pipelines executed, opened or tested,
plus the packages those depend on.

**Verification (19 December 2026).** An image built from this recipe (Apptainer 1.4.5, WSL2, Intel i7-10700KF)
re-processed two subjects from their raw images and reproduced the stored BrainProbe v3 outputs **byte for byte**:
T1 mwc1/mwc2/mwc3, the preprocessed 4-D BOLD, the confound table, the motion parameters, the framewise
displacement and the processing-step log, 16 of 16 comparisons identical. One subject had no BOLD sidecar
(slice timing skipped), the other had one (slice timing applied). The reference subjects belong to a research
cohort and cannot be shared.

A native install will usually be close but not identical; `brainprobe-preflight` lists every difference from the
v3 environment, and `tests/compare_outputs.py` compares two output folders voxel by voxel.

## Not included

The steps after preprocessing (BOLD amplitude and functional-connectivity-density maps) and the BrainProbe models
themselves. Preprocessing data the same way does not by itself make other scanners' data comparable with the v3
models: scanner and site effects remain.

## Licence

The BrainProbe scripts in this repository are licensed under the
[PolyForm Noncommercial License 1.0.0](LICENSE): free for any non-commercial purpose, including use by
universities, hospitals and other public research or health organisations. The copyright holders are National
Yang Ming Chiao Tung University and Taipei Veterans General Hospital; commercial use needs a separate licence
from them. Copies must keep the licence and its `Required Notice:` line.
FSL keeps its own non-commercial licence and is not distributed here; see [NOTICE-FSL.md](NOTICE-FSL.md).

## Citation

See [CITATION.cff](CITATION.cff). Please also cite FSL (Jenkinson et al., *NeuroImage* 2012).
