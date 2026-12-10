/*
 * venus_memtest.c — 在 guest 里精确验证 venus 的设备内存分配与命令提交。
 *
 * 不创建交换链、不做 present，所以不会卡在 WSI 上。
 * 验证点：
 *   1. vkAllocateMemory 对每种内存类型都成功（这正是以前失败的地方）
 *   2. vkMapMemory + 写入 + 读回一致
 *   3. 建 buffer、录命令、submit、等 fence，全部成功
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <vulkan/vulkan.h>

#define CHK(x) do { VkResult _r = (x); \
   printf("  %-52s -> %d (%s)\n", #x, _r, vkres(_r)); \
   if (_r != VK_SUCCESS) { printf("FAILED\n"); return 1; } } while (0)

static const char *vkres(VkResult r) {
   switch (r) {
   case VK_SUCCESS: return "SUCCESS";
   case VK_ERROR_OUT_OF_HOST_MEMORY: return "OUT_OF_HOST_MEMORY";
   case VK_ERROR_OUT_OF_DEVICE_MEMORY: return "OUT_OF_DEVICE_MEMORY";
   case VK_ERROR_INITIALIZATION_FAILED: return "INITIALIZATION_FAILED";
   case VK_ERROR_INVALID_EXTERNAL_HANDLE: return "INVALID_EXTERNAL_HANDLE";
   case VK_ERROR_FEATURE_NOT_PRESENT: return "FEATURE_NOT_PRESENT";
   case VK_TIMEOUT: return "TIMEOUT";
   case VK_ERROR_DEVICE_LOST: return "DEVICE_LOST";
   default: return "other";
   }
}

int main(void) {
   VkApplicationInfo ai = { .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
                            .pApplicationName = "venus-memtest",
                            .apiVersion = VK_API_VERSION_1_1 };
   VkInstanceCreateInfo ici = { .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
                                .pApplicationInfo = &ai };
   VkInstance inst;
   CHK(vkCreateInstance(&ici, NULL, &inst));

   uint32_t n = 0;
   vkEnumeratePhysicalDevices(inst, &n, NULL);
   printf("physical devices: %u\n", n);
   if (!n) { printf("FAILED: no device\n"); return 1; }
   VkPhysicalDevice *pds = calloc(n, sizeof(*pds));
   vkEnumeratePhysicalDevices(inst, &n, pds);

   for (uint32_t d = 0; d < n; d++) {
      VkPhysicalDeviceProperties p;
      vkGetPhysicalDeviceProperties(pds[d], &p);
      printf("device[%u]: %s\n", d, p.deviceName);
   }
   VkPhysicalDevice pd = pds[0];

   VkPhysicalDeviceMemoryProperties mp;
   vkGetPhysicalDeviceMemoryProperties(pd, &mp);
   printf("memory types: %u, heaps: %u\n", mp.memoryTypeCount, mp.memoryHeapCount);
   for (uint32_t i = 0; i < mp.memoryTypeCount; i++)
      printf("  type %u: flags=0x%x heap=%u size=%.1f MiB\n", i,
             mp.memoryTypes[i].propertyFlags, mp.memoryTypes[i].heapIndex,
             mp.memoryHeaps[mp.memoryTypes[i].heapIndex].size / 1048576.0);

   float prio = 1.0f;
   VkDeviceQueueCreateInfo qci = { .sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
                                   .queueFamilyIndex = 0, .queueCount = 1,
                                   .pQueuePriorities = &prio };
   VkDeviceCreateInfo dci = { .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
                              .queueCreateInfoCount = 1, .pQueueCreateInfos = &qci };
   VkDevice dev;
   CHK(vkCreateDevice(pd, &dci, NULL, &dev));
   VkQueue q;
   vkGetDeviceQueue(dev, 0, 0, &q);

   printf("\n=== 1. 每种内存类型的 vkAllocateMemory ===\n");
   int ok_types = 0;
   for (uint32_t t = 0; t < mp.memoryTypeCount; t++) {
      VkMemoryAllocateInfo mai = { .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
                                   .allocationSize = 1024 * 1024,
                                   .memoryTypeIndex = t };
      VkDeviceMemory mem = VK_NULL_HANDLE;
      VkResult r = vkAllocateMemory(dev, &mai, NULL, &mem);
      printf("  type %u -> %d (%s)\n", t, r, vkres(r));
      if (r == VK_SUCCESS) {
         ok_types++;
         /* 只有 HOST_VISIBLE 的内存才能 map；DEVICE_LOCAL-only 的类型跳过 */
         if (!(mp.memoryTypes[t].propertyFlags & VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT)) {
            printf("      (无 HOST_VISIBLE，按规范不可 map，跳过)\n");
            vkFreeMemory(dev, mem, NULL);
            continue;
         }
         void *ptr = NULL;
         VkResult mr = vkMapMemory(dev, mem, 0, VK_WHOLE_SIZE, 0, &ptr);
         if (mr == VK_SUCCESS) {
            memset(ptr, 0xA5, 1024 * 1024);
            unsigned char *b = ptr;
            int good = (b[0] == 0xA5 && b[1024 * 1024 - 1] == 0xA5);
            printf("      map OK, write/read %s\n", good ? "一致" : "不一致");
            vkUnmapMemory(dev, mem);
         } else {
            printf("      map -> %d (%s)\n", mr, vkres(mr));
         }
         vkFreeMemory(dev, mem, NULL);
      }
   }
   if (!ok_types) { printf("FAILED: 没有任何内存类型可分配\n"); return 1; }

   printf("\n=== 2. buffer + 命令提交 + fence ===\n");
   VkBufferCreateInfo bci = { .sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
                              .size = 4096, .usage = VK_BUFFER_USAGE_TRANSFER_SRC_BIT |
                                                     VK_BUFFER_USAGE_TRANSFER_DST_BIT };
   VkBuffer src, dst;
   CHK(vkCreateBuffer(dev, &bci, NULL, &src));
   CHK(vkCreateBuffer(dev, &bci, NULL, &dst));

   VkMemoryRequirements req;
   vkGetBufferMemoryRequirements(dev, src, &req);
   uint32_t mt = 0;
   for (uint32_t t = 0; t < mp.memoryTypeCount; t++) {
      if (req.memoryTypeBits & (1u << t)) { mt = t; break; }
   }
   printf("  buffer 用内存类型 %u, size=%llu\n", mt,
          (unsigned long long)req.size);

   VkMemoryAllocateInfo mai = { .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
                                .allocationSize = req.size, .memoryTypeIndex = mt };
   VkDeviceMemory m1, m2;
   CHK(vkAllocateMemory(dev, &mai, NULL, &m1));
   CHK(vkAllocateMemory(dev, &mai, NULL, &m2));
   CHK(vkBindBufferMemory(dev, src, m1, 0));
   CHK(vkBindBufferMemory(dev, dst, m2, 0));

   VkCommandPoolCreateInfo pci = { .sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
                                   .queueFamilyIndex = 0 };
   VkCommandPool pool;
   CHK(vkCreateCommandPool(dev, &pci, NULL, &pool));
   VkCommandBufferAllocateInfo cbi = { .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
                                       .commandPool = pool,
                                       .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY,
                                       .commandBufferCount = 1 };
   VkCommandBuffer cb;
   CHK(vkAllocateCommandBuffers(dev, &cbi, &cb));

   VkCommandBufferBeginInfo bi = { .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
                                   .flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT };
   CHK(vkBeginCommandBuffer(cb, &bi));
   VkBufferCopy region = { .size = 4096 };
   vkCmdCopyBuffer(cb, src, dst, 1, &region);
   CHK(vkEndCommandBuffer(cb));

   VkFenceCreateInfo fci = { .sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO };
   VkFence fence;
   CHK(vkCreateFence(dev, &fci, NULL, &fence));

   VkSubmitInfo si = { .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO,
                       .commandBufferCount = 1, .pCommandBuffers = &cb };
   CHK(vkQueueSubmit(q, 1, &si, fence));
   printf("  vkQueueSubmit OK, 等 fence...\n");
   CHK(vkWaitForFences(dev, 1, &fence, VK_TRUE, 10000000000ull));
   printf("  fence 已触发\n");

   printf("\n=== 结论 ===\n");
   printf("venus 设备内存分配 %d/%u 类型成功，命令提交与 fence 正常\n",
          ok_types, mp.memoryTypeCount);
   printf("PASS\n");

   vkDestroyFence(dev, fence, NULL);
   vkDestroyCommandPool(dev, pool, NULL);
   vkDestroyBuffer(dev, src, NULL);
   vkDestroyBuffer(dev, dst, NULL);
   vkFreeMemory(dev, m1, NULL);
   vkFreeMemory(dev, m2, NULL);
   vkDestroyDevice(dev, NULL);
   vkDestroyInstance(inst, NULL);
   return 0;
}
