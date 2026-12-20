# Changelog

## 3.1.0 (20 December 2026)

Packaging release. **The image-processing steps are unchanged from v3**: `t1fslprep.sh`, `rsfmri_batch.sh` and
`acompcor.py` are byte-identical to the v3 production scripts, and `rsfmri_fslprep.sh` differs only in one line
of its text QC summary (below).

Added
- `brainprobe-prep`: one command for BIDS datasets or the v3 `T1Img/` + `FunImg/` layout; stages the inputs,
  runs both pipelines, collects outputs per subject, writes a summary table and a provenance file; resumable.
- `brainprobe-preflight`: checks FSL, the system tools FSL calls silently (`dc`, `bc`, GNU `grep -P`), Python
  packages, dcm2niix, AVX2 and `OPENBLAS_CORETYPE`, and flags any difference from the v3 environment.
- `brainprobe-dcm2nii`: the v3 DICOM conversion rule (dcm2niix, keep the largest image and its sidecar).
- Slim container recipes (Docker and Apptainer): Ubuntu 26.04, the FSL 6.0.7.22 packages the two pipelines
  use (md5-pinned subset of the v3 install), Python 3.14 with numpy 2.4.6 and nibabel 5.4.2, dcm2niix
  v1.0.20260724, `OPENBLAS_CORETYPE=Haswell`.
- `tests/compare_outputs.py`: voxel-level comparison of two runs.
- `container/fetch_packages.sh`: downloads the FSL packages one at a time with retries and md5 checks, because
  FSL's package server drops connections on some networks. The container build runs it before installing from
  the local files; run it beforehand and mount the folder at `/pkgcache` to build without downloading.
- `LICENSE`: PolyForm Noncommercial License 1.0.0.
- Verified: the image reproduces the stored v3 outputs byte for byte on two reference subjects (README).

Changed
- `docs/`: the v3 pipeline documentation as Markdown only; the example subject ID and internal folder paths in
  the examples were replaced with neutral ones.

Fixed
- `rsfmri_fslprep.sh`: `slice_timing` in `<p>_QC_summary.txt` now reports what was done. In v3 it printed
  "yes" whenever `STC=1`, even when slice timing was skipped because the BOLD had no JSON sidecar (the log
  line `[2] slice-timing SKIPPED` was always correct). Images are not affected.

## 3.0 (10 December 2026)

The scripts as run for every image used by the BrainProbe version-3 models (`docs/v3_release_README_20261210.md`).
