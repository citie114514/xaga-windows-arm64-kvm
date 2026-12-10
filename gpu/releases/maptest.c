// 隔离 venus 的「内存映射」问题：只做 分配 -> 绑定 -> 映射 -> 写入
// 与 fence 完全无关，用来确认 vn_MapMemory2 的 VK_ERROR_MEMORY_MAP_FAILED
// 到底发生在哪一步。
#include <vulkan/vulkan.h>
#include <stdio.h>
#include <string.h>

#define T(x) do { VkResult _r=(x); printf("%-52s -> %d%s\n", #x, _r, \
    _r==VK_SUCCESS?"":"  <<< FAIL"); fflush(stdout); } while(0)

int main(void)
{
    VkApplicationInfo ai = {0};
    ai.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO;
    ai.pApplicationName = "maptest";
    ai.apiVersion = VK_API_VERSION_1_1;

    VkInstanceCreateInfo ici = {0};
    ici.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO;
    ici.pApplicationInfo = &ai;

    VkInstance inst;
    T(vkCreateInstance(&ici, NULL, &inst));

    uint32_t n = 0;
    vkEnumeratePhysicalDevices(inst, &n, NULL);
    VkPhysicalDevice pd[8];
    vkEnumeratePhysicalDevices(inst, &n, pd);
    VkPhysicalDeviceProperties pp;
    vkGetPhysicalDeviceProperties(pd[0], &pp);
    printf("Device: %s\n", pp.deviceName);

    float prio = 1.0f;
    VkDeviceQueueCreateInfo qci = {0};
    qci.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO;
    qci.queueFamilyIndex = 0;
    qci.queueCount = 1;
    qci.pQueuePriorities = &prio;

    VkDeviceCreateInfo dci = {0};
    dci.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO;
    dci.queueCreateInfoCount = 1;
    dci.pQueueCreateInfos = &qci;

    VkDevice dev;
    T(vkCreateDevice(pd[0], &dci, NULL, &dev));

    /* 打印内存类型，找一个 HOST_VISIBLE 的 */
    VkPhysicalDeviceMemoryProperties mp;
    vkGetPhysicalDeviceMemoryProperties(pd[0], &mp);
    uint32_t host_idx = UINT32_MAX;
    printf("--- memory types ---\n");
    for (uint32_t i = 0; i < mp.memoryTypeCount; i++) {
        const VkMemoryPropertyFlags f = mp.memoryTypes[i].propertyFlags;
        printf("  [%u] heap=%u flags=0x%x%s%s\n", i,
               mp.memoryTypes[i].heapIndex, f,
               (f & VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT) ? " HOST_VISIBLE" : "",
               (f & VK_MEMORY_PROPERTY_HOST_COHERENT_BIT) ? " COHERENT" : "");
        if ((f & VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT) && host_idx == UINT32_MAX)
            host_idx = i;
    }
    if (host_idx == UINT32_MAX) { printf("no host visible memory type\n"); return 1; }
    printf("using memory type %u\n", host_idx);

    /* 1) 纯 device memory 分配 + 直接 map（不涉及 buffer） */
    VkMemoryAllocateInfo mai = {0};
    mai.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO;
    mai.allocationSize = 4096;
    mai.memoryTypeIndex = host_idx;

    VkDeviceMemory mem = VK_NULL_HANDLE;
    T(vkAllocateMemory(dev, &mai, NULL, &mem));
    printf("    mem = %p\n", (void*)mem);

    void *ptr = NULL;
    T(vkMapMemory(dev, mem, 0, VK_WHOLE_SIZE, 0, &ptr));
    printf("    ptr = %p\n", ptr);
    if (ptr) {
        memset(ptr, 0xA5, 4096);
        printf("    write 4096 bytes OK\n");
        vkUnmapMemory(dev, mem);
        printf("    unmap OK\n");
    }

    /* 2) buffer + bind + map */
    VkBufferCreateInfo bci = {0};
    bci.sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO;
    bci.size = 4096;
    bci.usage = VK_BUFFER_USAGE_TRANSFER_SRC_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT;
    bci.sharingMode = VK_SHARING_MODE_EXCLUSIVE;

    VkBuffer buf = VK_NULL_HANDLE;
    T(vkCreateBuffer(dev, &bci, NULL, &buf));

    VkMemoryRequirements mr;
    vkGetBufferMemoryRequirements(dev, buf, &mr);
    printf("    buffer req: size=%llu align=%llu typeBits=0x%x\n",
           (unsigned long long)mr.size, (unsigned long long)mr.alignment,
           mr.memoryTypeBits);

    VkMemoryAllocateInfo mai2 = {0};
    mai2.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO;
    mai2.allocationSize = mr.size;
    mai2.memoryTypeIndex = host_idx;

    VkDeviceMemory mem2 = VK_NULL_HANDLE;
    T(vkAllocateMemory(dev, &mai2, NULL, &mem2));
    T(vkBindBufferMemory(dev, buf, mem2, 0));

    void *ptr2 = NULL;
    T(vkMapMemory(dev, mem2, 0, VK_WHOLE_SIZE, 0, &ptr2));
    printf("    ptr2 = %p\n", ptr2);
    if (ptr2) {
        memset(ptr2, 0x5A, (size_t)mr.size);
        printf("    write buffer memory OK\n");
        vkUnmapMemory(dev, mem2);
    }

    printf("=== MAPTEST DONE ===\n");
    return 0;
}
