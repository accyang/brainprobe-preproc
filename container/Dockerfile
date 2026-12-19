# BrainProbe v3 preprocessing (T1 grey matter + resting-state fMRI), slim container.
# Build from the repository root:
#   docker build -f container/Dockerfile -t brainprobe-preproc:3.1.0 .
# FSL is downloaded from FSL's own package servers during the build and remains
# under the FSL licence (non-commercial use; see NOTICE-FSL.md). Do not publish
# the built image unless you comply with that licence.
FROM ubuntu:26.04
COPY . /opt/brainprobe-src
RUN bash /opt/brainprobe-src/container/install.sh /opt/brainprobe-src
ENV FSLDIR=/opt/fsl \
    FSLOUTPUTTYPE=NIFTI_GZ \
    PATH=/opt/brainprobe/bin:/opt/fsl/share/fsl/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    LANG=C.UTF-8 \
    OPENBLAS_CORETYPE=Haswell \
    BRAINPROBE_PREPROC_IMAGE=1
WORKDIR /data
ENTRYPOINT ["/opt/brainprobe/bin/brainprobe-prep"]
CMD ["--help"]
