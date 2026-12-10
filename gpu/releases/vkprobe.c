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

int main(int argc, char **argv)
{
    /* 可选：直接 dlopen 某个 ICD 的 .so，绕过 Android loader */
    const char *libpath = (argc > 1) ? argv[1] : "libvulkan.so";
    void *lib = dlopen(libpath, RTLD_NOW);
    if (!lib) {
        printf("dlopen %s FAILED: %s\n", libpath, dlerror());
        return 1;
    }
    printf("loaded: %s\n", libpath);

    VkResult (*pCreateInstance)(const VkInstanceCreateInfo *, const void *, VkInstance *) = NULL;
    VkResult (*pEnumDevices)(VkInstance, uint32_t *, VkPhysicalDevice *) = NULL;
    void (*pGetProps)(VkPhysicalDevice, VkPhysicalDeviceProperties *) = NULL;

    if (argc > 1) {
        /* ICD 模式：PanVK 之类只导出 vk_icd* 接口，没有 vkCreateInstance */
        typedef VkResult (*PFN_neg)(uint32_t *);
        typedef void *(*PFN_gipa)(VkInstance, const char *);

        PFN_neg neg = (PFN_neg)dlsym(lib, "vk_icdNegotiateLoaderICDInterfaceVersion");
        PFN_gipa gipa = (PFN_gipa)dlsym(lib, "vk_icdGetInstanceProcAddr");
        if (!gipa) {
            printf("not an ICD either (no vk_icdGetInstanceProcAddr)\n");
            return 1;
        }
        if (neg) {
            uint32_t ver = 5;
            VkResult nr = neg(&ver);
            printf("vk_icdNegotiateLoaderICDInterfaceVersion -> %d (ver=%u)\n", (int)nr, ver);
        }
        pCreateInstance = (VkResult (*)(const VkInstanceCreateInfo *, const void *, VkInstance *))
            gipa(NULL, "vkCreateInstance");
        /* 实例级函数要等实例创建后用 gipa(instance, ...) 取 */
        pEnumDevices = NULL;
        pGetProps = NULL;
        printf("ICD global procs: create=%p\n", (void *)pCreateInstance);
    } else {
        pCreateInstance = (VkResult (*)(const VkInstanceCreateInfo *, const void *, VkInstance *))
            dlsym(lib, "vkCreateInstance");
        pEnumDevices = (VkResult (*)(VkInstance, uint32_t *, VkPhysicalDevice *))
            dlsym(lib, "vkEnumeratePhysicalDevices");
        pGetProps = (void (*)(VkPhysicalDevice, VkPhysicalDeviceProperties *))
            dlsym(lib, "vkGetPhysicalDeviceProperties");
    }

    if (!pCreateInstance) {
        printf("no vkCreateInstance\n");
        return 1;
    }

    const char *icd = getenv("VK_ICD_FILENAMES");
    printf("VK_ICD_FILENAMES = %s\n", icd ? icd : "(unset, system default)");

    VkInstanceCreateInfo ci;
    memset(&ci, 0, sizeof(ci));
    ci.sType = 1; /* VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO */

    VkInstance inst = NULL;
    VkResult r = pCreateInstance(&ci, NULL, &inst);
    printf("vkCreateInstance -> %d (inst=%p)\n", (int)r, (void *)inst);
    if (r != VK_SUCCESS) return 1;

    /* ICD 模式下，实例级函数现在才取得到 */
    if (!pEnumDevices || !pGetProps) {
        typedef void *(*PFN_gipa2)(VkInstance, const char *);
        PFN_gipa2 gipa2 = (PFN_gipa2)dlsym(lib, "vk_icdGetInstanceProcAddr");
        if (gipa2) {
            pEnumDevices = (VkResult (*)(VkInstance, uint32_t *, VkPhysicalDevice *))
                gipa2(inst, "vkEnumeratePhysicalDevices");
            pGetProps = (void (*)(VkPhysicalDevice, VkPhysicalDeviceProperties *))
                gipa2(inst, "vkGetPhysicalDeviceProperties");
            printf("instance procs: enum=%p props=%p\n",
                   (void *)pEnumDevices, (void *)pGetProps);
        }
    }
    if (!pEnumDevices || !pGetProps) {
        printf("missing instance-level procs\n");
        return 1;
    }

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
