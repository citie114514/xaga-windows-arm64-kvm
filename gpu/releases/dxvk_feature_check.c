/*
 * dxvk_feature_check.c —— 逐项核对 DXVK 的 53 项硬性要求
 *
 * 清单来源：DXVK src/dxvk/dxvk_device_info.cpp 的 getFeatureList()
 *          （过滤第三个参数为 true 的项）
 * 见 gpu/FINDING-dxvk-requirements.md
 *
 * 输出：每项一行 PASS/FAIL，最后给出结论「能否跑 DXVK 1.10.3 / 2.7 / 3.x」
 *
 * 编译（guest 内）：
 *   gcc -O2 -o dxvk_feature_check dxvk_feature_check.c -lvulkan
 *
 * 运行（guest 内，venus 需要 sudo 访问 /dev/dri/renderD128）：
 *   sudo env VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/virtio_icd.json \
 *            VN_PERF=no_fence_feedback ./dxvk_feature_check
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <vulkan/vulkan.h>

static int pass_count = 0;
static int fail_count = 0;
static char fail_list[64][64];
static int fail_n = 0;

static void check(const char *name, VkBool32 have, int required) {
   if (!required) {
      printf("  ----  %-52s (%d)  [可选]\n", name, have);
      return;
   }
   if (have) {
      printf("  PASS  %-52s\n", name);
      pass_count++;
   } else {
      printf("  FAIL  %-52s  <-- 缺失\n", name);
      fail_count++;
      if (fail_n < 64) {
         snprintf(fail_list[fail_n], sizeof(fail_list[0]), "%s", name);
         fail_n++;
      }
   }
}

/* 检查设备扩展是否存在 */
static int has_ext(VkPhysicalDevice pd, const char *name) {
   uint32_t n = 0;
   vkEnumerateDeviceExtensionProperties(pd, NULL, &n, NULL);
   VkExtensionProperties *e = calloc(n ? n : 1, sizeof(*e));
   vkEnumerateDeviceExtensionProperties(pd, NULL, &n, e);
   int found = 0;
   for (uint32_t i = 0; i < n; i++) {
      if (!strcmp(e[i].extensionName, name)) { found = 1; break; }
   }
   free(e);
   return found;
}

int main(void) {
   VkApplicationInfo ai = { .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
                            .pApplicationName = "dxvk-feature-check",
                            .apiVersion = VK_API_VERSION_1_3 };
   VkInstanceCreateInfo ici = { .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
                                .pApplicationInfo = &ai };
   VkInstance inst;
   if (vkCreateInstance(&ici, NULL, &inst) != VK_SUCCESS) {
      printf("vkCreateInstance 失败\n");
      return 1;
   }

   uint32_t nd = 0;
   vkEnumeratePhysicalDevices(inst, &nd, NULL);
   if (!nd) { printf("没有物理设备\n"); return 1; }
   VkPhysicalDevice *pds = calloc(nd, sizeof(*pds));
   vkEnumeratePhysicalDevices(inst, &nd, pds);
   VkPhysicalDevice pd = pds[0];

   VkPhysicalDeviceProperties props;
   vkGetPhysicalDeviceProperties(pd, &props);
   printf("========================================================\n");
   printf("设备: %s\n", props.deviceName);
   printf("API : %u.%u.%u\n", VK_VERSION_MAJOR(props.apiVersion),
          VK_VERSION_MINOR(props.apiVersion), VK_VERSION_PATCH(props.apiVersion));
   printf("========================================================\n\n");

   /* ---- Vulkan 1.0 核心特性 ---- */
   VkPhysicalDeviceFeatures f;
   memset(&f, 0, sizeof(f));
   vkGetPhysicalDeviceFeatures(pd, &f);

   printf("[Vulkan 1.0 核心]\n");
   check("depthBiasClamp", f.depthBiasClamp, 1);
   check("depthClamp", f.depthClamp, 1);
   check("dualSrcBlend", f.dualSrcBlend, 1);
   check("fillModeNonSolid", f.fillModeNonSolid, 1);
   check("fragmentStoresAndAtomics", f.fragmentStoresAndAtomics, 1);
   check("fullDrawIndexUint32", f.fullDrawIndexUint32, 1);
   check("geometryShader", f.geometryShader, 1);
   check("imageCubeArray", f.imageCubeArray, 1);
   check("independentBlend", f.independentBlend, 1);
   check("multiDrawIndirect", f.multiDrawIndirect, 1);
   check("multiViewport", f.multiViewport, 1);
   check("occlusionQueryPrecise", f.occlusionQueryPrecise, 1);
   check("robustBufferAccess", f.robustBufferAccess, 1);
   check("sampleRateShading", f.sampleRateShading, 1);
   check("samplerAnisotropy", f.samplerAnisotropy, 1);
   check("shaderClipDistance", f.shaderClipDistance, 1);
   check("shaderCullDistance", f.shaderCullDistance, 1);
   check("shaderImageGatherExtended", f.shaderImageGatherExtended, 1);
   check("shaderInt16", f.shaderInt16, 1);
   check("shaderInt64", f.shaderInt64, 1);
   check("shaderSampledImageArrayDynamicIndexing",
         f.shaderSampledImageArrayDynamicIndexing, 1);
   check("textureCompressionBC", f.textureCompressionBC, 1);

   /* ---- Vulkan 1.1 ---- */
   VkPhysicalDeviceVulkan11Features f11 = {
      .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES };
   VkPhysicalDeviceFeatures2 f2 = {
      .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, .pNext = &f11 };
   vkGetPhysicalDeviceFeatures2(pd, &f2);

   printf("\n[Vulkan 1.1]\n");
   check("shaderDrawParameters", f11.shaderDrawParameters, 1);
   check("storageBuffer16BitAccess", f11.storageBuffer16BitAccess, 1);

   /* ---- Vulkan 1.2 ---- */
   VkPhysicalDeviceVulkan12Features f12 = {
      .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES };
   f11.pNext = &f12;
   vkGetPhysicalDeviceFeatures2(pd, &f2);

   printf("\n[Vulkan 1.2]\n");
   check("bufferDeviceAddress", f12.bufferDeviceAddress, 1);
   check("descriptorIndexing", f12.descriptorIndexing, 1);
   check("storageBuffer8BitAccess", f12.storageBuffer8BitAccess, 1);
   check("descriptorBindingSampledImageUpdateAfterBind",
         f12.descriptorBindingSampledImageUpdateAfterBind, 1);
   check("descriptorBindingUpdateUnusedWhilePending",
         f12.descriptorBindingUpdateUnusedWhilePending, 1);
   check("descriptorBindingPartiallyBound", f12.descriptorBindingPartiallyBound, 1);
   check("hostQueryReset", f12.hostQueryReset, 1);
   check("runtimeDescriptorArray", f12.runtimeDescriptorArray, 1);
   check("samplerMirrorClampToEdge", f12.samplerMirrorClampToEdge, 1);
   check("scalarBlockLayout", f12.scalarBlockLayout, 1);
   check("shaderInt8", f12.shaderInt8, 1);
   check("timelineSemaphore", f12.timelineSemaphore, 1);
   check("uniformBufferStandardLayout", f12.uniformBufferStandardLayout, 1);
   check("vulkanMemoryModel", f12.vulkanMemoryModel, 1);

   /* ---- Vulkan 1.3 ---- */
   VkPhysicalDeviceVulkan13Features f13 = {
      .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES };
   f12.pNext = &f13;
   vkGetPhysicalDeviceFeatures2(pd, &f2);

   printf("\n[Vulkan 1.3]\n");
   check("inlineUniformBlock", f13.inlineUniformBlock, 1);
   check("computeFullSubgroups", f13.computeFullSubgroups, 1);
   check("dynamicRendering", f13.dynamicRendering, 1);
   check("maintenance4", f13.maintenance4, 1);
   check("shaderDemoteToHelperInvocation", f13.shaderDemoteToHelperInvocation, 1);
   check("shaderZeroInitializeWorkgroupMemory",
         f13.shaderZeroInitializeWorkgroupMemory, 1);
   check("subgroupSizeControl", f13.subgroupSizeControl, 1);
   check("synchronization2", f13.synchronization2, 1);

   /* ---- 扩展 ---- */
   printf("\n[扩展]\n");
   int has_depth_clip = has_ext(pd, "VK_EXT_depth_clip_enable");
   int has_robust2    = has_ext(pd, "VK_EXT_robustness2");
   int has_lson       = has_ext(pd, "VK_KHR_load_store_op_none");
   int has_mnt5       = has_ext(pd, "VK_KHR_maintenance5");
   int has_mnt6       = has_ext(pd, "VK_KHR_maintenance6");
   int has_swapchain  = has_ext(pd, "VK_KHR_swapchain");

   check("VK_EXT_depth_clip_enable", has_depth_clip, 1);
   check("VK_EXT_robustness2", has_robust2, 1);
   check("VK_KHR_load_store_op_none", has_lson, 1);
   check("VK_KHR_maintenance5", has_mnt5, 1);
   check("VK_KHR_maintenance6", has_mnt6, 1);
   check("VK_KHR_swapchain", has_swapchain, 1);

   /* ---- 结论 ---- */
   printf("\n========================================================\n");
   printf("PASS %d  /  FAIL %d\n", pass_count, fail_count);
   if (fail_n) {
      printf("\n缺失项：\n");
      for (int i = 0; i < fail_n; i++)
         printf("  - %s\n", fail_list[i]);
   }

   printf("\n--- DXVK 版本判断 ---\n");
   if (fail_count == 0) {
      printf("全部满足 -> 可以跑 DXVK 3.x（master）\n");
   } else if (has_mnt5 && has_mnt6 && has_lson && has_robust2 && has_depth_clip) {
      printf("扩展齐备但核心特性有缺 -> 需看缺的是哪些（多数可从 1.10.3 兼容）\n");
   } else if (!has_mnt5) {
      printf("缺 VK_KHR_maintenance5 -> 最高只能跑 DXVK 1.10.3\n");
      printf("  （要上 2.7+ 需给兼容层加 maintenance5 空实现，或升 Mali 驱动）\n");
   }
   printf("========================================================\n");

   free(pds);
   vkDestroyInstance(inst, NULL);
   return fail_count ? 2 : 0;
}
