// 最小 Vulkan 设备枚举测试（Android / aarch64）
// 用来判定 PanVK 在这台机器上到底能不能出设备
//
// 用法: vkprobe            (用系统默认 ICD，即厂商 Mali)
//       VK_ICD_FILENAMES=/path/panvk.json vkprobe
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

typedef int32_t VkResult;
typedef uint32_t VkFlags;
typedef struct VkInstance_T *VkInstance;
typedef struct VkPhysicalDevice_T *VkPhysicalDevice;

#define VK_SUCCESS 0

typedef struct {
    int sType;
    const void *pNext;
    VkFlags flags;
    const void *pApplicationInfo;
    uint32_t enabledLayerCount;
    const char *const *ppEnabledLayerNames;
    uint32_t enabledExtensionCount;
    const char *const *ppEnabledExtensionNames;
} VkInstanceCreateInfo;

typedef struct {
    uint32_t apiVersion;
    uint32_t driverVersion;
    uint32_t vendorID;
    uint32_t deviceID;
    int deviceType;
    char deviceName[256];
    /* 后面还有 pipelineCacheUUID + limits + sparseProperties，
     * vkGetPhysicalDeviceProperties 会把整个结构写满，
     * 留足空间否则会踩栈。 */
    unsigned char tail[2048];
} VkPhysicalDeviceProperties;

int main(void)
{
    void *lib = dlopen("libvulkan.so", RTLD_NOW);
    if (!lib) {
        printf("dlopen libvulkan.so FAILED: %s\n", dlerror());
        return 1;
    }

    VkResult (*pCreateInstance)(const VkInstanceCreateInfo *, const void *, VkInstance *) =
        (VkResult (*)(const VkInstanceCreateInfo *, const void *, VkInstance *))
            dlsym(lib, "vkCreateInstance");
    VkResult (*pEnumDevices)(VkInstance, uint32_t *, VkPhysicalDevice *) =
        (VkResult (*)(VkInstance, uint32_t *, VkPhysicalDevice *))
            dlsym(lib, "vkEnumeratePhysicalDevices");
    void (*pGetProps)(VkPhysicalDevice, VkPhysicalDeviceProperties *) =
        (void (*)(VkPhysicalDevice, VkPhysicalDeviceProperties *))
            dlsym(lib, "vkGetPhysicalDeviceProperties");

    if (!pCreateInstance || !pEnumDevices || !pGetProps) {
        printf("dlsym FAILED\n");
        return 1;
    }

    const char *icd = getenv("VK_ICD_FILENAMES");
    printf("VK_ICD_FILENAMES = %s\n", icd ? icd : "(unset, system default)");

    VkInstanceCreateInfo ci;
    memset(&ci, 0, sizeof(ci));
    ci.sType = 1; /* VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO */

    VkInstance inst = NULL;
    VkResult r = pCreateInstance(&ci, NULL, &inst);
    printf("vkCreateInstance -> %d\n", (int)r);
    if (r != VK_SUCCESS) return 1;

    uint32_t count = 0;
    r = pEnumDevices(inst, &count, NULL);
    printf("vkEnumeratePhysicalDevices(count) -> %d, count=%u\n", (int)r, count);
    if (r != VK_SUCCESS || count == 0) {
        printf("=== NO DEVICE ===\n");
        return 1;
    }

    VkPhysicalDevice devs[8];
    if (count > 8) count = 8;
    r = pEnumDevices(inst, &count, devs);
    printf("vkEnumeratePhysicalDevices(list) -> %d, count=%u\n", (int)r, count);

    for (uint32_t i = 0; i < count; i++) {
        VkPhysicalDeviceProperties p;
        memset(&p, 0, sizeof(p));
        pGetProps(devs[i], &p);
        printf("GPU%u: name=%s  api=%u.%u.%u  vendor=0x%x device=0x%x type=%d\n",
               i, p.deviceName,
               p.apiVersion >> 22, (p.apiVersion >> 12) & 0x3ff, p.apiVersion & 0xfff,
               p.vendorID, p.deviceID, p.deviceType);
    }
    printf("=== VKPROBE DONE ===\n");
    return 0;
}
