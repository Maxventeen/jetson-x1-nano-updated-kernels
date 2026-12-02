/*
 * Vulkan presentation (WSI) on NVIDIA's r36 driver under GNOME 42.
 *   vk-present wayland   xdg-shell toplevel + VK_KHR_wayland_surface
 *   vk-present xcb       X11 window (Xwayland) + VK_KHR_xcb_surface
 * Steps are printed as they happen: surface, queue support, formats, capabilities, swapchain,
 * then 300 frames presented, each image cleared (vkCmdClearColorImage) to a cycling colour.
 * Build (in /opt/jammy, next to xdg-shell-protocol.c / xdg-shell-client-protocol.h made by
 * wayland-scanner):  gcc -O2 -o vk-present vk-present.c xdg-shell-protocol.c -lvulkan -lwayland-client -lxcb
 */
#define VK_USE_PLATFORM_WAYLAND_KHR
#define VK_USE_PLATFORM_XCB_KHR
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <vulkan/vulkan.h>
#include <wayland-client.h>
#include <xcb/xcb.h>
#include "xdg-shell-client-protocol.h"

#define STEP(...) do { printf(__VA_ARGS__); printf("\n"); fflush(stdout); } while (0)
#define VK(x) do { VkResult r_ = (x); if (r_ != VK_SUCCESS) { STEP("FAIL: %s -> %d", #x, r_); STEP("Result = FAIL"); exit(1); } } while (0)
#define W 640
#define H 480

static struct wl_compositor *comp;
static struct xdg_wm_base *wm;
static int configured;

static void wm_ping(void *d, struct xdg_wm_base *b, uint32_t s) { (void)d; xdg_wm_base_pong(b, s); }
static const struct xdg_wm_base_listener wm_l = { wm_ping };
static void xs_conf(void *d, struct xdg_surface *s, uint32_t serial) { (void)d; xdg_surface_ack_configure(s, serial); configured = 1; }
static const struct xdg_surface_listener xs_l = { xs_conf };
static void tl_conf(void *d, struct xdg_toplevel *t, int32_t w, int32_t h, struct wl_array *s) { (void)d; (void)t; (void)w; (void)h; (void)s; }
static void tl_close(void *d, struct xdg_toplevel *t) { (void)d; (void)t; }
static const struct xdg_toplevel_listener tl_l = { tl_conf, tl_close };
static void reg_global(void *d, struct wl_registry *r, uint32_t name, const char *iface, uint32_t v)
{
	(void)d; (void)v;
	if (!strcmp(iface, "wl_compositor")) comp = wl_registry_bind(r, name, &wl_compositor_interface, 4);
	else if (!strcmp(iface, "xdg_wm_base")) { wm = wl_registry_bind(r, name, &xdg_wm_base_interface, 1); xdg_wm_base_add_listener(wm, &wm_l, NULL); }
}
static void reg_remove(void *d, struct wl_registry *r, uint32_t n) { (void)d; (void)r; (void)n; }
static const struct wl_registry_listener reg_l = { reg_global, reg_remove };

int main(int argc, char **argv)
{
	int wl = !(argc > 1 && !strcmp(argv[1], "xcb"));
	const char *exts[] = { VK_KHR_SURFACE_EXTENSION_NAME, wl ? VK_KHR_WAYLAND_SURFACE_EXTENSION_NAME : VK_KHR_XCB_SURFACE_EXTENSION_NAME };
	VkInstance inst;
	VkSurfaceKHR surf;
	struct wl_display *wd = NULL;

	STEP("WSI: %s", wl ? "wayland" : "xcb");
	VkApplicationInfo app = { VK_STRUCTURE_TYPE_APPLICATION_INFO, NULL, "vk-present", 1, NULL, 0, VK_API_VERSION_1_1 };
	VkInstanceCreateInfo ici = { VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, NULL, 0, &app, 0, NULL, 2, exts };
	VK(vkCreateInstance(&ici, NULL, &inst));

	STEP("step 1: window + surface");
	if (wl) {
		wd = wl_display_connect(NULL);
		if (!wd) { STEP("FAIL: wl_display_connect"); return 1; }
		struct wl_registry *reg = wl_display_get_registry(wd);
		wl_registry_add_listener(reg, &reg_l, NULL);
		wl_display_roundtrip(wd);
		if (!comp || !wm) { STEP("FAIL: no wl_compositor/xdg_wm_base"); return 1; }
		struct wl_surface *ws = wl_compositor_create_surface(comp);
		struct xdg_surface *xs = xdg_wm_base_get_xdg_surface(wm, ws);
		xdg_surface_add_listener(xs, &xs_l, NULL);
		struct xdg_toplevel *tl = xdg_surface_get_toplevel(xs);
		xdg_toplevel_add_listener(tl, &tl_l, NULL);
		xdg_toplevel_set_title(tl, "vk-present (Vulkan, Wayland)");
		wl_surface_commit(ws);
		while (!configured) wl_display_dispatch(wd);
		VkWaylandSurfaceCreateInfoKHR sci = { VK_STRUCTURE_TYPE_WAYLAND_SURFACE_CREATE_INFO_KHR, NULL, 0, wd, ws };
		VK(vkCreateWaylandSurfaceKHR(inst, &sci, NULL, &surf));
	} else {
		xcb_connection_t *c = xcb_connect(NULL, NULL);
		if (xcb_connection_has_error(c)) { STEP("FAIL: xcb_connect"); return 1; }
		xcb_screen_t *scr = xcb_setup_roots_iterator(xcb_get_setup(c)).data;
		xcb_window_t win = xcb_generate_id(c);
		xcb_create_window(c, XCB_COPY_FROM_PARENT, win, scr->root, 0, 0, W, H, 0, XCB_WINDOW_CLASS_INPUT_OUTPUT, scr->root_visual, 0, NULL);
		xcb_change_property(c, XCB_PROP_MODE_REPLACE, win, XCB_ATOM_WM_NAME, XCB_ATOM_STRING, 8, 25, "vk-present (Vulkan, X11)");
		xcb_map_window(c, win);
		xcb_flush(c);
		VkXcbSurfaceCreateInfoKHR sci = { VK_STRUCTURE_TYPE_XCB_SURFACE_CREATE_INFO_KHR, NULL, 0, c, win };
		VK(vkCreateXcbSurfaceKHR(inst, &sci, NULL, &surf));
	}

	uint32_t n = 1;
	VkPhysicalDevice pd;
	vkEnumeratePhysicalDevices(inst, &n, &pd);
	VkPhysicalDeviceProperties pp;
	vkGetPhysicalDeviceProperties(pd, &pp);
	STEP("  GPU: %s", pp.deviceName);

	STEP("step 2: present support");
	uint32_t qn = 0, qf = ~0u, i;
	vkGetPhysicalDeviceQueueFamilyProperties(pd, &qn, NULL);
	VkQueueFamilyProperties qp[8];
	qn = qn > 8 ? 8 : qn;
	vkGetPhysicalDeviceQueueFamilyProperties(pd, &qn, qp);
	for (i = 0; i < qn; i++) {
		VkBool32 sup = 0;
		VK(vkGetPhysicalDeviceSurfaceSupportKHR(pd, i, surf, &sup));
		STEP("  family %u flags 0x%x present %u", i, qp[i].queueFlags, sup);
		if (sup && (qp[i].queueFlags & VK_QUEUE_GRAPHICS_BIT) && qf == ~0u) qf = i;
	}
	if (qf == ~0u) { STEP("FAIL: no graphics queue can present"); STEP("Result = FAIL"); return 1; }

	STEP("step 3: formats / capabilities");
	uint32_t fn = 0;
	VK(vkGetPhysicalDeviceSurfaceFormatsKHR(pd, surf, &fn, NULL));
	VkSurfaceFormatKHR fm[32];
	fn = fn > 32 ? 32 : fn;
	VK(vkGetPhysicalDeviceSurfaceFormatsKHR(pd, surf, &fn, fm));
	for (i = 0; i < fn; i++) STEP("  format %d colorspace %d", fm[i].format, fm[i].colorSpace);
	VkSurfaceCapabilitiesKHR caps;
	VK(vkGetPhysicalDeviceSurfaceCapabilitiesKHR(pd, surf, &caps));
	STEP("  images %u..%u, current %dx%d, usage 0x%x", caps.minImageCount, caps.maxImageCount,
	     caps.currentExtent.width, caps.currentExtent.height, caps.supportedUsageFlags);

	float prio = 1.0f;
	const char *dext[] = { VK_KHR_SWAPCHAIN_EXTENSION_NAME };
	VkDeviceQueueCreateInfo qci = { VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, NULL, 0, qf, 1, &prio };
	VkDeviceCreateInfo dci = { VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, NULL, 0, 1, &qci, 0, NULL, 1, dext, NULL };
	VkDevice dev;
	VK(vkCreateDevice(pd, &dci, NULL, &dev));
	VkQueue q;
	vkGetDeviceQueue(dev, qf, 0, &q);

	STEP("step 4: swapchain");
	VkExtent2D ext = caps.currentExtent.width == 0xFFFFFFFF ? (VkExtent2D){ W, H } : caps.currentExtent;
	uint32_t want = caps.minImageCount + 1;
	if (caps.maxImageCount && want > caps.maxImageCount) want = caps.maxImageCount;
	VkSwapchainCreateInfoKHR sci = { VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR, NULL, 0, surf, want, fm[0].format, fm[0].colorSpace,
		ext, 1, VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT, VK_SHARING_MODE_EXCLUSIVE, 0, NULL,
		VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR, VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR, VK_PRESENT_MODE_FIFO_KHR, VK_TRUE, VK_NULL_HANDLE };
	if (!(caps.supportedCompositeAlpha & VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR))
		sci.compositeAlpha = (VkCompositeAlphaFlagBitsKHR)(caps.supportedCompositeAlpha & -caps.supportedCompositeAlpha);
	VkSwapchainKHR sc;
	VK(vkCreateSwapchainKHR(dev, &sci, NULL, &sc));
	uint32_t ni = 0;
	VK(vkGetSwapchainImagesKHR(dev, sc, &ni, NULL));
	VkImage img[8];
	ni = ni > 8 ? 8 : ni;
	VK(vkGetSwapchainImagesKHR(dev, sc, &ni, img));
	STEP("  %u images %ux%u", ni, ext.width, ext.height);

	VkCommandPoolCreateInfo cpi = { VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO, NULL, VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT, qf };
	VkCommandPool cp;
	VK(vkCreateCommandPool(dev, &cpi, NULL, &cp));
	VkCommandBufferAllocateInfo cbai = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, NULL, cp, VK_COMMAND_BUFFER_LEVEL_PRIMARY, 1 };
	VkCommandBuffer cb;
	VK(vkAllocateCommandBuffers(dev, &cbai, &cb));
	VkSemaphoreCreateInfo semi = { VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO, NULL, 0 };
	VkSemaphore acq, done;
	VK(vkCreateSemaphore(dev, &semi, NULL, &acq));
	VK(vkCreateSemaphore(dev, &semi, NULL, &done));
	VkFenceCreateInfo fci = { VK_STRUCTURE_TYPE_FENCE_CREATE_INFO, NULL, 0 };
	VkFence fence;
	VK(vkCreateFence(dev, &fci, NULL, &fence));

	STEP("step 5: present 300 frames");
	struct timespec t0, t1;
	clock_gettime(CLOCK_MONOTONIC, &t0);
	for (int f = 0; f < 300; f++) {
		uint32_t idx;
		VK(vkAcquireNextImageKHR(dev, sc, UINT64_MAX, acq, VK_NULL_HANDLE, &idx));
		VkCommandBufferBeginInfo bi = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO, NULL, VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT, NULL };
		VK(vkResetCommandBuffer(cb, 0));
		VK(vkBeginCommandBuffer(cb, &bi));
		VkImageSubresourceRange rr = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1 };
		VkImageMemoryBarrier b1 = { VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER, NULL, 0, VK_ACCESS_TRANSFER_WRITE_BIT,
			VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, VK_QUEUE_FAMILY_IGNORED, VK_QUEUE_FAMILY_IGNORED, img[idx], rr };
		vkCmdPipelineBarrier(cb, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0, NULL, 0, NULL, 1, &b1);
		float t = f / 60.0f;
		VkClearColorValue col = { { 0.5f + 0.5f * sinf(t), 0.5f + 0.5f * sinf(t + 2.1f), 0.5f + 0.5f * sinf(t + 4.2f), 1.0f } };
		vkCmdClearColorImage(cb, img[idx], VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, &col, 1, &rr);
		VkImageMemoryBarrier b2 = b1;
		b2.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT; b2.dstAccessMask = 0;
		b2.oldLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL; b2.newLayout = VK_IMAGE_LAYOUT_PRESENT_SRC_KHR;
		vkCmdPipelineBarrier(cb, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, 0, 0, NULL, 0, NULL, 1, &b2);
		VK(vkEndCommandBuffer(cb));
		VkPipelineStageFlags ws = VK_PIPELINE_STAGE_TRANSFER_BIT;
		VkSubmitInfo si = { VK_STRUCTURE_TYPE_SUBMIT_INFO, NULL, 1, &acq, &ws, 1, &cb, 1, &done };
		VK(vkQueueSubmit(q, 1, &si, fence));
		VkPresentInfoKHR pi = { VK_STRUCTURE_TYPE_PRESENT_INFO_KHR, NULL, 1, &done, 1, &sc, &idx, NULL };
		VK(vkQueuePresentKHR(q, &pi));
		VK(vkWaitForFences(dev, 1, &fence, VK_TRUE, UINT64_MAX));
		VK(vkResetFences(dev, 1, &fence));
		if (wd) wl_display_dispatch_pending(wd);
		if (f % 100 == 99) {
			clock_gettime(CLOCK_MONOTONIC, &t1);
			double s = (t1.tv_sec - t0.tv_sec) + (t1.tv_nsec - t0.tv_nsec) / 1e9;
			STEP("  %d frames, %.1f fps", f + 1, (f + 1) / s);
		}
	}
	vkDeviceWaitIdle(dev);
	STEP("Result = PASS");
	return 0;
}
