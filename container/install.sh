#!/bin/bash
###############################################################################
# install.sh - build-time installer shared by the Dockerfile and the Apptainer
# definition. Runs as root inside an ubuntu:26.04 build.
#
#   bash container/install.sh <repository copy inside the build>
#
# Installs, in order:
#   1. system tools the pipelines call outside FSL (bash, gawk, bc, dc, ...)
#   2. Python 3 + numpy 2.4.6 + nibabel 5.4.2 + dcm2niix 1.0.20260724 (pip,
#      the exact versions used for BrainProbe v3)
#   3. the slim FSL 6.0.7.22 environment from the md5-pinned explicit list
#      (packages are downloaded from FSL's and conda-forge's own servers at
#      build time, one at a time with retries; this repository does not
#      redistribute FSL)
#   4. FSL command wrappers in $FSLDIR/share/fsl/bin (as a normal FSL install)
#   5. the BrainProbe scripts in /opt/brainprobe
###############################################################################
set -euo pipefail
SRC="${1:?usage: install.sh <repository dir>}"
FSLDIR=/opt/fsl
MICROMAMBA_URL="https://github.com/mamba-org/micromamba-releases/releases/download/2.1.0-0/micromamba-linux-64"
MICROMAMBA_SHA256="15d4127a9b248907ab99e2804bd86789f1bbd1458d206065c16a9e86c02d6a30"
export DEBIAN_FRONTEND=noninteractive

# 1. system tools -------------------------------------------------------------
apt-get update
apt-get install -y --no-install-recommends \
  bash gawk bc dc coreutils findutils grep sed gzip tar bzip2 \
  ca-certificates curl procps python3 python3-pip
rm -rf /var/lib/apt/lists/*

# 2. Python packages (system python3, as on the v3 workstation) --------------
python3 -m pip install --break-system-packages --no-cache-dir \
  numpy==2.4.6 nibabel==5.4.2 dcm2niix==1.0.20260724

# 3. slim FSL environment -----------------------------------------------------
curl -fsSL --retry 5 -o /usr/local/bin/micromamba "$MICROMAMBA_URL"
echo "$MICROMAMBA_SHA256  /usr/local/bin/micromamba" | sha256sum -c -
chmod 755 /usr/local/bin/micromamba
export MAMBA_ROOT_PREFIX=/opt/micromamba
mkdir -p /opt/micromamba/pkgs
# patient downloads: FSL's server can be slow or drop connections on some networks
cat > /opt/micromamba/.mambarc <<'EOF'
download_threads: 2
remote_max_retries: 10
remote_backoff_factor: 3
remote_connect_timeout_secs: 60
EOF
# The package files are downloaded first, one at a time with retries and md5 checks
# (container/fetch_packages.sh), and then installed from the local files. FSL's package server
# drops many connections on some networks, which makes micromamba's own parallel download fail.
# Files already in /pkgcache (downloaded beforehand and mounted at build time, see README) are
# used instead of downloading them again; their md5 is checked as well.
PKGDIR=/tmp/fsl_pkgs
mkdir -p "$PKGDIR"
if [ -d /pkgcache ]; then
  for f in /pkgcache/*; do [ -f "$f" ] && ln -sf "$f" "$PKGDIR/"; done
  echo "package files found in /pkgcache: $(find "$PKGDIR" -type l | wc -l)"
fi
bash "$SRC/container/fetch_packages.sh" "$PKGDIR"
LIST=/tmp/fsl_explicit_local.txt
while IFS= read -r line; do
  case "$line" in
    http*) u="${line%%#*}"; line="file://$PKGDIR/${u##*/}#${line##*#}";;
  esac
  printf '%s\n' "$line"
done < "$SRC/container/fsl_slim_explicit.txt" > "$LIST"
micromamba create -y --rc-file /opt/micromamba/.mambarc -p "$FSLDIR" --file "$LIST"
micromamba clean -a -y
rm -rf /opt/micromamba/pkgs "$PKGDIR" "$LIST"
# written by FSL's own installer (not by any package); FSL scripts test for it
printf '6.0.7.22' > "$FSLDIR/etc/fslversion"

# 4. FSL wrappers: $FSLDIR/share/fsl/bin/<cmd> calls $FSLDIR/bin/<cmd>, so FSL
#    commands are on PATH without FSL's own python3 shadowing the system one.
mkdir -p "$FSLDIR/share/fsl/bin"
while IFS= read -r n; do
  [ -n "$n" ] && [ -x "$FSLDIR/bin/$n" ] || continue
  printf '#!/usr/bin/env bash\n%s/bin/%s "$@"' "$FSLDIR" "$n" > "$FSLDIR/share/fsl/bin/$n"
  chmod 755 "$FSLDIR/share/fsl/bin/$n"
done < "$SRC/container/fsl_wrapper_names.txt"

# 5. BrainProbe scripts -------------------------------------------------------
mkdir -p /opt/brainprobe
cp -r "$SRC/bin" "$SRC/pipelines" "$SRC/docs" /opt/brainprobe/
cp "$SRC/README.md" "$SRC/LICENSE" "$SRC/NOTICE-FSL.md" "$SRC/CHANGELOG.md" /opt/brainprobe/ 2>/dev/null || true
cp "$FSLDIR/LICENCE.FSL" /opt/brainprobe/LICENCE.FSL 2>/dev/null || true
chmod 755 /opt/brainprobe/bin/* /opt/brainprobe/pipelines/*/*.sh

# build manifest: what is inside this image
{
  echo "brainprobe-preproc $(cat "$SRC/VERSION")"
  echo "built $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  echo "FSL $(cat "$FSLDIR/etc/fslversion" 2>/dev/null) (slim, $(grep -c '^http' "$SRC/container/fsl_slim_explicit.txt") packages)"
  echo "micromamba $(micromamba --version)  sha256 $(sha256sum /usr/local/bin/micromamba | cut -c1-64)"
  python3 -c "import sys,numpy,nibabel;print('python',sys.version.split()[0],'numpy',numpy.__version__,'nibabel',nibabel.__version__)"
  echo "dcm2niix $(dcm2niix -v 2>&1 | grep -m1 -oE 'v[0-9.]+')"
  echo "glibc $(dpkg-query -W -f='${Version}' libc6)"
  echo "--- dpkg"; dpkg-query -W -f='${Package}\t${Version}\n'
} > /opt/brainprobe/IMAGE_MANIFEST.txt
rm -rf "$SRC" /root/.cache
echo "install.sh done"
