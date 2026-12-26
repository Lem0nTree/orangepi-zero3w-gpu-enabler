# Orange Pi Zero 3W GPU enabler

Run Vulkan 1.3 and OpenGL ES 3.2 applications on the Orange Pi Zero 3W with a private PowerVR runtime. Optionally add headless Chromium and test WebGL2 through Playwright. The core installer needs no Node.js, npm or browser.

The wrappers set driver paths only for the process you launch. The installer leaves `/usr/lib`, `/etc/environment`, the device tree, `/lib/modules` and the initramfs untouched. This repository contains scripts and documentation only. The installer fetches the driver sources and vendor files at pinned commits and checks the four SHA-256 digests below.

## Compatibility

| Component | Tested configuration |
| --- | --- |
| Board | Orange Pi Zero 3W, 6 GB and 12 GB, Allwinner A733 (`sun60iw2`) |
| GPU | PowerVR BXM-4-64 MC1, BVNC `36.56.104.183` |
| OS | Armbian Debian 13 Trixie, arm64, glibc 2.41 |
| Kernel | `6.6.98-vendor-sun60iw2` with matching headers and stock GPU node |

Live module loading, Vulkan 1.3.277, OpenGL ES 3.2 and headless Chromium WebGL2 rendering have been verified on both memory variants. The late-load service is enabled and passes `systemd-analyze verify`. **Cold-boot loading still needs confirmation.** Run `./install.sh --check` after your first reboot.

## Quick start

Run the scripts as your normal user. Install the build tools and join the device groups if needed.

```bash
sudo apt install git ca-certificates build-essential binutils kmod python3 systemd udev apt dpkg debian-archive-keyring sudo
sudo usermod -aG render,video "$USER"
```

Log out and back in after a group change. Use the matching Armbian kernel headers in `/lib/modules/$(uname -r)/build` or `/opt/linux-headers-$(uname -r)`. The build needs the kernel release file, `.config` with the simple ondemand governor built in, and `Module.symvers` exporting `sunxi_get_soc_dvfs`. The tested toolchain uses GCC 14. For browser support also install Node.js 22 or newer and npm (`sudo apt install nodejs npm`, tested with Node 24).

```bash
git clone https://github.com/Lem0nTree/orangepi-zero3w-gpu-enabler.git
cd orangepi-zero3w-gpu-enabler
```

Choose **one** path before your first install. Staging is optional.

| Step | Core only | Core and Chromium |
| --- | --- | --- |
| Stage | `./install.sh --stage-only` | `./install.sh --stage-only --with-browser` |
| Install | `./install.sh` | `./install.sh --with-browser` |
| Verify | `./install.sh --check` | `./install.sh --check --with-browser` |

- **Stage** fetches, builds and tests in a temporary directory under `/var/tmp` without sudo. Set `JOBS=2` to reduce the default four build jobs. The script checks module vermagic, hashes, the Vulkan ICD and shared library dependencies. Browser staging also installs the local npm dependency and caches the headless shell if needed. It tests SwiftShader, then Vulkan and EGL if the driver is already live. Temporary build files are removed on exit.
- **Install** runs the same staging steps, then uses sudo to add missing firmware under `/lib/firmware`, copy `/opt/pvrsrvkm.ko` and `/opt/powervr`, and insert the out-of-tree module. This taints the kernel. It checks DRM registration, four operating points and kernel errors before enabling `/etc/systemd/system/gpu-late.service`. The unit runs after `multi-user.target` and skips other kernels or an already loaded module. The installer never reboots.
- **Verify** checks the installed files, live driver binding, render node access, module build ID, Vulkan device and enabled unit. A repeat install with the module loaded checks the existing installation. To add a missing browser runtime, uninstall, reboot and reinstall with `--with-browser`.

If a file conflicts or installation stops midway, inspect the output and existing paths before retrying. No automatic rollback or module unload is attempted. For a fresh checkout on a browser-enabled board, prepare user dependencies before running browser checks with `npm install --ignore-scripts --no-fund --no-audit` and `node node_modules/playwright-core/cli.js install chromium --only-shell`.

## Run an application

```bash
./bin/pvr-run vulkaninfo --summary
./bin/pvr-run ./my-gles-app
```

Look for `PowerVR B-Series BXM-4-64 MC1`. A headless machine may skip display surface information. The wrapper prepends the private libraries and tools to the child's search paths and selects the PowerVR ICD and DRI driver.

## Headless WebGL2

**Use trusted local pages and automation only.** Playwright can launch Chromium without its sandbox. Keep untrusted content away from unsandboxed processes.

```bash
PVR_MODE=vulkan node probe.mjs
PVR_MODE=egl node probe.mjs
PVR_MODE=cpu node probe.mjs
./bin/pvr-chromium --dump-dom about:blank
```

The probe launches `bin/pvr-chromium` as Playwright's `executablePath`. It prints JSON and fails if WebGL2 cannot read back RGBA `[51,102,153,255]` without errors or if the adapter differs from the requested backend. Vulkan is the default. EGL selects surfaceless OpenGL ES. CPU mode explicitly requests SwiftShader.

The installer uses `playwright-core` 1.58.2 and Chromium headless shell revision 1208. Standalone launches and probes use `PVR_BROWSER` if set, then the newest executable headless shell under `PLAYWRIGHT_BROWSERS_PATH` (default `~/.cache/ms-playwright`), then `chromium`, `chromium-browser` or `google-chrome` on PATH. Set `PVR_RUNTIME` to override `/opt/powervr/browser` with another extracted runtime.

### Practical rendering tips

- Render offscreen with a framebuffer or Three.js `EffectComposer`. Direct swapchain draws have intermittently produced dark tiles and missing opaque objects.
- Discard a warmup draw and call `gl.finish()` before capturing the first deterministic frame.
- Clamp `gl_PointSize` to at least `1.0` after attenuation. Compute radial alpha in the fragment shader. Small canvas sprite textures can disappear on PowerVR Vulkan.
- Check the renderer even if a framework requests Vulkan. For example, Remotion 4.0.242 maps `--gl=vulkan` to SwiftShader by default. Use `bin/pvr-chromium` as the browser executable to override conflicting flags, select native ANGLE Vulkan and disable software fallback.

## Uninstall

Close GPU applications first. Review the paths in the dry run, especially if you have added files under `/opt/powervr`.

```bash
./uninstall.sh --dry-run
./uninstall.sh
```

This disables and removes the service, removes the module file and deletes the entire private runtime. Firmware remains by default. To include only the two matching firmware files, preview with `./uninstall.sh --dry-run --remove-firmware` and use `./uninstall.sh --remove-firmware`. Modified or linked firmware is skipped. The script leaves the loaded module in memory because unloading while clients are active can hang the GPU. Reboot to finish. User npm dependencies and browser caches remain available.

## Provenance and credits

- [Orange Pi kernel BSP](https://github.com/orangepi-xunlong/linux-orangepi/tree/2ac08e8c7cdc28abbdc5c9a9dd812f887ae9c79f/bsp/modules/gpu/img-bxm/linux/rogue_km) at `2ac08e8c7cdc28abbdc5c9a9dd812f887ae9c79f` supplies the kernel module source. The build sets aside generated output, adjusts Make rules and adds a local SID compatibility header while keeping the kernel's DVFS function.
- [Radxa Cubie A7Z overlay](https://github.com/radxa/allwinner-target/tree/cd3053fae98012a1343d9843c8b58c1e4efbda7f/debian/cubie_a7z/overlay) at `cd3053fae98012a1343d9843c8b58c1e4efbda7f` supplies matching DDK `24.2@6603887` firmware and userspace libraries.
- A private APT configuration uses Debian's signed Trixie indexes from `deb.debian.org` to download and extract Vulkan tools, the loader, X11, Wayland, DRM and optional browser dependencies. Package versions follow Trixie updates. No system package transaction runs during installation.

| File | SHA-256 |
| --- | --- |
| `rgx.fw.36.56.104.183` | `43eb5d054ee98bc975274198d2ed440e2f0f50b7ffcd0996a4022949f2c7909f` |
| `rgx.sh.36.56.104.183` | `71e1b1da9b4c6b42468e378e8b835306920568088bc6669879db4a108a7747c9` |
| `libVK_IMG.so` | `6bbb29dff35d3b80886d6007aab45f892e399789dcc7a1b2586361a15242db12` |
| `pvr_dri.so` | `282441affd17f8194b78347db5a6f2bd91d143e5ebee5391c72320e63a62ef01` |

Thanks to [Haidegger22](https://github.com/Haidegger22/orangepi-zero3w-gpu-npu-vpu-debian11) and [Incipiens’ Orange Pi Zero 3W GPU and VPU guide](https://github.com/Incipiens/OrangePiZero%33W-GPU-VPU) for documenting the board bring-up.

## License

The scripts and documentation use the [MIT License](LICENSE). Downloaded firmware, userspace libraries, kernel sources and other third-party components remain subject to their respective upstream licenses.
