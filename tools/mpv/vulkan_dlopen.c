// SPDX-License-Identifier: MPL-2.0
//
// Stands in for the Vulkan loader when libmpv for Linux is linked
// (PLAY-DSK-003). The real libvulkan.so.1 is opened on first use, so libmpv,
// and the app with it, also starts on a system without Vulkan: then every
// lookup says so and mpv keeps drawing with OpenGL. libplacebo asks for
// functions by name; the others are called by mpv directly.

#include <dlfcn.h>
#include <pthread.h>
#include <stddef.h>

#include <vulkan/vulkan.h>

static void *loader;

static void open_loader(void) {
  loader = dlopen("libvulkan.so.1", RTLD_NOW | RTLD_LOCAL);
}

static void *symbol(const char *name) {
  static pthread_once_t once = PTHREAD_ONCE_INIT;
  pthread_once(&once, open_loader);
  return loader ? dlsym(loader, name) : NULL;
}

PFN_vkVoidFunction vkGetInstanceProcAddr(VkInstance instance,
                                         const char *name) {
  PFN_vkGetInstanceProcAddr get =
      (PFN_vkGetInstanceProcAddr)symbol("vkGetInstanceProcAddr");
  return get ? get(instance, name) : NULL;
}

VkResult vkEnumeratePhysicalDevices(VkInstance instance, uint32_t *count,
                                    VkPhysicalDevice *devices) {
  PFN_vkEnumeratePhysicalDevices list =
      (PFN_vkEnumeratePhysicalDevices)symbol("vkEnumeratePhysicalDevices");
  return list ? list(instance, count, devices) : VK_ERROR_INITIALIZATION_FAILED;
}

void vkGetPhysicalDeviceProperties2(VkPhysicalDevice device,
                                    VkPhysicalDeviceProperties2 *properties) {
  PFN_vkGetPhysicalDeviceProperties2 get =
      (PFN_vkGetPhysicalDeviceProperties2)symbol(
          "vkGetPhysicalDeviceProperties2");
  if (get) get(device, properties);
}

void vkGetPhysicalDeviceQueueFamilyProperties2(
    VkPhysicalDevice device, uint32_t *count,
    VkQueueFamilyProperties2 *properties) {
  PFN_vkGetPhysicalDeviceQueueFamilyProperties2 get =
      (PFN_vkGetPhysicalDeviceQueueFamilyProperties2)symbol(
          "vkGetPhysicalDeviceQueueFamilyProperties2");
  if (get)
    get(device, count, properties);
  else
    *count = 0;
}
