#!/usr/bin/env python3
"""Compare two brainprobe-prep output folders (for example a native install against the container, or a new
build against a reference run) file by file.

    python3 compare_outputs.py <output_A> <output_B>

For every subject present in both: the T1 maps (mwc1/2/3, wc1/2/3, c1/2/3, wT1) and the preprocessed BOLD are
compared as images (shape, affine, data type, identical voxels, maximum absolute difference, correlation); the
confound, motion and framewise-displacement tables as text. Exit code 0 only if everything is identical."""
import glob, os, sys
import numpy as np
import nibabel as nib

A, B = sys.argv[1], sys.argv[2]
IMG_T1 = ["_mwc1_GM", "_mwc2_WM", "_mwc3_CSF", "_wc1_GM", "_wc2_WM", "_wc3_CSF", "_c1_GM", "_c2_WM", "_c3_CSF", "_wT1"]
TXT_RS = ["_confounds.txt", "_motion.par", "QC/{id}_FD.txt"]


def img(a, b):
    x, y = nib.load(a), nib.load(b)
    if x.shape != y.shape:
        return False, f"shape {x.shape} vs {y.shape}"
    same_hdr = np.array_equal(x.affine, y.affine) and x.get_data_dtype() == y.get_data_dtype()
    u, v = np.asarray(x.dataobj), np.asarray(y.dataobj)
    if np.array_equal(u, v) and same_hdr:
        return True, "identical"
    u, v = u.astype(np.float64).ravel(), v.astype(np.float64).ravel()
    r = np.corrcoef(u, v)[0, 1] if u.std() > 0 and v.std() > 0 else float("nan")
    return False, f"header {'same' if same_hdr else 'DIFFERS'}, max|diff| {np.max(np.abs(u - v)):.3g}, r {r:.6f}"


def txt(a, b):
    same = open(a, "rb").read().replace(b"\r", b"") == open(b, "rb").read().replace(b"\r", b"")
    return same, "identical" if same else "text differs"


rows, bad = [], 0
for kind in ["T1", "Rest"]:
    for d in sorted(glob.glob(os.path.join(A, kind, "*"))):
        sid = os.path.basename(d)
        e = os.path.join(B, kind, sid)
        if not os.path.isdir(e):
            continue
        items = []
        if kind == "T1":
            items = [(f"{sid}{s}.nii.gz", img) for s in IMG_T1]
        else:
            items = [(f"{sid}_preproc_bold_mni.nii.gz", img)] + [(t.format(id=sid) if "{id}" in t else sid + t, txt) for t in TXT_RS]
        for name, fn in items:
            a, b = os.path.join(d, name), os.path.join(e, name)
            if not (os.path.exists(a) and os.path.exists(b)):
                continue
            ok, msg = fn(a, b)
            bad += not ok
            rows.append(f"{'OK  ' if ok else 'DIFF'}  {kind}/{sid}/{name}  {msg}")
print("\n".join(rows) if rows else "no subject found in both folders")
print(f"{len(rows)} comparisons, {bad} different")
sys.exit(0 if rows and bad == 0 else 1)
