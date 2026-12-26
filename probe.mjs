import { chromium } from 'playwright-core';
import { resolve } from 'node:path';

const mode = process.env.PVR_MODE ?? 'vulkan';
const browser = await chromium.launch({
  executablePath: resolve(import.meta.dirname, 'bin/pvr-chromium'),
  headless: true,
  timeout: 30000,
});
try {
  const page = await browser.newPage();
  const info = await page.evaluate(() => {
    const gl = document.createElement('canvas').getContext('webgl2');
    if (!gl) return { error: 'WebGL2 unavailable' };
    const debug = gl.getExtension('WEBGL_debug_renderer_info');
    if (!debug) return { error: 'WebGL debug renderer info unavailable' };
    const vendor = gl.getParameter(debug.UNMASKED_VENDOR_WEBGL);
    const renderer = gl.getParameter(debug.UNMASKED_RENDERER_WEBGL);
    gl.clearColor(0.2, 0.4, 0.6, 1);
    gl.clear(gl.COLOR_BUFFER_BIT);
    const pixel = new Uint8Array(4);
    gl.readPixels(0, 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, pixel);
    return { vendor, renderer, rgba: [...pixel], error: gl.getError() };
  });
  const identity = mode === 'cpu'
    ? /SwiftShader/i.test(info.renderer)
    : /Imagination Technologies/i.test(info.vendor) &&
      /PowerVR.*BXM[- ]4[- ]64/i.test(info.renderer) &&
      (mode === 'vulkan' ? /Vulkan/i : /OpenGL ES/i).test(info.renderer) &&
      !/SwiftShader|llvmpipe/i.test(info.renderer);
  const ok = identity && info.error === 0 && String(info.rgba) === '51,102,153,255';
  console.log(JSON.stringify({ version: browser.version(), mode, ...info, ok }));
  if (!ok) process.exitCode = 1;
} finally {
  await browser.close();
}
