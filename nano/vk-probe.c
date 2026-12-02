/*
 * does NVIDIA's Vulkan (r36.5.2, 540.5.0) run on the GM20B through nvgpu?
 * Step by step, flushing after each step so a hang shows where it is:
 * instance (no extensions unless VKP_EXT=1: then every instance extension the driver offers),
 * physical devices + properties, logical device + queue, then a compute dispatch that writes
 * i*3+1 into 64K uint32s and is checked on the CPU.
 * Built inside /opt/jammy:  gcc -O2 -o vk-probe vk-probe.c -lvulkan
 * The compute shader is vk-probe.comp, compiled to /opt/nano-gpu/vk-probe.spv.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <vulkan/vulkan.h>

#define STEP(...) do { printf(__VA_ARGS__); printf("\n"); fflush(stdout); } while (0)
#define VK(x) do { VkResult r_ = (x); if (r_ != VK_SUCCESS) { STEP("FAIL: %s -> %d", #x, r_); STEP("Result = FAIL"); return 1; } } while (0)

/* Compute shader, compiled from vk-probe.comp with glslangValidator -V into SPV_PATH:
 *   layout(local_size_x = 64) in; buffer B { uint v[]; }; v[i] = i * 3u + 1u;  */
#define SPV_PATH "/opt/nano-gpu/vk-probe.spv"
static uint32_t *load_spv(size_t *len)
{
	FILE *f = fopen(SPV_PATH, "rb");
	if (!f) return NULL;
	fseek(f, 0, SEEK_END); *len = (size_t)ftell(f); fseek(f, 0, SEEK_SET);
	uint32_t *b = malloc(*len);
	if (fread(b, 1, *len, f) != *len) { free(b); b = NULL; }
	fclose(f);
	return b;
}

int main(void)
{
	const uint32_t N = 65536;
	VkInstance inst;
	uint32_t n = 0, i;

	STEP("step 1: vkCreateInstance");
	VkApplicationInfo app = { VK_STRUCTURE_TYPE_APPLICATION_INFO, NULL, "vk-probe", 1, NULL, 0, VK_API_VERSION_1_1 };
	VkInstanceCreateInfo ici = { VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, NULL, 0, &app, 0, NULL, 0, NULL };
	VkExtensionProperties *ext = NULL;
	const char **names = NULL;
	if (getenv("VKP_EXT")) {
		vkEnumerateInstanceExtensionProperties(NULL, &n, NULL);
		ext = calloc(n, sizeof(*ext)); names = calloc(n, sizeof(*names));
		vkEnumerateInstanceExtensionProperties(NULL, &n, ext);
		for (i = 0; i < n; i++) { names[i] = ext[i].extensionName; STEP("  instance ext %s", names[i]); }
		ici.enabledExtensionCount = n; ici.ppEnabledExtensionNames = names;
	}
	VK(vkCreateInstance(&ici, NULL, &inst));

	STEP("step 2: vkEnumeratePhysicalDevices");
	VK(vkEnumeratePhysicalDevices(inst, &n, NULL));
	STEP("  %u device(s)", n);
	if (!n) { STEP("Result = FAIL"); return 1; }
	VkPhysicalDevice pd[4];
	n = n > 4 ? 4 : n;
	VK(vkEnumeratePhysicalDevices(inst, &n, pd));
	VkPhysicalDeviceProperties pp;
	vkGetPhysicalDeviceProperties(pd[0], &pp);
	STEP("  deviceName %s, type %d, API %u.%u.%u, driver 0x%x, vendor 0x%x device 0x%x",
	     pp.deviceName, pp.deviceType, VK_VERSION_MAJOR(pp.apiVersion), VK_VERSION_MINOR(pp.apiVersion),
	     VK_VERSION_PATCH(pp.apiVersion), pp.driverVersion, pp.vendorID, pp.deviceID);
	VkPhysicalDeviceMemoryProperties mp;
	vkGetPhysicalDeviceMemoryProperties(pd[0], &mp);

	STEP("step 3: vkCreateDevice");
	uint32_t qn = 0, qf = ~0u;
	vkGetPhysicalDeviceQueueFamilyProperties(pd[0], &qn, NULL);
	VkQueueFamilyProperties qp[8];
	qn = qn > 8 ? 8 : qn;
	vkGetPhysicalDeviceQueueFamilyProperties(pd[0], &qn, qp);
	for (i = 0; i < qn; i++) if (qp[i].queueFlags & VK_QUEUE_COMPUTE_BIT) { qf = i; break; }
	STEP("  %u queue families, compute family %u", qn, qf);
	float prio = 1.0f;
	VkDeviceQueueCreateInfo qci = { VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, NULL, 0, qf, 1, &prio };
	VkDeviceCreateInfo dci = { VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, NULL, 0, 1, &qci, 0, NULL, 0, NULL, NULL };
	VkDevice dev;
	VK(vkCreateDevice(pd[0], &dci, NULL, &dev));
	VkQueue q;
	vkGetDeviceQueue(dev, qf, 0, &q);

	STEP("step 4: compute dispatch (%u invocations)", N);
	VkBufferCreateInfo bci = { VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, NULL, 0, N * 4, VK_BUFFER_USAGE_STORAGE_BUFFER_BIT, VK_SHARING_MODE_EXCLUSIVE, 0, NULL };
	VkBuffer buf;
	VK(vkCreateBuffer(dev, &bci, NULL, &buf));
	VkMemoryRequirements mr;
	vkGetBufferMemoryRequirements(dev, buf, &mr);
	uint32_t mt = ~0u;
	for (i = 0; i < mp.memoryTypeCount; i++)
		if ((mr.memoryTypeBits & (1u << i)) &&
		    (mp.memoryTypes[i].propertyFlags & (VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT)) ==
		    (VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT)) { mt = i; break; }
	VkMemoryAllocateInfo mai = { VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, NULL, mr.size, mt };
	VkDeviceMemory mem;
	VK(vkAllocateMemory(dev, &mai, NULL, &mem));
	VK(vkBindBufferMemory(dev, buf, mem, 0));
	uint32_t *p;
	VK(vkMapMemory(dev, mem, 0, N * 4, 0, (void **)&p));
	memset(p, 0, N * 4);

	size_t spv_len = 0;
	uint32_t *spv = load_spv(&spv_len);
	if (!spv) { STEP("FAIL: cannot read %s", SPV_PATH); return 1; }
	VkShaderModuleCreateInfo smci = { VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO, NULL, 0, spv_len, spv };
	VkShaderModule sm;
	VK(vkCreateShaderModule(dev, &smci, NULL, &sm));
	VkDescriptorSetLayoutBinding b = { 0, VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 1, VK_SHADER_STAGE_COMPUTE_BIT, NULL };
	VkDescriptorSetLayoutCreateInfo dlci = { VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO, NULL, 0, 1, &b };
	VkDescriptorSetLayout dsl;
	VK(vkCreateDescriptorSetLayout(dev, &dlci, NULL, &dsl));
	VkPipelineLayoutCreateInfo plci = { VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO, NULL, 0, 1, &dsl, 0, NULL };
	VkPipelineLayout pl;
	VK(vkCreatePipelineLayout(dev, &plci, NULL, &pl));
	VkComputePipelineCreateInfo cpci = { VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO, NULL, 0,
		{ VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, NULL, 0, VK_SHADER_STAGE_COMPUTE_BIT, sm, "main", NULL },
		pl, VK_NULL_HANDLE, 0 };
	VkPipeline pipe;
	VK(vkCreateComputePipelines(dev, VK_NULL_HANDLE, 1, &cpci, NULL, &pipe));
	VkDescriptorPoolSize ps = { VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 1 };
	VkDescriptorPoolCreateInfo dpci = { VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO, NULL, 0, 1, 1, &ps };
	VkDescriptorPool dp;
	VK(vkCreateDescriptorPool(dev, &dpci, NULL, &dp));
	VkDescriptorSetAllocateInfo dsai = { VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO, NULL, dp, 1, &dsl };
	VkDescriptorSet ds;
	VK(vkAllocateDescriptorSets(dev, &dsai, &ds));
	VkDescriptorBufferInfo dbi = { buf, 0, VK_WHOLE_SIZE };
	VkWriteDescriptorSet w = { VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, NULL, ds, 0, 0, 1, VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, NULL, &dbi, NULL };
	vkUpdateDescriptorSets(dev, 1, &w, 0, NULL);
	VkCommandPoolCreateInfo cpi = { VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO, NULL, 0, qf };
	VkCommandPool cp;
	VK(vkCreateCommandPool(dev, &cpi, NULL, &cp));
	VkCommandBufferAllocateInfo cbai = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, NULL, cp, VK_COMMAND_BUFFER_LEVEL_PRIMARY, 1 };
	VkCommandBuffer cb;
	VK(vkAllocateCommandBuffers(dev, &cbai, &cb));
	VkCommandBufferBeginInfo cbbi = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO, NULL, VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT, NULL };
	VK(vkBeginCommandBuffer(cb, &cbbi));
	vkCmdBindPipeline(cb, VK_PIPELINE_BIND_POINT_COMPUTE, pipe);
	vkCmdBindDescriptorSets(cb, VK_PIPELINE_BIND_POINT_COMPUTE, pl, 0, 1, &ds, 0, NULL);
	vkCmdDispatch(cb, N / 64, 1, 1);
	VK(vkEndCommandBuffer(cb));
	VkSubmitInfo si = { VK_STRUCTURE_TYPE_SUBMIT_INFO, NULL, 0, NULL, NULL, 1, &cb, 0, NULL };
	VK(vkQueueSubmit(q, 1, &si, VK_NULL_HANDLE));
	VK(vkQueueWaitIdle(q));
	uint32_t bad = 0;
	for (i = 0; i < N; i++) if (p[i] != i * 3 + 1) bad++;
	STEP("  %u of %u values wrong (p[0]=%u p[1]=%u p[%u]=%u)", bad, N, p[0], p[1], N - 1, p[N - 1]);

	STEP("step 5: teardown");
	vkDestroyDevice(dev, NULL);   /* objects owned by dev are released with it on this test path */
	vkDestroyInstance(inst, NULL);
	STEP("Result = %s", bad ? "FAIL" : "PASS");
	return bad != 0;
}
