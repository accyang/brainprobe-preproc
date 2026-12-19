#!/usr/bin/env python3
"""compare_to_dpabi.py <fsl_4d> <dpabi_4d>
Agreement between two preprocessed RS-fMRI 4D images (assumed same MNI affine)."""
import sys, numpy as np, nibabel as nib

ia = nib.load(sys.argv[1]); ib = nib.load(sys.argv[2])
A = ia.get_fdata().astype(np.float32); B = ib.get_fdata().astype(np.float32)
if not np.allclose(ia.affine, ib.affine, atol=1e-3):
    print("WARN affines differ")
nx, ny, nz = (min(A.shape[i], B.shape[i]) for i in range(3)); nt = min(A.shape[3], B.shape[3])
A = A[:nx,:ny,:nz,:nt]; B = B[:nx,:ny,:nz,:nt]
print(f"region {nx}x{ny}x{nz} x {nt}  (FSL {ia.shape} vs DPABI {ib.shape})")

mA,mB,sA,sB = A.mean(3),B.mean(3),A.std(3),B.std(3)
mask = (sA>1e-6)&(sB>1e-6)&(np.abs(mA)+sA>1e-3)&(np.abs(mB)+sB>1e-3)
print(f"common voxels: {int(mask.sum())}")
print(f"intensity: FSL mean={mA[mask].mean():.1f}  DPABI mean={mB[mask].mean():.3f} "
      f"(DPABI is mean-centered -> mean/tSNR maps not comparable)")

def z(x): return (x-x.mean(-1,keepdims=True))/(x.std(-1,keepdims=True)+1e-9)
a=A[mask]; b=B[mask]
rt=(z(a)*z(b)).mean(1)
def sp(x,y): x=x[mask];y=y[mask]; return float(np.corrcoef(x,y)[0,1])

print(f"\nvoxelwise TEMPORAL r: median={np.median(rt):.3f} mean={rt.mean():.3f} "
      f"%>0.5={100*(rt>0.5).mean():.1f}")
print(f"ALFF (std) spatial r = {sp(sA,sB):.3f}")

# ---- PCC seed-based FC reproducibility (DMN) ----
aff=ia.affine; inv=np.linalg.inv(aff)
def seedmap(D):
    ijk=np.round(inv@np.array([0,-53,26,1]))[:3].astype(int)   # PCC MNI(0,-53,26)
    i,j,k=ijk
    sx,sy,sz=np.ogrid[0:nx,0:ny,0:nz]
    sph=((sx-i)**2+(sy-j)**2+(sz-k)**2)<=4                       # ~2-voxel radius
    seed=D[sph & mask].mean(0)
    seed=(seed-seed.mean())/(seed.std()+1e-9)
    Dm=z(D); fc=np.zeros((nx,ny,nz),np.float32)
    fc[mask]=(Dm[mask]*seed).mean(1)
    return fc
fcA=seedmap(A); fcB=seedmap(B)
print(f"PCC seed-FC map spatial r = {sp(fcA,fcB):.3f}  (DMN connectivity reproducibility)")
