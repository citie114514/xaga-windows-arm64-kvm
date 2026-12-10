/*
 * venus_mapprobe.c — 找出 venus 映射到底有多少页真正有 backing。
 *
 * 现象：写 1 字节成功、写 4 KiB 成功、写 1 MiB 失败（guest Bad address）。
 * 说明只有一部分地址被真正映射。
 *
 * 做法：在若干偏移处做单字节写，每次写前 fflush，崩溃后串口能看到最后成功的位置。
 * 每次运行会打死 guest，所以一次运行要把所有探测点走完。
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <vulkan/vulkan.h>

static const char *vkres(VkResult r) {
   switch (r) {
   case VK_SUCCESS: return "SUCCESS";
   case VK_ERROR_OUT_OF_HOST_MEMORY: return "OUT_OF_HOST_MEMORY";
   case VK_ERROR_OUT_OF_DEVICE_MEMORY: return "OUT_OF_DEVICE_MEMORY";
   case VK_ERROR_INVALID_EXTERNAL_HANDLE: return "INVALID_EXTERNAL_HANDLE";
   case VK_ERROR_MEMORY_MAP_FAILED: return "MEMORY_MAP_FAILED";
   default: return "other";
   }
}

int main(int argc, char **argv) {
   const size_t ALLOC = 1024 * 1024;   /* 1 MiB */
   uint32_t type = (argc > 1) ? (uint32_t)atoi(argv[1]) : 1;

   VkApplicationInfo ai = { .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
                            .pApplicationName = "venus-mapprobe",
                            .apiVersion = VK_API_VERSION_1_1 };
   VkInstanceCreateInfo ici = { .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
                                .pApplicationInfo = &ai };
   VkInstance inst;
   if (vkCreateInstance(&ici, NULL, &inst) != VK_SUCCESS) {
      printf("vkCreateInstance failed\n");
      return 1;
   }

   uint32_t n = 0;
   vkEnumeratePhysicalDevices(inst, &n, NULL);
   VkPhysicalDevice *pds = calloc(n, sizeof(*pds));
   vkEnumeratePhysicalDevices(inst, &n, pds);
   VkPhysicalDevice pd = pds[0];

   float prio = 1.0f;
   VkDeviceQueueCreateInfo qci = { .sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
                                   .queueCount = 1, .pQueuePriorities = &prio };
   VkDeviceCreateInfo dci = { .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
                              .queueCreateInfoCount = 1, .pQueueCreateInfos = &qci };
   VkDevice dev;
   if (vkCreateDevice(pd, &dci, NULL, &dev) != VK_SUCCESS) {
      printf("vkCreateDevice failed\n");
      return 1;
   }

   VkMemoryAllocateInfo mai = { .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
                                .allocationSize = ALLOC,
                                .memoryTypeIndex = type };
   VkDeviceMemory mem;
   VkResult r = vkAllocateMemory(dev, &mai, NULL, &mem);
   printf("alloc 1 MiB type %u -> %d (%s)\n", type, r, vkres(r));
   fflush(stdout);
   if (r != VK_SUCCESS) return 1;

   void *ptr = NULL;
   r = vkMapMemory(dev, mem, 0, VK_WHOLE_SIZE, 0, &ptr);
   printf("map -> %d (%s) ptr=%p\n", r, vkres(r), ptr);
   fflush(stdout);
   if (r != VK_SUCCESS) return 1;

   /* 二分找边界：先在若干关键点做单字节写 */
   static const size_t points[] = {
      0, 1, 4095, 4096, 4097, 8191, 8192, 12287, 12288,
      16384, 32768, 65536, 131072, 262144, 524288, ALLOC - 1
   };
   const int npts = (int)(sizeof(points) / sizeof(points[0]));
   volatile unsigned char *b = ptr;

   for (int i = 0; i < npts; i++) {
      printf("  写 offset %zu ... ", points[i]);
      fflush(stdout);
      b[points[i]] = (unsigned char)(0x40 + (i & 0x3f));
      printf("OK (读回 0x%02x)\n", b[points[i]]);
      fflush(stdout);
   }

   printf("全部探测点都写成功 —— 整个 1 MiB 都有 backing\n");
   fflush(stdout);
   return 0;
}
