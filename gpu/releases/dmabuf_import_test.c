/*
 * dmabuf_import_test.c — 验证核心假设：
 *   厂商 Mali Vulkan 不能【导出】dma_buf（features=0x4），
 *   但能否【导入】我们自己从 /dev/dma_heap/* 分配的 dma_buf？
 *
 * 如果能导入，DroidDeck 的修复思路（宿主自己分配 + 导入）在本机成立，
 * venus 的设备内存分配就有解。
 *
 * 编译：NDK clang，-lvulkan -ldl
 * 用法：dmabuf_import_test [heap_name]
 */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <linux/dma-heap.h>
#include <vulkan/vulkan.h>

#define TRY(x) do { VkResult _r = (x); printf("  %-46s -> %d (%s)\n", #x, _r, vkres(_r)); if (_r != VK_SUCCESS) return -1; } while (0)

static const char *vkres(VkResult r) {
    switch (r) {
    case VK_SUCCESS: return "VK_SUCCESS";
    case VK_ERROR_OUT_OF_HOST_MEMORY: return "OUT_OF_HOST_MEMORY";
    case VK_ERROR_OUT_OF_DEVICE_MEMORY: return "OUT_OF_DEVICE_MEMORY";
    case VK_ERROR_INITIALIZATION_FAILED: return "INITIALIZATION_FAILED";
    case VK_ERROR_INVALID_EXTERNAL_HANDLE: return "INVALID_EXTERNAL_HANDLE";
    case VK_ERROR_FEATURE_NOT_PRESENT: return "FEATURE_NOT_PRESENT";
    case VK_ERROR_EXTENSION_NOT_PRESENT: return "EXTENSION_NOT_PRESENT";
    default: return "other";
    }
}

/* 从 dma-heap 分配一块 dma_buf，返回 fd；失败返回 -1 */
static int heap_alloc(const char *heap, size_t size) {
    char path[128];
    snprintf(path, sizeof(path), "/dev/dma_heap/%s", heap);
    int h = open(path, O_RDONLY | O_CLOEXEC);
    if (h < 0) { printf("  open %-30s FAILED: %s\n", path, strerror(errno)); return -1; }
    struct dma_heap_allocation_data d = { 0 };
    d.len = size;
    d.fd_flags = O_RDWR | O_CLOEXEC;
    d.heap_flags = 0;
    if (ioctl(h, DMA_HEAP_IOCTL_ALLOC, &d) < 0) {
        printf("  ioctl ALLOC %-24s FAILED: %s\n", heap, strerror(errno));
        close(h);
        return -1;
    }
    close(h);
    printf("  heap %-20s alloc %zu bytes -> fd %llu\n", heap, size, (unsigned long long)d.fd);
    return (int)d.fd;
}

int main(int argc, char **argv) {
    const char *heaps[] = { "system", "system-uncached", "mtk_mm", "mtk_mm-uncached" };
    int nheaps = (int)(sizeof(heaps) / sizeof(heaps[0]));
    if (argc > 1) { heaps[0] = argv[1]; nheaps = 1; }

    printf("=== 1. Vulkan instance ===\n");
    VkApplicationInfo ai = { .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
                             .apiVersion = VK_API_VERSION_1_1 };
    VkInstanceCreateInfo ici = { .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
                                 .pApplicationInfo = &ai };
    VkInstance inst = VK_NULL_HANDLE;
    TRY(vkCreateInstance(&ici, NULL, &inst));

    uint32_t n = 0;
    vkEnumeratePhysicalDevices(inst, &n, NULL);
    printf("  physical devices: %u\n", n);
    if (!n) return 1;
    VkPhysicalDevice *pds = calloc(n, sizeof(*pds));
    vkEnumeratePhysicalDevices(inst, &n, pds);
    VkPhysicalDevice pd = pds[0];

    VkPhysicalDeviceProperties props;
    vkGetPhysicalDeviceProperties(pd, &props);
    printf("  device: %s  api=%u.%u.%u  driver=0x%x\n", props.deviceName,
           VK_VERSION_MAJOR(props.apiVersion), VK_VERSION_MINOR(props.apiVersion),
           VK_VERSION_PATCH(props.apiVersion), props.driverVersion);

    /* 真读 features：用大尾缓冲防止驱动越界写 */
    struct { VkPhysicalDeviceFeatures f; unsigned char tail[2048]; } feat;
    memset(&feat, 0, sizeof(feat));
    vkGetPhysicalDeviceFeatures(pd, &feat.f);
    printf("  features: geometryShader=%d tessellationShader=%d fillModeNonSolid=%d\n",
           feat.f.geometryShader, feat.f.tessellationShader, feat.f.fillModeNonSolid);
    printf("            multiViewport=%d shaderClipDistance=%d shaderCullDistance=%d\n",
           feat.f.multiViewport, feat.f.shaderClipDistance, feat.f.shaderCullDistance);
    printf("            robustBufferAccess=%d dualSrcBlend=%d textureCompressionBC=%d\n",
           feat.f.robustBufferAccess, feat.f.dualSrcBlend, feat.f.textureCompressionBC);

    uint32_t next = 0;
    vkEnumerateDeviceExtensionProperties(pd, NULL, &next, NULL);
    VkExtensionProperties *exts = calloc(next ? next : 1, sizeof(*exts));
    vkEnumerateDeviceExtensionProperties(pd, NULL, &next, exts);
    int has_dmabuf = 0, has_fd = 0, has_dma_buf_only = 0, has_dedicated = 0;
    for (uint32_t i = 0; i < next; i++) {
        if (!strcmp(exts[i].extensionName, VK_EXT_EXTERNAL_MEMORY_DMA_BUF_EXTENSION_NAME)) has_dmabuf = 1;
        if (!strcmp(exts[i].extensionName, VK_KHR_EXTERNAL_MEMORY_FD_EXTENSION_NAME)) has_fd = 1;
        if (!strcmp(exts[i].extensionName, VK_KHR_DEDICATED_ALLOCATION_EXTENSION_NAME)) has_dedicated = 1;
    }
    printf("  exts: dma_buf=%d  external_memory_fd=%d  dedicated=%d  (total %u)\n",
           has_dmabuf, has_fd, has_dedicated, next);

    printf("=== 2. memory types ===\n");
    VkPhysicalDeviceMemoryProperties mp;
    vkGetPhysicalDeviceMemoryProperties(pd, &mp);
    for (uint32_t i = 0; i < mp.memoryTypeCount; i++) {
        VkMemoryType t = mp.memoryTypes[i];
        printf("  type %u: flags=0x%x heap=%u  %s%s%s%s\n", i, t.propertyFlags, t.heapIndex,
               (t.propertyFlags & VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT) ? "DEVICE_LOCAL " : "",
               (t.propertyFlags & VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT) ? "HOST_VISIBLE " : "",
               (t.propertyFlags & VK_MEMORY_PROPERTY_HOST_COHERENT_BIT) ? "HOST_COHERENT " : "",
               (t.propertyFlags & VK_MEMORY_PROPERTY_HOST_CACHED_BIT) ? "HOST_CACHED " : "");
    }

    printf("=== 3. create device ===\n");
    float prio = 1.0f;
    VkDeviceQueueCreateInfo qci = { .sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
                                    .queueCount = 1, .pQueuePriorities = &prio };
    const char *devexts[8]; int ndev = 0;
    if (has_dmabuf) devexts[ndev++] = VK_EXT_EXTERNAL_MEMORY_DMA_BUF_EXTENSION_NAME;
    if (has_fd) devexts[ndev++] = VK_KHR_EXTERNAL_MEMORY_FD_EXTENSION_NAME;
    if (has_dedicated) devexts[ndev++] = VK_KHR_DEDICATED_ALLOCATION_EXTENSION_NAME;
    if (has_fd) devexts[ndev++] = VK_KHR_EXTERNAL_MEMORY_EXTENSION_NAME;
    VkDeviceCreateInfo dci = { .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
                               .queueCreateInfoCount = 1, .pQueueCreateInfos = &qci,
                               .enabledExtensionCount = (uint32_t)ndev,
                               .ppEnabledExtensionNames = devexts };
    VkDevice dev = VK_NULL_HANDLE;
    TRY(vkCreateDevice(pd, &dci, NULL, &dev));

    printf("=== 4. dma_buf 分配 + 导入 ===\n");
    int any_ok = 0;
    for (int h = 0; h < nheaps; h++) {
        printf("--- heap: %s ---\n", heaps[h]);
        int fd = heap_alloc(heaps[h], 4 * 1024 * 1024);
        if (fd < 0) continue;

        struct stat st;
        if (fstat(fd, &st) == 0) printf("  fstat size=%lld\n", (long long)st.st_size);
        if (lseek(fd, 0, SEEK_END) >= 0) printf("  lseek OK\n");
        else printf("  lseek FAILED: %s (AHB 的 fd 就是这样)\n", strerror(errno));

        for (uint32_t t = 0; t < mp.memoryTypeCount; t++) {
            VkImportMemoryFdInfoKHR imp = { .sType = VK_STRUCTURE_TYPE_IMPORT_MEMORY_FD_INFO_KHR,
                                            .handleType = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT,
                                            .fd = fd };
            VkMemoryDedicatedAllocateInfo ded = { .sType = VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO };
            ded.pNext = &imp;
            VkMemoryAllocateInfo mai = { .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
                                         .pNext = &ded,
                                         .allocationSize = 4 * 1024 * 1024,
                                         .memoryTypeIndex = t };
            VkDeviceMemory mem = VK_NULL_HANDLE;
            VkResult r = vkAllocateMemory(dev, &mai, NULL, &mem);
            printf("  import as type %-2u (flags=0x%x) -> %d (%s)%s\n", t,
                   mp.memoryTypes[t].propertyFlags, r, vkres(r), r == VK_SUCCESS ? "  <<< 成功" : "");
            if (r == VK_SUCCESS) {
                any_ok = 1;
                void *ptr = NULL;
                VkResult mr = vkMapMemory(dev, mem, 0, VK_WHOLE_SIZE, 0, &ptr);
                printf("      map -> %d (%s) ptr=%p\n", mr, vkres(mr), ptr);
                if (mr == VK_SUCCESS) vkUnmapMemory(dev, mem);
                vkFreeMemory(dev, mem, NULL);
                break; /* 一个类型成功就够，跳到下一个 heap */
            }
        }
        close(fd);
    }

    printf("\n=== 结论 ===\n");
    printf("dma_buf 导入 %s\n", any_ok ? "可行 —— DroidDeck 的『自己分配再导入』思路在本机成立"
                                      : "不可行 —— 需要另找路径");
    vkDestroyDevice(dev, NULL);
    vkDestroyInstance(inst, NULL);
    return any_ok ? 0 : 2;
}
