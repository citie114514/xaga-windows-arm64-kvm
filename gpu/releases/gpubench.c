// 最小 Vulkan 显存带宽基准（无 WSI，纯 GPU 拷贝）
#include <vulkan/vulkan.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

#define CHECK(x) do { VkResult _r=(x); if(_r!=VK_SUCCESS){printf("FAIL %s -> %d\n",#x,_r); return 1;} } while(0)
static double now(void){ struct timespec t; clock_gettime(CLOCK_MONOTONIC,&t); return t.tv_sec + t.tv_nsec/1e9; }

int main(int argc, char **argv) {
    int iters = argc > 1 ? atoi(argv[1]) : 100;
    VkDeviceSize SZ = 64ull*1024*1024;

    VkApplicationInfo ai={.sType=VK_STRUCTURE_TYPE_APPLICATION_INFO,.apiVersion=VK_API_VERSION_1_1};
    VkInstanceCreateInfo ici={.sType=VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,.pApplicationInfo=&ai};
    VkInstance inst; CHECK(vkCreateInstance(&ici,NULL,&inst));

    uint32_t n=0; CHECK(vkEnumeratePhysicalDevices(inst,&n,NULL));
    VkPhysicalDevice pd[8]; CHECK(vkEnumeratePhysicalDevices(inst,&n,pd));
    VkPhysicalDeviceProperties pp; vkGetPhysicalDeviceProperties(pd[0],&pp);
    printf("Device: %s\n", pp.deviceName);

    float prio=1.0f;
    VkDeviceQueueCreateInfo qci={.sType=VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,.queueCount=1,.pQueuePriorities=&prio};
    VkDeviceCreateInfo dci={.sType=VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,.queueCreateInfoCount=1,.pQueueCreateInfos=&qci};
    VkDevice dev; CHECK(vkCreateDevice(pd[0],&dci,NULL,&dev));
    VkQueue q; vkGetDeviceQueue(dev,0,0,&q);

    VkPhysicalDeviceMemoryProperties mp; vkGetPhysicalDeviceMemoryProperties(pd[0],&mp);
    uint32_t mt=0;
    for(uint32_t i=0;i<mp.memoryTypeCount;i++)
        if(mp.memoryTypes[i].propertyFlags & VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT){ mt=i; break; }

    VkBuffer bufs[2]; VkDeviceMemory mem[2];
    for(int i=0;i<2;i++){
        VkBufferCreateInfo bci={.sType=VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,.size=SZ,
            .usage=VK_BUFFER_USAGE_TRANSFER_SRC_BIT|VK_BUFFER_USAGE_TRANSFER_DST_BIT};
        CHECK(vkCreateBuffer(dev,&bci,NULL,&bufs[i]));
        VkMemoryRequirements mr; vkGetBufferMemoryRequirements(dev,bufs[i],&mr);
        VkMemoryAllocateInfo mai={.sType=VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,.allocationSize=mr.size,.memoryTypeIndex=mt};
        CHECK(vkAllocateMemory(dev,&mai,NULL,&mem[i]));
        CHECK(vkBindBufferMemory(dev,bufs[i],mem[i],0));
    }

    VkCommandPoolCreateInfo pci={.sType=VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO};
    VkCommandPool pool; CHECK(vkCreateCommandPool(dev,&pci,NULL,&pool));
    VkCommandBufferAllocateInfo cbi={.sType=VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
        .commandPool=pool,.level=VK_COMMAND_BUFFER_LEVEL_PRIMARY,.commandBufferCount=1};
    VkCommandBuffer cb; CHECK(vkAllocateCommandBuffers(dev,&cbi,&cb));

    VkCommandBufferBeginInfo bi={.sType=VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
    CHECK(vkBeginCommandBuffer(cb,&bi));
    for(int i=0;i<iters;i++){
        VkBufferCopy r={.size=SZ};
        vkCmdCopyBuffer(cb,bufs[0],bufs[1],1,&r);
        vkCmdCopyBuffer(cb,bufs[1],bufs[0],1,&r);
    }
    CHECK(vkEndCommandBuffer(cb));

    VkSubmitInfo si={.sType=VK_STRUCTURE_TYPE_SUBMIT_INFO,.commandBufferCount=1,.pCommandBuffers=&cb};

    double t0=now();
    CHECK(vkQueueSubmit(q,1,&si,VK_NULL_HANDLE));
    CHECK(vkQueueWaitIdle(q));
    double dt=now()-t0;

    double bytes = (double)SZ * 2.0 * iters * 2.0;
    printf("iters=%d size=%lluMB time=%.3fs\n", iters, (unsigned long long)(SZ>>20), dt);
    printf("GPU copy bandwidth = %.1f MB/s (%.2f GB/s)\n", bytes/dt/1e6, bytes/dt/1e9);
    return 0;
}
