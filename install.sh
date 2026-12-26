#!/usr/bin/env bash
# Build and validate as the calling user. Only a fresh install needs sudo.
set -euo pipefail
umask 022
here=$(cd -- "$(dirname -- "$0")" && pwd)
kernel=6.6.98-vendor-sun60iw2
unit=/etc/systemd/system/gpu-late.service
fw=rgx.fw.36.56.104.183
shd=rgx.sh.36.56.104.183
JOBS=${JOBS:-4}

die() { echo "$*" >&2; exit 1; }
usage() {
  cat <<EOF
Usage: $0 [--install | --stage-only | --check] [--with-browser]
  --install       Build and install, or verify a loaded installation (default)
  --stage-only    Fetch, rebuild and test in temporary storage without sudo
  --check         Verify the running driver and enabled service without sudo
  --with-browser  Include Chromium dependencies and Playwright WebGL2 tests
  -h, --help      Show this help
EOF
}
mode=
browser=no
for arg in "$@"; do
  case $arg in
    --install|--stage-only|--check)
      [[ -z $mode ]] || die 'Select only one installer mode.'
      mode=$arg ;;
    --with-browser) browser=yes ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "Unknown option: $arg" ;;
  esac
done
mode=${mode:---install}
(( EUID != 0 )) || die 'Run as your normal user, without sudo.'
[[ $(uname -r) == "$kernel" && $(uname -m) == aarch64 ]] || die "Requires arm64 and kernel $kernel."
grep -Fxq 'BOARD_NAME="Orange Pi Zero 3W"' /etc/armbian-release &&
  grep -qx VERSION_CODENAME=trixie /etc/os-release &&
  [[ $(getconf GNU_LIBC_VERSION) == 'glibc 2.41' ]] || die 'Requires Orange Pi Zero 3W with Armbian Trixie and glibc 2.41.'
[[ -d /proc/device-tree/soc@3000000/gpu@1800000 ]] || die 'Missing stock GPU device tree node.'
existing=$(find "/lib/modules/$kernel" -name 'pvrsrvkm.ko*' -print -quit)
[[ -z $existing ]] || die "Review existing kernel tree module: $existing"
unset LD_LIBRARY_PATH VK_ICD_FILENAMES VK_DRIVER_FILES VK_ADD_DRIVER_FILES LIBGL_DRIVERS_PATH
unset PVR_BROWSER PVR_RUNTIME
if [[ -n ${PLAYWRIGHT_BROWSERS_PATH:-} && $PLAYWRIGHT_BROWSERS_PATH != /* ]]; then
  PLAYWRIGHT_BROWSERS_PATH=$PWD/$PLAYWRIGHT_BROWSERS_PATH
fi

require() {
  command -v "$1" >/dev/null || die "Missing $1. Run: sudo apt install $2"
}
require /sbin/modinfo kmod
require objcopy binutils
require python3 python3
require systemd-analyze systemd
require ldd libc-bin
if [[ $mode == --install ]]; then
  [[ " $(id -nG) " == *' render '* ]] ||
    die 'Run sudo usermod -aG render,video "$USER" and log out and back in.'
fi

tmp=$(mktemp -d /var/tmp/pvr-install.XXXXXXXX)
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
cat > gpu-late.service <<'UNIT'
[Unit]
Description=Load Orange Pi BXM GPU after multi-user startup
DefaultDependencies=no
After=multi-user.target
Before=shutdown.target
Conflicts=shutdown.target
ConditionKernelVersion=6.6.98-vendor-sun60iw2
ConditionPathExists=!/sys/module/pvrsrvkm
ConditionPathExists=/lib/firmware/rgx.fw.36.56.104.183
ConditionPathExists=/lib/firmware/rgx.sh.36.56.104.183

[Service]
Type=oneshot
ExecStart=/sbin/insmod /opt/pvrsrvkm.ko
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
UNIT
check_hash() { printf '%s  %s\n' "$1" "$2" | sha256sum --check --status || die "Wrong digest for $2"; }
check_files() {
  local ko=$1 lib=$2 firmware=$3
  [[ $(/sbin/modinfo -F name "$ko") == pvrsrvkm ]] || die "Missing or invalid PowerVR module: $ko"
  [[ $(/sbin/modinfo -F vermagic "$ko") == "$kernel SMP preempt mod_unload aarch64" ]] || die 'Wrong vermagic'
  check_hash 43eb5d054ee98bc975274198d2ed440e2f0f50b7ffcd0996a4022949f2c7909f "$firmware/$fw"
  check_hash 71e1b1da9b4c6b42468e378e8b835306920568088bc6669879db4a108a7747c9 "$firmware/$shd"
  check_hash 6bbb29dff35d3b80886d6007aab45f892e399789dcc7a1b2586361a15242db12 "$lib/lib/libVK_IMG.so"
  check_hash 282441affd17f8194b78347db5a6f2bd91d143e5ebee5391c72320e63a62ef01 "$lib/dri/pvr_dri.so"
  python3 -c 'import json, sys
with open(sys.argv[1]) as f:
    icd = json.load(f)["ICD"]
sys.exit(icd["library_path"] != "/opt/powervr/lib/libVK_IMG.so" or icd["api_version"] != "1.3.0")
' "$lib/icd/pvr_icd.json" || die 'Invalid PowerVR Vulkan ICD.'
  check_deps "$lib/lib" "$lib"/{bin/vulkaninfo,dri/pvr_dri.so,lib/libVK_IMG.so,lib/libEGL.so,lib/libGLESv2.so}
}

check_deps() {
  local libs=$1
  shift
  LD_LIBRARY_PATH="$libs" ldd "$@" > deps || die "ldd failed for $*"
  if grep 'not found' deps; then die 'Missing runtime dependencies.'; fi
}

prepare_browser() {
  require node 'nodejs npm'
  require npm npm
  node -e 'process.exit(Number(process.versions.node.split(".")[0]) < 22 ? 1 : 0)' || die 'Use Node.js 22 or newer.'
  local cache=${PLAYWRIGHT_BROWSERS_PATH:-$HOME/.cache/ms-playwright}
  local cli=$here/node_modules/playwright-core/cli.js
  local shell=$cache/chromium_headless_shell-1208/chrome-linux/headless_shell
  if [[ ! -f $cli ]] || [[ $(node "$cli" --version) != 'Version 1.58.2' ]]; then
    [[ $mode != --check ]] || die 'Run npm install --ignore-scripts --no-fund --no-audit first.'
    npm install --prefix "$here" --ignore-scripts --no-fund --no-audit
  fi
  if [[ ! -x $shell ]]; then
    [[ $mode != --check ]] || die 'Run node node_modules/playwright-core/cli.js install chromium --only-shell first.'
    PLAYWRIGHT_SKIP_BROWSER_GC=1 PLAYWRIGHT_BROWSERS_PATH="$cache" node "$cli" install chromium --only-shell
  fi
  [[ -x $shell ]] || die "Missing pinned Playwright shell: $shell"
  export PVR_BROWSER="$shell"
}

probe() {
  PVR_RUNTIME="$1" PVR_MODE="$2" node "$here/probe.mjs"
}

check_live() {
  check_files /opt/pvrsrvkm.ko /opt/powervr /lib/firmware
  [[ $(cat /sys/module/pvrsrvkm/initstate) == live ]] || die 'pvrsrvkm is not live.'
  [[ -r /dev/dri/renderD128 && -w /dev/dri/renderD128 ]] ||
    die 'Need render node access. Run sudo usermod -aG render,video "$USER" and log in again.'
  grep -qx DRIVER=pvrsrvkm /sys/class/drm/renderD128/device/uevent || die 'Unexpected DRM driver.'
  objcopy --dump-section .note.gnu.build-id=build.id /opt/pvrsrvkm.ko copy.ko
  cmp build.id /sys/module/pvrsrvkm/notes/.note.gnu.build-id || die 'Loaded build ID differs from /opt/pvrsrvkm.ko.'
  "$here/bin/pvr-run" vulkaninfo --summary > summary
  grep -Ei 'deviceName.*PowerVR.*BXM-4-64' summary || die 'PowerVR device missing.'
}

check_service() {
  cmp "$tmp/gpu-late.service" "$unit" || die "Review $unit before proceeding."
  systemd-analyze verify "$unit"
  systemctl is-enabled gpu-late.service
}

systemd-analyze verify "$tmp/gpu-late.service"
if [[ $mode == --check || ( $mode == --install && -d /sys/module/pvrsrvkm ) ]]; then
  check_live
  check_service
  if [[ $browser == yes ]]; then
    if [[ ! -d /opt/powervr/browser ]]; then
      echo 'Core is live. Browser runtime missing. To add it, uninstall, reboot and install with --with-browser.' >&2
      [[ $mode == --install ]] || exit 1
      exit 0
    fi
    prepare_browser
    check_deps /opt/powervr/browser/usr/lib/aarch64-linux-gnu "$PVR_BROWSER"
    probe /opt/powervr/browser vulkan
    probe /opt/powervr/browser egl
  fi
  echo 'Live PowerVR and late-load service checks passed.'
  exit 0
fi

if [[ $mode == --install ]]; then
  require sudo sudo
  for p in /opt/pvrsrvkm.ko /opt/powervr "$unit" /dev/dri/renderD128; do
    [[ ! -e $p && ! -L $p ]] || die "Existing installation or device needs review: $p"
  done
fi
require git git
require make build-essential
require gcc build-essential
require dpkg-deb dpkg
require udevadm udev
require apt-get apt
[[ -r /usr/share/keyrings/debian-archive-keyring.gpg ]] || die 'Run sudo apt install debian-archive-keyring.'
[[ $JOBS =~ ^[1-9][0-9]*$ ]] || die 'Set JOBS to a positive integer.'
for headers in "/lib/modules/$kernel/build" "/opt/linux-headers-$kernel"; do
  if [[ -f $headers/include/config/kernel.release && $(cat "$headers/include/config/kernel.release") == "$kernel" ]] &&
     grep -qw sunxi_get_soc_dvfs "$headers/Module.symvers" &&
     grep -qx CONFIG_DEVFREQ_GOV_SIMPLE_ONDEMAND=y "$headers/.config"; then
    break
  fi
  headers=
done
[[ -n $headers ]] || die "Install matching Armbian headers for $kernel including .config and Module.symvers under /lib/modules/$kernel/build or /opt/linux-headers-$kernel."
if [[ $browser == yes ]]; then prepare_browser; fi

# Both source trees are pinned by object ID.
fetch_tree() {
  local dir=$1 repo=$2 commit=$3 subdir=$4
  echo "Fetching $repo at $commit"
  git init -q "$dir"
  git -C "$dir" remote add origin "https://github.com/$repo.git"
  git -C "$dir" config remote.origin.promisor true
  git -C "$dir" config remote.origin.partialclonefilter blob:none
  git -C "$dir" sparse-checkout init --cone
  git -C "$dir" sparse-checkout set "$subdir"
  git -C "$dir" fetch -q --filter=blob:none --depth=1 origin "$commit"
  git -C "$dir" checkout -q --detach FETCH_HEAD
  [[ $(git -C "$dir" rev-parse HEAD) == "$commit" ]] || die "Unexpected revision of $repo"
}
fetch_tree bsp orangepi-xunlong/linux-orangepi 2ac08e8c7cdc28abbdc5c9a9dd812f887ae9c79f bsp/modules/gpu
fetch_tree radxa radxa/allwinner-target cd3053fae98012a1343d9843c8b58c1e4efbda7f debian/cubie_a7z/overlay
# Extract only. Use signed Debian indexes and an isolated APT configuration.
mkdir -p apt/empty apt/lists/partial apt/cache/archives/partial apt/graphics apt/chrome
printf 'deb [signed-by=/usr/share/keyrings/debian-archive-keyring.gpg] https://deb.debian.org/debian trixie main\n' > apt/debian.list
cat > apt/private.conf <<EOF
Dir::Etc::Parts "$PWD/apt/empty";
Dir::Etc::main "/dev/null";
Dir::Etc::SourceList "$PWD/apt/debian.list";
Dir::Etc::SourceParts "-";
Dir::State::lists "$PWD/apt/lists";
Dir::Cache "$PWD/apt/cache";
Acquire::Languages "none";
Acquire::Retries "2";
EOF
fetch_debs() (
  export APT_CONFIG="$PWD/apt/private.conf"
  cd "apt/$1"
  shift
  apt-get download "$@"
  for file in *.deb; do dpkg-deb -x "$file" root; done
)
APT_CONFIG="$PWD/apt/private.conf" apt-get update -qq
fetch_debs graphics vulkan-tools libvulkan1 libdrm2 libx11-6 libx11-xcb1 libxcb1 \
  libwayland-client0 libwayland-server0 libwayland-egl1 libxau6 libxdmcp6 libxext6 \
  libxfixes3 libxshmfence1 libxcb-dri3-0 libxcb-dri2-0 libxcb-sync1 libxcb-xfixes0 \
  libxcb-present0 libxcb-randr0 libxcb-glx0 libxrandr2 libxrender1 libxdamage1 \
  libxkbcommon0 libxxf86vm1 libbsd0 libmd0 libffi8 libxcb-shm0
if [[ $browser == yes ]]; then
  fetch_debs chrome libnspr4 libnss3 libatk1.0-0t64 libatk-bridge2.0-0t64 libatspi2.0-0t64 \
    libx11-6 libxcomposite1 libxdamage1 libxext6 libxfixes3 libxrandr2 libxrender1 libgbm1 \
    libxcb1 libxkbcommon0 libxau6 libxdmcp6 libdrm2 libwayland-server0 libxi6 \
    libxshmfence1 libwayland-client0 libxcb-dri3-0 libxcb-present0 libxcb-sync1 \
    libxcb-xfixes0 libxcb-randr0 libxcb-shm0 libx11-xcb1 libbsd0 libmd0 libffi8 \
    fontconfig-config fonts-dejavu-core fonts-liberation libfontconfig1 libfreetype6 \
    libpango-1.0-0 libcairo2 libasound2t64 libcups2t64 libdbus-1-3 libglib2.0-0t64 \
    libxcb-render0 libpixman-1-0 libharfbuzz0b libgraphite2-3 libavahi-client3 libavahi-common3
fi
km=$tmp/bsp/bsp/modules/gpu/img-bxm/linux/rogue_km
binary=binary_sunxi_linux_nulldrmws_release
(
  cd "$km"
  if [[ -d $binary ]]; then mv "$binary" "$tmp/vendor-output"; fi
  sed -i 's/^\.SECONDARY.*//g' build/linux/kbuild/Makefile.template build/linux/toplevel.mk build/linux/defs.mk
  dir=services/system/rogue/rgx_sunxi
  sed -i 's|#include <sunxi-sid.h>|#include "sunxi-sid.h"|' "$dir/sunxi_platform.c"
  cat > "$dir/sunxi-sid.h" <<'EOF'
#ifndef __SUNXI_SID_H
#define __SUNXI_SID_H
#include <linux/types.h>
#include <linux/errno.h>
#define SUNXI_CHIP_SUN60IW2 (0x17330000)
#define SUNXI_CHIP_REV(p, v) (p + v)
#define SUN60IW2P1_REV_A SUNXI_CHIP_REV(SUNXI_CHIP_SUN60IW2, 0x0)
static inline int sunxi_get_module_param_from_sid(void *buf, int offset, int len) { return 0; }
static inline int sunxi_get_soc_chipid(u32 *chipid) { if (chipid) *chipid = 0; return 0; }
int sunxi_get_soc_dvfs(u32 *dvfs);
#endif
EOF
  LICHEE_TOOLCHAIN_PATH=/usr/bin/ make -j"$JOBS" -C build/linux/sunxi_linux ARCH=arm64 \
    KERNELDIR="$headers" BUILD=release CONFIG_DEVFREQ_GOV_SIMPLE_ONDEMAND=1
)
ko=$km/$binary/target_aarch64/kbuild/pvrsrvkm.ko
ov=$tmp/radxa/debian/cubie_a7z/overlay
pvr=$tmp/powervr
mkdir -p "$pvr"/{bin,lib,dri,icd}
cp -a "$ov"/usr/lib/lib{GLES*,VK*,glsl*,pvr*,srv*,usc*,ufwriter*,PVRScope*} \
  "$ov"/usr/local/lib/lib{EGL*,GLES*,gbm*,glapi*,pvr*} "$pvr/lib/"
cp -a "$ov"/usr/local/lib/dri/pvr_dri.so "$pvr/dri/"
cp -a apt/graphics/root/usr/lib/aarch64-linux-gnu/*.so* "$pvr/lib/"
cp apt/graphics/root/usr/bin/vulkaninfo "$pvr/bin/"
echo '{"file_format_version":"1.0.0","ICD":{"library_path":"/opt/powervr/lib/libVK_IMG.so","api_version":"1.3.0"}}' > "$pvr/icd/pvr_icd.json"
check_files "$ko" "$pvr" "$ov/lib/firmware"
if [[ $browser == yes ]]; then
  mv apt/chrome/root "$pvr/browser"
  check_deps "$pvr/browser/usr/lib/aarch64-linux-gnu" "$PVR_BROWSER"
  probe "$pvr/browser" cpu
fi
if [[ $mode == --stage-only ]]; then
  if [[ $browser == yes && -d /sys/module/pvrsrvkm ]]; then
    check_live
    probe "$pvr/browser" vulkan
    probe "$pvr/browser" egl
  fi
  echo 'Staging checks passed. No system installation.'
  exit 0
fi

# Privileged changes begin only after all staging checks pass.
for f in "$fw" "$shd"; do
  dest=/lib/firmware/$f
  [[ ! -L $dest ]] || die "Firmware symlink needs review: $dest"
  if [[ -e $dest ]]; then cmp "$ov/lib/firmware/$f" "$dest" || die "Firmware differs: $dest"; fi
done
copy_new() {
  [[ ! -e $2 && ! -L $2 ]] || die "Refusing to overwrite $2"
  sudo install -o root -g root -m 0644 "$1" "$2"
  cmp "$1" "$2"
}
for f in "$fw" "$shd"; do
  if [[ ! -e /lib/firmware/$f ]]; then copy_new "$ov/lib/firmware/$f" "/lib/firmware/$f"; fi
done
sudo mkdir -m 0755 /opt/powervr
sudo cp -a --no-preserve=ownership "$pvr/." /opt/powervr/
sudo chmod -R a+rX /opt/powervr
sudo chmod 0755 /opt/powervr/bin/vulkaninfo
copy_new "$ko" /opt/pvrsrvkm.ko
check_files /opt/pvrsrvkm.ko /opt/powervr /lib/firmware

# Line counts cannot identify new messages after the kernel ring wraps.
cursor=$(sudo journalctl -k --show-cursor -n 0 --no-pager | awk '/^-- cursor: /{print $3}' || true)
sudo /sbin/insmod /opt/pvrsrvkm.ko
udevadm settle --timeout=20
check_live
if [[ $browser == yes ]]; then
  probe /opt/powervr/browser vulkan
  probe /opt/powervr/browser egl
fi
if [[ -z $cursor ]] || ! sudo journalctl -k --after-cursor="$cursor" --no-pager -q > load.log || [[ ! -s load.log ]]; then
  sudo dmesg | awk '/pvrsrvkm: loading out-of-tree/{buf=""} {buf=buf $0 "\n"} END{printf "%s", buf}' > load.log
fi
cat load.log
grep -Ei 'Initialized pvrsrvkm|Initialized pvr|PVR.*RGX.*registered' load.log || die 'No clean DRM registration'
grep -F 'opp count:4' load.log || die 'Unexpected DVFS operating points'
# The normal clock adjustment contains "hang" inside "change".
grep -vF 'warning: default clk_rate is NOT set in DTS, set it to default:600000000' load.log |
  grep -vE 'pvrsrvkm 1800000\.gpu: change default clk_rate to max opp freq:[0-9]+ volt:[0-9]+$' > filtered.log
if grep -Ei 'BUG:|WARNING:|Oops:|panic|Call trace|PVR.*(Error|failed|hang|reset|\bfault|timeout)' filtered.log; then
  die 'Inspect kernel log before enabling late load'
fi
systemd-analyze verify "$tmp/gpu-late.service"
copy_new "$tmp/gpu-late.service" "$unit"
sudo systemctl daemon-reload
sudo systemctl enable gpu-late.service
check_service
