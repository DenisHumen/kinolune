// SPDX-License-Identifier: MPL-2.0

#ifndef RUNNER_LINUX_GPU_H_
#define RUNNER_LINUX_GPU_H_

// BUG-068: GPU driver workarounds of the Linux runner (linux_gpu.cc).

// Environment for the WebKitGTK web views (Twitch embed, clips). Call at
// the top of main(), before any thread starts and before WebKit loads.
void linux_gpu_prepare_environment();

// Corrects the Flutter engine's compositor on drivers without
// glBlitFramebuffer (NVIDIA). Call before the first FlView is created.
void linux_gpu_install_compositor_fix();

#endif  // RUNNER_LINUX_GPU_H_
