# FSL notice

The BrainProbe preprocessing scripts call FSL (FMRIB Software Library, University of Oxford). FSL is **not**
part of this repository and is **not** redistributed by it.

- The container recipes (`container/Dockerfile`, `container/brainprobe-preproc.def`) download FSL packages from
  FSL's own package server (and supporting packages from conda-forge) at the moment **you** build the image.
  The md5-pinned list `container/fsl_slim_explicit.txt` only names those packages.
- FSL is licensed by Oxford University Innovation for **non-commercial use only**. The licence text is installed
  with FSL as `$FSLDIR/LICENCE.FSL`; the container build copies it to `/opt/brainprobe/LICENCE.FSL`. By building
  or using an image you accept those terms.
- **Do not publish or pass on a built image** unless you meet the redistribution conditions of the FSL licence
  (among them: no financial return, the licence passed on to the receiver, and all FSL source code included).
  The simplest compliant route is to share this repository and let each user build their own image.
- **Commercial use** of FSL, including use of this pipeline in a product or a paid service, needs a commercial
  licence from Oxford University Innovation (see `LICENCE.FSL` for the contact and reference number), in addition
  to permission under this repository's own licence.

Please also cite FSL when you publish results:
Jenkinson M, Beckmann CF, Behrens TE, Woolrich MW, Smith SM. FSL. *NeuroImage* **62**, 782-790 (2012).
