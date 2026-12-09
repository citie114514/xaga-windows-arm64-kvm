// 精确定位 venus 下哪个 fence/同步调用失败
#include <vulkan/vulkan.h>
#include <stdio.h>
#include <string.h>

#define T(x) do { VkResult _r=(x); printf("%-42s -> %d%s\n", #x, _r, \
    _r==VK_SUCCESS?"":"  <<< FAIL"); fflush(stdout); } while(0)

int main(void)
{
    VkApplicationInfo ai = {0};
    ai.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO;
    ai.pApplicationName = "fencetest";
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
    fflush(stdout);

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

    VkQueue q;
    vkGetDeviceQueue(dev, 0, 0, &q);

    printf("--- 1. 裸 fence 创建 ---\n");
    VkFenceCreateInfo fci = {0};
    fci.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO;
    VkFence f1 = VK_NULL_HANDLE;
    T(vkCreateFence(dev, &fci, NULL, &f1));
    printf("    f1 = %p\n", (void*)f1);

    printf("--- 2. 空提交（无 fence）---\n");
    VkSubmitInfo si = {0};
    si.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO;
    T(vkQueueSubmit(q, 1, &si, VK_NULL_HANDLE));

    printf("--- 3. QueueWaitIdle ---\n");
    T(vkQueueWaitIdle(q));

    printf("--- 4. 提交带 fence ---\n");
    VkFence f2 = VK_NULL_HANDLE;
    T(vkCreateFence(dev, &fci, NULL, &f2));
    T(vkResetFences(dev, 1, &f2));
    T(vkQueueSubmit(q, 1, &si, f2));

    printf("--- 5. WaitForFences(5s) ---\n");
    T(vkWaitForFences(dev, 1, &f2, VK_TRUE, 5000000000ULL));

    printf("--- 6. GetFenceStatus ---\n");
    T(vkGetFenceStatus(dev, f2));

    printf("--- 7. DeviceWaitIdle ---\n");
    T(vkDeviceWaitIdle(dev));

    printf("ALL DONE\n");
    return 0;
}
