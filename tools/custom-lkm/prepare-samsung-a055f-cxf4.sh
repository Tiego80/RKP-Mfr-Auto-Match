#!/usr/bin/env bash
# Reconstruct the source state used by kernel_samsung_a05m's pinned Image workflow.
set -euo pipefail
trap 'rc=$?; echo "source reconstruction failed at line $LINENO (exit $rc): $BASH_COMMAND" >&2; exit "$rc"' ERR
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SRC=$1
TMP=${TMPDIR:-/tmp}/custom-lkm-cxf4-$$
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/base" "$TMP/overlay"
base=https://github.com/Tiego80/kernel_samsung_a05m/releases/download/oss-A055FXXS5CXF4/Kernel.tar.gz
overlay=https://github.com/Tiego80/kernel_samsung_a05m/releases/download/oss-A055FXXS5CXF4/A055FXXS5CXF4_Kernel.tar.gz
curl -fL --retry 4 "$base" -o "$TMP/Kernel.tar.gz"
echo '284aefc92a79ef49878ebb9fa11e47e1fe01651bf76daf89eacfab46a97255ec  '"$TMP/Kernel.tar.gz" | sha256sum -c -
tar -xzf "$TMP/Kernel.tar.gz" -C "$TMP/base"
K=$(find "$TMP/base" -maxdepth 4 -name Makefile -exec grep -l '^PATCHLEVEL = 19' {} + | head -1 | xargs dirname)
[[ -n "$K" ]] || { echo 'Could not locate 4.19 OSS root' >&2; exit 1; }
curl -fL --retry 4 "$overlay" -o "$TMP/overlay.tar.gz"
echo '0abe6e30dbd7a7aef63a4a268ede81223f713245b594fd43c0e122282fb1f0d9  '"$TMP/overlay.tar.gz" | sha256sum -c -
echo "CXF4 overlay archive entries:"
tar -tzf "$TMP/overlay.tar.gz" > "$TMP/overlay.list"
echo "CXF4 overlay entry count: $(wc -l < "$TMP/overlay.list")"
echo "Extracting CXF4 overlay into $TMP/overlay"
tar -xzf "$TMP/overlay.tar.gz" -C "$TMP/overlay" || { rc=$?; echo "Overlay tar extraction failed with status $rc" >&2; exit "$rc"; }
echo "CXF4 overlay extracted"
OV=$TMP/overlay
if [[ -d $OV/Kernel && ! -e $OV/Makefile ]]; then OV=$OV/Kernel; fi
shopt -s nullglob; top=("$OV"/*); shopt -u nullglob
if (( ${#top[@]} == 1 )) && [[ -d ${top[0]} ]]; then OV=${top[0]}; fi
# Match Samsung's documented partial overlay procedure: apply patch files, then copy payload.
while IFS= read -r -d '' p; do (cd "$K" && patch -p1 -F5 --batch --forward < "$p"); done < <(find "$OV" -name '*.patch' -type f -print0)
# Samsung OSS archives preserve read-only permissions; the producer workflow
# makes the tree writable before applying the partial overlay.
chmod -R u+w "$K"
cp -a "$OV"/. "$K"/
chmod -R u+w "$K"

# Same G85-JDM connectivity port used by the producing workflow.
git clone -q --depth 1 --branch linux-4.19.y https://github.com/Tiego80/kernel_samsung_a05m "$TMP/g85"
REF=$TMP/g85/drivers/misc/mediatek/connectivity
DST=$K/drivers/misc/mediatek/connectivity
for d in bt wlan fmradio gps connfem common/common_main common/common_detect common/debug_utility common/test; do
  if [[ -d $REF/$d && ! -d $DST/$d ]]; then mkdir -p "$(dirname "$DST/$d")"; cp -a "$REF/$d" "$DST/$d"; fi
done
for f in README.md common/Makefile common/NOTICE common/README; do
  if [[ -f $REF/$f && ! -f $DST/$f ]]; then mkdir -p "$(dirname "$DST/$f")"; cp -a "$REF/$f" "$DST/$f"; fi
done
for f in Makefile Kconfig common/wmt_build_in_adapter.c; do [[ ! -f $REF/$f ]] || cmp -s "$REF/$f" "$DST/$f" || cp -a "$REF/$f" "$DST/$f"; done

# Production integration delta, including its deterministic source fixups.
mkdir -p "$K/scripts/oss-cxf4" "$K/scripts/kernelsu"
cp "$ROOT/tools/custom-lkm/oss-cxf4/kernel-delta.patch" "$K/scripts/oss-cxf4/"
cp "$ROOT/tools/custom-lkm/oss-cxf4/apply-hook-fixups.py" "$K/scripts/oss-cxf4/"
cp "$ROOT/tools/custom-lkm/kernelsu/"* "$K/scripts/kernelsu/"
# The producing workflow tolerates rejected hunks here, then applies deterministic
# fixups and validates the completed integration as part of KSUN setup.
patch -p1 -F5 --batch --forward -d "$K" -i "$K/scripts/oss-cxf4/kernel-delta.patch" || true
python3 "$K/scripts/oss-cxf4/apply-hook-fixups.py" "$K" "$K/scripts/oss-cxf4/kernel-delta.patch"
# KSUN is an external checkout referenced by drivers/kernelsu; keep it outside
# the temporary extraction workspace so the symlink remains valid for Kbuild.
KSUN_DIR="$(dirname "$SRC")/ksu_next" bash "$K/scripts/kernelsu/setup-kernelsu.sh"
# Preserve only kernel source; discard extracted distribution and auxiliary clones.
rm -rf "$SRC"
mkdir -p "$SRC"
cp -a "$K"/. "$SRC"/
# setup-kernelsu creates a relative symlink from the original extracted tree;
# recalculate it after relocating the tree into the persistent modules_prepare path.
KSUN_DIR="$(dirname "$SRC")/ksu_next"
ln -sfn "$(realpath --relative-to="$SRC/drivers" "$KSUN_DIR/kernel")" "$SRC/drivers/kernelsu"
printf 'Prepared Samsung OSS CXF4 source (4.19.191 + overlay + G85 port + pinned production delta/KSUN) at %s\n' "$SRC"
