#!/usr/bin/env python3
"""acompcor.py <func4d> <mask> <npc> <out.txt>
Anatomical CompCor: top-<npc> principal components of the (detrended, z-scored)
voxel time series within <mask>. Writes a T x npc text matrix.
"""
import sys, os, numpy as np, nibabel as nib

def resolve(f):                                  # accept FSL-style names w/o extension
    for c in (f, f + ".nii.gz", f + ".nii"):
        if os.path.exists(c): return c
    raise FileNotFoundError(f)

func, mask, npc, out = resolve(sys.argv[1]), resolve(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
d = nib.load(func).get_fdata()                  # X,Y,Z,T
m = nib.load(mask).get_fdata() > 0
ts = d[m].T                                      # T x V
# remove constant + linear trend per voxel
T = ts.shape[0]
t = np.linspace(-1, 1, T)
A = np.vstack([np.ones(T), t]).T
ts = ts - A @ np.linalg.lstsq(A, ts, rcond=None)[0]
# z-score voxels, drop zero-variance
sd = ts.std(0)
ts = ts[:, sd > 0] / sd[sd > 0]
# PCA via SVD -> temporal components (left singular vectors)
U, S, _ = np.linalg.svd(ts, full_matrices=False)
pcs = U[:, :npc]
np.savetxt(out, pcs, fmt="%.6f")
ev = (S[:npc] ** 2 / (S ** 2).sum() * 100)
print(f"aCompCor {mask.split('/')[-1]}: {ts.shape[1]} voxels, {npc} PCs, "
      f"var%={np.round(ev,1).tolist()}")
