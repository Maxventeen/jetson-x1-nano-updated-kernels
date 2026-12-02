/*
 * VK_LAYER_NANO_wsi: Vulkan window-system integration for NVIDIA's r36 driver on the mainline
 * Jetson Nano.
 *
 * r36's Tegra Vulkan driver implements surfaces and swapchains on the legacy Tegra display
 * library (libnvdc, /dev/tegra_dc_ctrl), which mainline does not have (display is tegra-drm):
 * surface queries crash or fail. Rendering and compute work. This implicit layer takes over
 * every surface and swapchain entry point and never calls the driver's WSI:
 *   - surfaces: Wayland (wl_display + wl_surface), XCB, Xlib (through libX11-xcb);
 *   - swapchain images are ordinary driver VkImages the application renders into;
 *   - vkQueuePresentKHR copies the image into a host-visible buffer on the application's queue,
 *     waits for it, and hands the pixels to the window system: a wl_shm buffer (FIFO pacing
 *     with wl_surface.frame callbacks) or xcb_put_image.
 * One GPU-to-CPU copy per frame; formats B8G8R8A8_UNORM/SRGB (= wl_shm/X11 32-bit BGRX).
 * NANO_WSI_DEBUG=1 logs to stderr. Disable with NANO_WSI_DISABLE=1 (implicit layer manifest).
 *
 * Build (in /opt/jammy):
 *   gcc -O2 -shared -fPIC -o libVkLayer_nano_wsi.so nano-wsi-layer.c -lwayland-client -lxcb -ldl -lpthread
 */
#define _GNU_SOURCE
#define VK_USE_PLATFORM_WAYLAND_KHR
#define VK_USE_PLATFORM_XCB_KHR
#define VK_USE_PLATFORM_XLIB_KHR
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include <vulkan/vulkan.h>
#include <vulkan/vk_layer.h>
#include <wayland-client.h>
#include <xcb/xcb.h>

#define EXPORT __attribute__((visibility("default")))
#define NIMG_MAX 8

static int dbg_on = -1;
static void dbg(const char *fmt, ...)
{
	if (dbg_on < 0) { const char *e = getenv("NANO_WSI_DEBUG"); dbg_on = e && *e == '1'; }
	if (!dbg_on) return;
	va_list ap; va_start(ap, fmt);
	fprintf(stderr, "nano-wsi: "); vfprintf(stderr, fmt, ap); fprintf(stderr, "\n");
	va_end(ap);
}

static void *key(const void *dispatchable) { return *(void **)dispatchable; }

/* ---------------------------------------------------------------- instance / device data */

struct inst {
	void *key;
	VkInstance instance;
	PFN_vkGetInstanceProcAddr gipa;
	PFN_vkDestroyInstance DestroyInstance;
	PFN_vkGetPhysicalDeviceQueueFamilyProperties GetPhysicalDeviceQueueFamilyProperties;
	PFN_vkGetPhysicalDeviceMemoryProperties GetPhysicalDeviceMemoryProperties;
	PFN_vkGetPhysicalDeviceFormatProperties GetPhysicalDeviceFormatProperties;
	struct inst *next;
};

struct dev {
	void *key;
	VkDevice device;
	VkPhysicalDevice pdev;
	struct inst *in;
	PFN_vkGetDeviceProcAddr gdpa;
	VkPhysicalDeviceMemoryProperties memprops;
	VkQueue internal_queue;           /* for signalling acquire semaphores/fences */
	struct { VkQueue q; uint32_t family; } queues[16];
	int nqueues;
	pthread_mutex_t lock;
#define F(n) PFN_vk##n n
	F(DestroyDevice); F(GetDeviceQueue); F(GetDeviceQueue2); F(CreateImage); F(DestroyImage);
	F(GetImageMemoryRequirements); F(AllocateMemory); F(FreeMemory); F(BindImageMemory);
	F(CreateBuffer); F(DestroyBuffer); F(GetBufferMemoryRequirements); F(BindBufferMemory);
	F(MapMemory); F(UnmapMemory); F(InvalidateMappedMemoryRanges); F(CreateCommandPool);
	F(DestroyCommandPool); F(AllocateCommandBuffers); F(BeginCommandBuffer); F(EndCommandBuffer);
	F(CmdPipelineBarrier); F(CmdCopyImageToBuffer); F(QueueSubmit); F(CreateFence); F(DestroyFence);
	F(WaitForFences); F(ResetFences); F(DeviceWaitIdle);
#undef F
	struct dev *next;
};

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static struct inst *g_inst;
static struct dev *g_dev;

static struct inst *inst_of(const void *h)
{
	void *k = key(h);
	pthread_mutex_lock(&g_lock);
	struct inst *i = g_inst;
	while (i && i->key != k) i = i->next;
	if (!i && g_inst && !g_inst->next) i = g_inst;    /* single instance: use it */
	pthread_mutex_unlock(&g_lock);
	if (!i) dbg("no instance for handle %p", h);
	return i;
}

static struct dev *dev_of(const void *h)
{
	void *k = key(h);
	pthread_mutex_lock(&g_lock);
	struct dev *d = g_dev;
	while (d && d->key != k) d = d->next;
	if (!d && g_dev && !g_dev->next) d = g_dev;        /* single device: use it */
	pthread_mutex_unlock(&g_lock);
	if (!d) dbg("no device for handle %p", h);
	return d;
}

/* ---------------------------------------------------------------- surfaces */

enum { S_WAYLAND = 1, S_XCB = 2 };

struct surf {
	int type;
	/* wayland */
	struct wl_display *wl_dpy;
	struct wl_surface *wl_surf;
	struct wl_event_queue *wl_queue;
	struct wl_shm *wl_shm;
	/* xcb */
	xcb_connection_t *xcb;
	xcb_window_t win;
	xcb_gcontext_t gc;
	uint8_t depth;
	int checked;
};

static void reg_global(void *data, struct wl_registry *r, uint32_t name, const char *iface, uint32_t v)
{
	struct surf *s = data;
	(void)v;
	if (!strcmp(iface, "wl_shm"))
		s->wl_shm = wl_registry_bind(r, name, &wl_shm_interface, 1);
}
static void reg_remove(void *d, struct wl_registry *r, uint32_t n) { (void)d; (void)r; (void)n; }
static const struct wl_registry_listener reg_listener = { reg_global, reg_remove };

static VkResult VKAPI_CALL CreateWaylandSurfaceKHR(VkInstance instance, const VkWaylandSurfaceCreateInfoKHR *ci,
						   const VkAllocationCallbacks *a, VkSurfaceKHR *out)
{
	(void)instance; (void)a;
	struct surf *s = calloc(1, sizeof(*s));
	if (!s) return VK_ERROR_OUT_OF_HOST_MEMORY;
	s->type = S_WAYLAND;
	s->wl_dpy = ci->display;
	s->wl_surf = ci->surface;
	s->wl_queue = wl_display_create_queue(s->wl_dpy);
	struct wl_display *wrap = wl_proxy_create_wrapper(s->wl_dpy);
	wl_proxy_set_queue((struct wl_proxy *)wrap, s->wl_queue);
	struct wl_registry *reg = wl_display_get_registry(wrap);
	wl_proxy_wrapper_destroy(wrap);
	wl_registry_add_listener(reg, &reg_listener, s);
	wl_display_roundtrip_queue(s->wl_dpy, s->wl_queue);
	wl_registry_destroy(reg);
	if (!s->wl_shm) { dbg("no wl_shm"); free(s); return VK_ERROR_INITIALIZATION_FAILED; }
	*out = (VkSurfaceKHR)(uintptr_t)s;
	dbg("wayland surface %p", (void *)s);
	return VK_SUCCESS;
}

static VkResult make_xcb_surface(xcb_connection_t *c, xcb_window_t w, VkSurfaceKHR *out)
{
	struct surf *s = calloc(1, sizeof(*s));
	if (!s) return VK_ERROR_OUT_OF_HOST_MEMORY;
	s->type = S_XCB;
	s->xcb = c;
	s->win = w;
	s->gc = xcb_generate_id(c);
	xcb_create_gc(c, s->gc, w, 0, NULL);
	s->depth = 24;
	xcb_get_geometry_reply_t *g = xcb_get_geometry_reply(c, xcb_get_geometry(c, w), NULL);
	if (g) { s->depth = g->depth; free(g); }
	*out = (VkSurfaceKHR)(uintptr_t)s;
	dbg("xcb surface %p window 0x%x depth %u", (void *)s, w, s->depth);
	return VK_SUCCESS;
}

static VkResult VKAPI_CALL CreateXcbSurfaceKHR(VkInstance instance, const VkXcbSurfaceCreateInfoKHR *ci,
					       const VkAllocationCallbacks *a, VkSurfaceKHR *out)
{
	(void)instance; (void)a;
	return make_xcb_surface(ci->connection, ci->window, out);
}

static VkResult VKAPI_CALL CreateXlibSurfaceKHR(VkInstance instance, const VkXlibSurfaceCreateInfoKHR *ci,
						const VkAllocationCallbacks *a, VkSurfaceKHR *out)
{
	(void)instance; (void)a;
	static xcb_connection_t *(*get)(Display *);
	if (!get) {
		void *h = dlopen("libX11-xcb.so.1", RTLD_NOW | RTLD_GLOBAL);
		if (h) get = (xcb_connection_t *(*)(Display *))dlsym(h, "XGetXCBConnection");
	}
	if (!get) { dbg("libX11-xcb missing"); return VK_ERROR_INITIALIZATION_FAILED; }
	return make_xcb_surface(get(ci->dpy), (xcb_window_t)ci->window, out);
}

static void VKAPI_CALL DestroySurfaceKHR(VkInstance instance, VkSurfaceKHR surface, const VkAllocationCallbacks *a)
{
	(void)instance; (void)a;
	struct surf *s = (struct surf *)(uintptr_t)surface;
	if (!s) return;
	if (s->type == S_WAYLAND) {
		if (s->wl_shm) wl_shm_destroy(s->wl_shm);
		wl_event_queue_destroy(s->wl_queue);
	} else if (s->type == S_XCB) {
		xcb_free_gc(s->xcb, s->gc);
	}
	free(s);
}

static VkBool32 family_ok(VkPhysicalDevice pd, uint32_t family)
{
	struct inst *in = inst_of(pd);
	uint32_t n = 0;
	VkQueueFamilyProperties qp[16];
	in->GetPhysicalDeviceQueueFamilyProperties(pd, &n, NULL);
	n = n > 16 ? 16 : n;
	in->GetPhysicalDeviceQueueFamilyProperties(pd, &n, qp);
	return family < n && (qp[family].queueFlags & (VK_QUEUE_GRAPHICS_BIT | VK_QUEUE_COMPUTE_BIT | VK_QUEUE_TRANSFER_BIT));
}

static VkResult VKAPI_CALL GetPhysicalDeviceSurfaceSupportKHR(VkPhysicalDevice pd, uint32_t family, VkSurfaceKHR s, VkBool32 *sup)
{
	(void)s;
	*sup = family_ok(pd, family);
	return VK_SUCCESS;
}

static VkBool32 VKAPI_CALL GetPhysicalDeviceWaylandPresentationSupportKHR(VkPhysicalDevice pd, uint32_t family, struct wl_display *d)
{
	(void)d;
	return family_ok(pd, family);
}

static VkBool32 VKAPI_CALL GetPhysicalDeviceXcbPresentationSupportKHR(VkPhysicalDevice pd, uint32_t family,
								      xcb_connection_t *c, xcb_visualid_t v)
{
	(void)c; (void)v;
	return family_ok(pd, family);
}

static VkBool32 VKAPI_CALL GetPhysicalDeviceXlibPresentationSupportKHR(VkPhysicalDevice pd, uint32_t family, Display *d, VisualID v)
{
	(void)d; (void)v;
	return family_ok(pd, family);
}

static void surface_caps(struct surf *s, VkSurfaceCapabilitiesKHR *c)
{
	memset(c, 0, sizeof(*c));
	c->minImageCount = 2;
	c->maxImageCount = NIMG_MAX;
	c->currentExtent.width = c->currentExtent.height = 0xFFFFFFFF;
	if (s->type == S_XCB) {
		xcb_get_geometry_reply_t *g = xcb_get_geometry_reply(s->xcb, xcb_get_geometry(s->xcb, s->win), NULL);
		if (g) { c->currentExtent.width = g->width; c->currentExtent.height = g->height; free(g); }
	}
	c->minImageExtent.width = c->minImageExtent.height = 1;
	c->maxImageExtent.width = c->maxImageExtent.height = 16384;
	c->maxImageArrayLayers = 1;
	c->supportedTransforms = c->currentTransform = VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR;
	c->supportedCompositeAlpha = VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR | VK_COMPOSITE_ALPHA_INHERIT_BIT_KHR;
	c->supportedUsageFlags = VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT |
				 VK_IMAGE_USAGE_TRANSFER_SRC_BIT | VK_IMAGE_USAGE_SAMPLED_BIT | VK_IMAGE_USAGE_STORAGE_BIT;
}

static VkResult VKAPI_CALL GetPhysicalDeviceSurfaceCapabilitiesKHR(VkPhysicalDevice pd, VkSurfaceKHR surface, VkSurfaceCapabilitiesKHR *c)
{
	(void)pd;
	surface_caps((struct surf *)(uintptr_t)surface, c);
	return VK_SUCCESS;
}

static VkResult VKAPI_CALL GetPhysicalDeviceSurfaceCapabilities2KHR(VkPhysicalDevice pd, const VkPhysicalDeviceSurfaceInfo2KHR *si,
								    VkSurfaceCapabilities2KHR *c)
{
	(void)pd;
	surface_caps((struct surf *)(uintptr_t)si->surface, &c->surfaceCapabilities);
	return VK_SUCCESS;
}

/* VK_EXT_display_surface_counter: same capabilities, no counters (vulkaninfo queries it) */
static VkResult VKAPI_CALL GetPhysicalDeviceSurfaceCapabilities2EXT(VkPhysicalDevice pd, VkSurfaceKHR surface, VkSurfaceCapabilities2EXT *c)
{
	VkSurfaceCapabilitiesKHR k;
	(void)pd;
	surface_caps((struct surf *)(uintptr_t)surface, &k);
	c->minImageCount = k.minImageCount; c->maxImageCount = k.maxImageCount;
	c->currentExtent = k.currentExtent; c->minImageExtent = k.minImageExtent; c->maxImageExtent = k.maxImageExtent;
	c->maxImageArrayLayers = k.maxImageArrayLayers; c->supportedTransforms = k.supportedTransforms;
	c->currentTransform = k.currentTransform; c->supportedCompositeAlpha = k.supportedCompositeAlpha;
	c->supportedUsageFlags = k.supportedUsageFlags; c->supportedSurfaceCounters = 0;
	return VK_SUCCESS;
}

static VkResult VKAPI_CALL GetDeviceGroupSurfacePresentModesKHR(VkDevice device, VkSurfaceKHR surface, VkDeviceGroupPresentModeFlagsKHR *m)
{
	(void)device; (void)surface;
	*m = VK_DEVICE_GROUP_PRESENT_MODE_LOCAL_BIT_KHR;
	return VK_SUCCESS;
}

static const VkSurfaceFormatKHR formats[] = {
	{ VK_FORMAT_B8G8R8A8_UNORM, VK_COLOR_SPACE_SRGB_NONLINEAR_KHR },
	{ VK_FORMAT_B8G8R8A8_SRGB, VK_COLOR_SPACE_SRGB_NONLINEAR_KHR },
};
#define NFMT (sizeof(formats) / sizeof(formats[0]))

static VkResult VKAPI_CALL GetPhysicalDeviceSurfaceFormatsKHR(VkPhysicalDevice pd, VkSurfaceKHR s, uint32_t *n, VkSurfaceFormatKHR *f)
{
	(void)pd; (void)s;
	if (!f) { *n = NFMT; return VK_SUCCESS; }
	uint32_t k = *n < NFMT ? *n : NFMT;
	memcpy(f, formats, k * sizeof(*f));
	*n = k;
	return k < NFMT ? VK_INCOMPLETE : VK_SUCCESS;
}

static VkResult VKAPI_CALL GetPhysicalDeviceSurfaceFormats2KHR(VkPhysicalDevice pd, const VkPhysicalDeviceSurfaceInfo2KHR *si,
							       uint32_t *n, VkSurfaceFormat2KHR *f)
{
	(void)pd; (void)si;
	if (!f) { *n = NFMT; return VK_SUCCESS; }
	uint32_t k = *n < NFMT ? *n : NFMT;
	for (uint32_t i = 0; i < k; i++) f[i].surfaceFormat = formats[i];
	*n = k;
	return k < NFMT ? VK_INCOMPLETE : VK_SUCCESS;
}

static VkResult VKAPI_CALL GetPhysicalDeviceSurfacePresentModesKHR(VkPhysicalDevice pd, VkSurfaceKHR s, uint32_t *n, VkPresentModeKHR *m)
{
	(void)pd;
	struct surf *sf = (struct surf *)(uintptr_t)s;
	VkPresentModeKHR modes[2] = { VK_PRESENT_MODE_FIFO_KHR, VK_PRESENT_MODE_IMMEDIATE_KHR };
	uint32_t total = sf && sf->type == S_WAYLAND ? 2 : 2;
	if (!m) { *n = total; return VK_SUCCESS; }
	uint32_t k = *n < total ? *n : total;
	memcpy(m, modes, k * sizeof(*m));
	*n = k;
	return k < total ? VK_INCOMPLETE : VK_SUCCESS;
}

static VkResult VKAPI_CALL GetPhysicalDevicePresentRectanglesKHR(VkPhysicalDevice pd, VkSurfaceKHR s, uint32_t *n, VkRect2D *r)
{
	VkSurfaceCapabilitiesKHR c;
	(void)pd;
	surface_caps((struct surf *)(uintptr_t)s, &c);
	if (!r) { *n = 1; return VK_SUCCESS; }
	if (*n < 1) return VK_INCOMPLETE;
	r[0].offset.x = r[0].offset.y = 0;
	r[0].extent = c.currentExtent.width == 0xFFFFFFFF ? (VkExtent2D){ 16384, 16384 } : c.currentExtent;
	*n = 1;
	return VK_SUCCESS;
}

/* ---------------------------------------------------------------- swapchain */

struct wlbuf {
	struct wl_buffer *buf;
	void *map;
	int busy;
};

struct swapchain {
	struct dev *d;
	struct surf *s;
	VkExtent2D ext;
	VkFormat fmt;
	VkPresentModeKHR mode;
	uint32_t n;
	VkImage img[NIMG_MAX];
	VkDeviceMemory imem[NIMG_MAX];
	int acquired[NIMG_MAX];
	uint32_t next;
	VkBuffer stage;                  /* one staging buffer: presents are serialised */
	VkDeviceMemory smem;
	void *smap;
	int scoherent;
	VkCommandPool pool;
	uint32_t pool_family;
	VkCommandBuffer cmd[NIMG_MAX];
	VkFence fence;
	/* wayland */
	int shm_fd;
	void *shm_map;
	size_t shm_size;
	struct wl_shm_pool *pool_wl;
	struct wlbuf wb[NIMG_MAX + 1];
	int nwb;
	struct wl_callback *frame_cb;
	int frame_pending;
	struct wl_surface *surf_wrap;
};

static uint32_t memtype(struct dev *d, uint32_t bits, VkMemoryPropertyFlags want, VkMemoryPropertyFlags nice)
{
	uint32_t best = ~0u;
	for (uint32_t i = 0; i < d->memprops.memoryTypeCount; i++) {
		VkMemoryPropertyFlags f = d->memprops.memoryTypes[i].propertyFlags;
		if (!(bits & (1u << i)) || (f & want) != want) continue;
		if ((f & nice) == nice) return i;
		if (best == ~0u) best = i;
	}
	return best;
}

static void buf_release(void *data, struct wl_buffer *b) { (void)b; ((struct wlbuf *)data)->busy = 0; }
static const struct wl_buffer_listener buf_listener = { buf_release };

static void frame_done(void *data, struct wl_callback *cb, uint32_t t)
{
	(void)t;
	struct swapchain *sc = data;
	wl_callback_destroy(cb);
	sc->frame_cb = NULL;
	sc->frame_pending = 0;
}
static const struct wl_callback_listener frame_listener = { frame_done };

static void destroy_sc(struct swapchain *sc)
{
	struct dev *d = sc->d;
	if (!sc) return;
	d->DeviceWaitIdle(d->device);
	for (uint32_t i = 0; i < sc->n; i++) {
		if (sc->img[i]) d->DestroyImage(d->device, sc->img[i], NULL);
		if (sc->imem[i]) d->FreeMemory(d->device, sc->imem[i], NULL);
	}
	if (sc->pool) d->DestroyCommandPool(d->device, sc->pool, NULL);
	if (sc->fence) d->DestroyFence(d->device, sc->fence, NULL);
	if (sc->stage) d->DestroyBuffer(d->device, sc->stage, NULL);
	if (sc->smem) { d->UnmapMemory(d->device, sc->smem); d->FreeMemory(d->device, sc->smem, NULL); }
	if (sc->s && sc->s->type == S_WAYLAND) {
		if (sc->frame_cb) wl_callback_destroy(sc->frame_cb);
		for (int i = 0; i < sc->nwb; i++) if (sc->wb[i].buf) wl_buffer_destroy(sc->wb[i].buf);
		if (sc->pool_wl) wl_shm_pool_destroy(sc->pool_wl);
		if (sc->surf_wrap) wl_proxy_wrapper_destroy(sc->surf_wrap);
		if (sc->shm_map) munmap(sc->shm_map, sc->shm_size);
		if (sc->shm_fd >= 0) close(sc->shm_fd);
	}
	free(sc);
}

static VkResult VKAPI_CALL CreateSwapchainKHR(VkDevice device, const VkSwapchainCreateInfoKHR *ci,
					      const VkAllocationCallbacks *a, VkSwapchainKHR *out)
{
	(void)a;
	struct dev *d = dev_of(device);
	struct swapchain *sc = calloc(1, sizeof(*sc));
	VkResult r;
	if (!sc) return VK_ERROR_OUT_OF_HOST_MEMORY;
	sc->d = d;
	sc->s = (struct surf *)(uintptr_t)ci->surface;
	sc->ext = ci->imageExtent;
	sc->fmt = ci->imageFormat;
	sc->mode = ci->presentMode;
	sc->n = ci->minImageCount < 2 ? 2 : ci->minImageCount;
	if (sc->n > NIMG_MAX) sc->n = NIMG_MAX;
	sc->shm_fd = -1;
	uint32_t w = sc->ext.width, h = sc->ext.height;
	dbg("create swapchain %ux%u format %d, %u images, mode %d", w, h, sc->fmt, sc->n, sc->mode);

	for (uint32_t i = 0; i < sc->n; i++) {
		VkImageCreateInfo ic = { VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO, NULL, 0, VK_IMAGE_TYPE_2D, sc->fmt,
			{ w, h, 1 }, 1, ci->imageArrayLayers ? ci->imageArrayLayers : 1, VK_SAMPLE_COUNT_1_BIT,
			VK_IMAGE_TILING_OPTIMAL, ci->imageUsage | VK_IMAGE_USAGE_TRANSFER_SRC_BIT,
			ci->imageSharingMode, ci->queueFamilyIndexCount, ci->pQueueFamilyIndices, VK_IMAGE_LAYOUT_UNDEFINED };
		if ((r = d->CreateImage(device, &ic, NULL, &sc->img[i])) != VK_SUCCESS) goto fail;
		VkMemoryRequirements mr;
		d->GetImageMemoryRequirements(device, sc->img[i], &mr);
		VkMemoryAllocateInfo ai = { VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, NULL, mr.size,
			memtype(d, mr.memoryTypeBits, 0, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT) };
		if ((r = d->AllocateMemory(device, &ai, NULL, &sc->imem[i])) != VK_SUCCESS) goto fail;
		if ((r = d->BindImageMemory(device, sc->img[i], sc->imem[i], 0)) != VK_SUCCESS) goto fail;
	}

	VkDeviceSize sz = (VkDeviceSize)w * h * 4;
	VkBufferCreateInfo bc = { VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, NULL, 0, sz, VK_BUFFER_USAGE_TRANSFER_DST_BIT,
				  VK_SHARING_MODE_EXCLUSIVE, 0, NULL };
	if ((r = d->CreateBuffer(device, &bc, NULL, &sc->stage)) != VK_SUCCESS) goto fail;
	VkMemoryRequirements mr;
	d->GetBufferMemoryRequirements(device, sc->stage, &mr);
	uint32_t mt = memtype(d, mr.memoryTypeBits, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT,
			      VK_MEMORY_PROPERTY_HOST_CACHED_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
	if (mt == ~0u) { r = VK_ERROR_OUT_OF_DEVICE_MEMORY; goto fail; }
	sc->scoherent = !!(d->memprops.memoryTypes[mt].propertyFlags & VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
	VkMemoryAllocateInfo ai = { VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, NULL, mr.size, mt };
	if ((r = d->AllocateMemory(device, &ai, NULL, &sc->smem)) != VK_SUCCESS) goto fail;
	if ((r = d->BindBufferMemory(device, sc->stage, sc->smem, 0)) != VK_SUCCESS) goto fail;
	if ((r = d->MapMemory(device, sc->smem, 0, VK_WHOLE_SIZE, 0, &sc->smap)) != VK_SUCCESS) goto fail;

	VkFenceCreateInfo fc = { VK_STRUCTURE_TYPE_FENCE_CREATE_INFO, NULL, 0 };
	if ((r = d->CreateFence(device, &fc, NULL, &sc->fence)) != VK_SUCCESS) goto fail;
	sc->pool_family = ~0u;     /* command buffers are recorded on the first present's queue family */

	if (sc->s->type == S_WAYLAND) {
		struct surf *s = sc->s;
		sc->nwb = sc->n + 1;
		size_t one = (size_t)w * h * 4;
		sc->shm_size = one * sc->nwb;
		sc->shm_fd = memfd_create("nano-wsi", MFD_CLOEXEC);
		if (sc->shm_fd < 0 || ftruncate(sc->shm_fd, sc->shm_size) < 0) { r = VK_ERROR_OUT_OF_HOST_MEMORY; goto fail; }
		sc->shm_map = mmap(NULL, sc->shm_size, PROT_READ | PROT_WRITE, MAP_SHARED, sc->shm_fd, 0);
		if (sc->shm_map == MAP_FAILED) { sc->shm_map = NULL; r = VK_ERROR_OUT_OF_HOST_MEMORY; goto fail; }
		sc->pool_wl = wl_shm_create_pool(s->wl_shm, sc->shm_fd, (int32_t)sc->shm_size);
		for (int i = 0; i < sc->nwb; i++) {
			sc->wb[i].buf = wl_shm_pool_create_buffer(sc->pool_wl, (int32_t)(one * i), w, h, w * 4, WL_SHM_FORMAT_XRGB8888);
			sc->wb[i].map = (char *)sc->shm_map + one * i;
			wl_buffer_add_listener(sc->wb[i].buf, &buf_listener, &sc->wb[i]);
		}
		sc->surf_wrap = wl_proxy_create_wrapper(s->wl_surf);
		wl_proxy_set_queue((struct wl_proxy *)sc->surf_wrap, s->wl_queue);
	}
	*out = (VkSwapchainKHR)(uintptr_t)sc;
	return VK_SUCCESS;
fail:
	dbg("create swapchain failed: %d", r);
	destroy_sc(sc);
	return r;
}

static void VKAPI_CALL DestroySwapchainKHR(VkDevice device, VkSwapchainKHR swapchain, const VkAllocationCallbacks *a)
{
	(void)device; (void)a;
	if (swapchain) destroy_sc((struct swapchain *)(uintptr_t)swapchain);
}

static VkResult VKAPI_CALL GetSwapchainImagesKHR(VkDevice device, VkSwapchainKHR swapchain, uint32_t *n, VkImage *imgs)
{
	(void)device;
	struct swapchain *sc = (struct swapchain *)(uintptr_t)swapchain;
	if (!imgs) { *n = sc->n; return VK_SUCCESS; }
	uint32_t k = *n < sc->n ? *n : sc->n;
	memcpy(imgs, sc->img, k * sizeof(*imgs));
	*n = k;
	return k < sc->n ? VK_INCOMPLETE : VK_SUCCESS;
}

static VkResult signal_acquire(struct dev *d, VkSemaphore sem, VkFence fence)
{
	if (!sem && !fence) return VK_SUCCESS;
	VkSubmitInfo si = { VK_STRUCTURE_TYPE_SUBMIT_INFO, NULL, 0, NULL, NULL, 0, NULL, sem ? 1 : 0, &sem };
	pthread_mutex_lock(&d->lock);
	VkResult r = d->QueueSubmit(d->internal_queue, 1, &si, fence);
	pthread_mutex_unlock(&d->lock);
	return r;
}

static VkResult VKAPI_CALL AcquireNextImageKHR(VkDevice device, VkSwapchainKHR swapchain, uint64_t timeout,
					       VkSemaphore sem, VkFence fence, uint32_t *idx)
{
	(void)timeout;
	struct dev *d = dev_of(device);
	struct swapchain *sc = (struct swapchain *)(uintptr_t)swapchain;
	for (uint32_t k = 0; k < sc->n; k++) {
		uint32_t i = (sc->next + k) % sc->n;
		if (!sc->acquired[i]) {
			sc->acquired[i] = 1;
			sc->next = (i + 1) % sc->n;
			*idx = i;
			return signal_acquire(d, sem, fence);
		}
	}
	return timeout ? VK_TIMEOUT : VK_NOT_READY;
}

static VkResult VKAPI_CALL AcquireNextImage2KHR(VkDevice device, const VkAcquireNextImageInfoKHR *ai, uint32_t *idx)
{
	return AcquireNextImageKHR(device, ai->swapchain, ai->timeout, ai->semaphore, ai->fence, idx);
}

static VkResult record(struct swapchain *sc, uint32_t family)
{
	struct dev *d = sc->d;
	VkResult r;
	if (sc->pool) d->DestroyCommandPool(d->device, sc->pool, NULL);
	VkCommandPoolCreateInfo pc = { VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO, NULL, 0, family };
	if ((r = d->CreateCommandPool(d->device, &pc, NULL, &sc->pool)) != VK_SUCCESS) return r;
	VkCommandBufferAllocateInfo ai = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, NULL, sc->pool, VK_COMMAND_BUFFER_LEVEL_PRIMARY, sc->n };
	if ((r = d->AllocateCommandBuffers(d->device, &ai, sc->cmd)) != VK_SUCCESS) return r;
	for (uint32_t i = 0; i < sc->n; i++) {
		VkCommandBuffer cb = sc->cmd[i];
		/* layer-allocated command buffers need the loader dispatch pointer of the device */
		*(void **)cb = *(void **)d->device;
		VkCommandBufferBeginInfo bi = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO, NULL, 0, NULL };
		d->BeginCommandBuffer(cb, &bi);
		VkImageSubresourceRange rr = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1 };
		VkImageMemoryBarrier b = { VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER, NULL, VK_ACCESS_MEMORY_WRITE_BIT,
			VK_ACCESS_TRANSFER_READ_BIT, VK_IMAGE_LAYOUT_PRESENT_SRC_KHR, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
			VK_QUEUE_FAMILY_IGNORED, VK_QUEUE_FAMILY_IGNORED, sc->img[i], rr };
		d->CmdPipelineBarrier(cb, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0, NULL, 0, NULL, 1, &b);
		VkBufferImageCopy cp = { 0, 0, 0, { VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1 }, { 0, 0, 0 }, { sc->ext.width, sc->ext.height, 1 } };
		d->CmdCopyImageToBuffer(cb, sc->img[i], VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, sc->stage, 1, &cp);
		VkBufferMemoryBarrier bb = { VK_STRUCTURE_TYPE_BUFFER_MEMORY_BARRIER, NULL, VK_ACCESS_TRANSFER_WRITE_BIT,
			VK_ACCESS_HOST_READ_BIT, VK_QUEUE_FAMILY_IGNORED, VK_QUEUE_FAMILY_IGNORED, sc->stage, 0, VK_WHOLE_SIZE };
		VkImageMemoryBarrier b2 = b;
		b2.srcAccessMask = VK_ACCESS_TRANSFER_READ_BIT; b2.dstAccessMask = 0;
		b2.oldLayout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL; b2.newLayout = VK_IMAGE_LAYOUT_PRESENT_SRC_KHR;
		d->CmdPipelineBarrier(cb, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_HOST_BIT | VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT,
				      0, 0, NULL, 1, &bb, 1, &b2);
		if ((r = d->EndCommandBuffer(cb)) != VK_SUCCESS) return r;
	}
	sc->pool_family = family;
	return VK_SUCCESS;
}

static uint32_t queue_family(struct dev *d, VkQueue q)
{
	for (int i = 0; i < d->nqueues; i++) if (d->queues[i].q == q) return d->queues[i].family;
	return 0;
}

static void show_wayland(struct swapchain *sc)
{
	struct surf *s = sc->s;
	/* FIFO: wait for the previous frame to be displayed */
	while (sc->mode != VK_PRESENT_MODE_IMMEDIATE_KHR && sc->frame_pending)
		if (wl_display_dispatch_queue(s->wl_dpy, s->wl_queue) < 0) break;
	wl_display_dispatch_queue_pending(s->wl_dpy, s->wl_queue);
	struct wlbuf *b = NULL;
	for (;;) {
		for (int i = 0; i < sc->nwb; i++) if (!sc->wb[i].busy) { b = &sc->wb[i]; break; }
		if (b) break;
		if (wl_display_dispatch_queue(s->wl_dpy, s->wl_queue) < 0) return;
	}
	memcpy(b->map, sc->smap, (size_t)sc->ext.width * sc->ext.height * 4);
	b->busy = 1;
	wl_surface_attach(s->wl_surf, b->buf, 0, 0);
	wl_surface_damage(s->wl_surf, 0, 0, INT32_MAX, INT32_MAX);
	if (sc->mode != VK_PRESENT_MODE_IMMEDIATE_KHR) {
		sc->frame_cb = wl_surface_frame(sc->surf_wrap);
		wl_callback_add_listener(sc->frame_cb, &frame_listener, sc);
		sc->frame_pending = 1;
	}
	wl_surface_commit(s->wl_surf);
	wl_display_flush(s->wl_dpy);
}

static void show_xcb(struct swapchain *sc)
{
	struct surf *s = sc->s;
	uint32_t w = sc->ext.width, h = sc->ext.height;
	uint32_t maxreq = xcb_get_maximum_request_length(s->xcb) * 4;
	uint32_t rows = (maxreq - 64) / (w * 4);
	if (rows < 1) rows = 1;
	for (uint32_t y = 0; y < h; y += rows) {
		uint32_t n = y + rows > h ? h - y : rows;
		const uint8_t *px = (const uint8_t *)sc->smap + (size_t)y * w * 4;
		if (!s->checked) {
			/* first upload: check it, so a rejected request (depth, size) is visible in the log */
			xcb_generic_error_t *e = xcb_request_check(s->xcb, xcb_put_image_checked(s->xcb,
				XCB_IMAGE_FORMAT_Z_PIXMAP, s->win, s->gc, w, n, 0, (int16_t)y, 0, s->depth, n * w * 4, px));
			if (e) { dbg("xcb_put_image failed: error %u (major %u minor %u), depth %u, %ux%u rows %u",
				     e->error_code, e->major_code, e->minor_code, s->depth, w, h, n); free(e); }
			else dbg("xcb_put_image ok: depth %u, %ux%u, %u rows per request", s->depth, w, h, rows);
			s->checked = 1;
			continue;
		}
		xcb_put_image(s->xcb, XCB_IMAGE_FORMAT_Z_PIXMAP, s->win, s->gc, w, n, 0, (int16_t)y, 0, s->depth,
			      n * w * 4, px);
	}
	xcb_flush(s->xcb);
}

static VkResult VKAPI_CALL QueuePresentKHR(VkQueue queue, const VkPresentInfoKHR *pi)
{
	struct dev *d = dev_of(queue);
	VkResult ret = VK_SUCCESS;
	for (uint32_t k = 0; k < pi->swapchainCount; k++) {
		struct swapchain *sc = (struct swapchain *)(uintptr_t)pi->pSwapchains[k];
		uint32_t idx = pi->pImageIndices[k];
		VkResult r = VK_SUCCESS;
		uint32_t fam = queue_family(d, queue);
		if (sc->pool_family != fam && (r = record(sc, fam)) != VK_SUCCESS) goto done;
		VkPipelineStageFlags *ws = NULL;
		uint32_t nw = k == 0 ? pi->waitSemaphoreCount : 0;
		if (nw) {
			ws = malloc(nw * sizeof(*ws));
			for (uint32_t i = 0; i < nw; i++) ws[i] = VK_PIPELINE_STAGE_ALL_COMMANDS_BIT;
		}
		VkSubmitInfo si = { VK_STRUCTURE_TYPE_SUBMIT_INFO, NULL, nw, nw ? pi->pWaitSemaphores : NULL, ws, 1, &sc->cmd[idx], 0, NULL };
		pthread_mutex_lock(&d->lock);
		r = d->QueueSubmit(queue, 1, &si, sc->fence);
		pthread_mutex_unlock(&d->lock);
		free(ws);
		if (r != VK_SUCCESS) goto done;
		r = d->WaitForFences(d->device, 1, &sc->fence, VK_TRUE, UINT64_MAX);
		d->ResetFences(d->device, 1, &sc->fence);
		if (r != VK_SUCCESS) goto done;
		if (!sc->scoherent) {
			VkMappedMemoryRange mr = { VK_STRUCTURE_TYPE_MAPPED_MEMORY_RANGE, NULL, sc->smem, 0, VK_WHOLE_SIZE };
			d->InvalidateMappedMemoryRanges(d->device, 1, &mr);
		}
		if (sc->s->type == S_WAYLAND) show_wayland(sc);
		else show_xcb(sc);
done:
		sc->acquired[idx] = 0;
		if (pi->pResults) pi->pResults[k] = r;
		if (r != VK_SUCCESS) ret = r;
	}
	return ret;
}

/* ---------------------------------------------------------------- instance / device setup */

static VkLayerInstanceCreateInfo *inst_chain(const VkInstanceCreateInfo *ci)
{
	VkLayerInstanceCreateInfo *c = (VkLayerInstanceCreateInfo *)ci->pNext;
	while (c && !(c->sType == VK_STRUCTURE_TYPE_LOADER_INSTANCE_CREATE_INFO && c->function == VK_LAYER_LINK_INFO))
		c = (VkLayerInstanceCreateInfo *)c->pNext;
	return c;
}

static VkResult VKAPI_CALL CreateInstance(const VkInstanceCreateInfo *ci, const VkAllocationCallbacks *a, VkInstance *out)
{
	VkLayerInstanceCreateInfo *chain = inst_chain(ci);
	if (!chain) return VK_ERROR_INITIALIZATION_FAILED;
	PFN_vkGetInstanceProcAddr gipa = chain->u.pLayerInfo->pfnNextGetInstanceProcAddr;
	chain->u.pLayerInfo = chain->u.pLayerInfo->pNext;
	PFN_vkCreateInstance create = (PFN_vkCreateInstance)gipa(NULL, "vkCreateInstance");
	VkResult r = create(ci, a, out);
	if (r != VK_SUCCESS) return r;
	struct inst *in = calloc(1, sizeof(*in));
	in->key = key(*out);
	in->instance = *out;
	in->gipa = gipa;
	in->DestroyInstance = (PFN_vkDestroyInstance)gipa(*out, "vkDestroyInstance");
	in->GetPhysicalDeviceQueueFamilyProperties = (PFN_vkGetPhysicalDeviceQueueFamilyProperties)gipa(*out, "vkGetPhysicalDeviceQueueFamilyProperties");
	in->GetPhysicalDeviceMemoryProperties = (PFN_vkGetPhysicalDeviceMemoryProperties)gipa(*out, "vkGetPhysicalDeviceMemoryProperties");
	in->GetPhysicalDeviceFormatProperties = (PFN_vkGetPhysicalDeviceFormatProperties)gipa(*out, "vkGetPhysicalDeviceFormatProperties");
	pthread_mutex_lock(&g_lock);
	in->next = g_inst; g_inst = in;
	pthread_mutex_unlock(&g_lock);
	dbg("instance %p", (void *)*out);
	return VK_SUCCESS;
}

static void VKAPI_CALL DestroyInstance(VkInstance instance, const VkAllocationCallbacks *a)
{
	struct inst *in = inst_of(instance);
	if (!in) return;
	in->DestroyInstance(instance, a);
	pthread_mutex_lock(&g_lock);
	for (struct inst **p = &g_inst; *p; p = &(*p)->next) if (*p == in) { *p = in->next; break; }
	pthread_mutex_unlock(&g_lock);
	free(in);
}

static VkResult VKAPI_CALL CreateDevice(VkPhysicalDevice pd, const VkDeviceCreateInfo *ci, const VkAllocationCallbacks *a, VkDevice *out)
{
	VkLayerDeviceCreateInfo *chain = (VkLayerDeviceCreateInfo *)ci->pNext;
	while (chain && !(chain->sType == VK_STRUCTURE_TYPE_LOADER_DEVICE_CREATE_INFO && chain->function == VK_LAYER_LINK_INFO))
		chain = (VkLayerDeviceCreateInfo *)chain->pNext;
	if (!chain) return VK_ERROR_INITIALIZATION_FAILED;
	PFN_vkGetInstanceProcAddr gipa = chain->u.pLayerInfo->pfnNextGetInstanceProcAddr;
	PFN_vkGetDeviceProcAddr gdpa = chain->u.pLayerInfo->pfnNextGetDeviceProcAddr;
	chain->u.pLayerInfo = chain->u.pLayerInfo->pNext;
	struct inst *in = inst_of(pd);
	PFN_vkCreateDevice create = (PFN_vkCreateDevice)gipa(in->instance, "vkCreateDevice");

	/* the driver's own VK_KHR_swapchain is never used: drop it */
	const char **names = malloc((ci->enabledExtensionCount + 1) * sizeof(*names));
	uint32_t ne = 0;
	for (uint32_t i = 0; i < ci->enabledExtensionCount; i++)
		if (strcmp(ci->ppEnabledExtensionNames[i], VK_KHR_SWAPCHAIN_EXTENSION_NAME))
			names[ne++] = ci->ppEnabledExtensionNames[i];
	VkDeviceCreateInfo ci2 = *ci;
	ci2.enabledExtensionCount = ne;
	ci2.ppEnabledExtensionNames = names;
	VkResult r = create(pd, &ci2, a, out);
	free(names);
	if (r != VK_SUCCESS) return r;

	struct dev *d = calloc(1, sizeof(*d));
	d->key = key(*out);
	d->device = *out;
	d->pdev = pd;
	d->in = in;
	d->gdpa = gdpa;
	pthread_mutex_init(&d->lock, NULL);
	in->GetPhysicalDeviceMemoryProperties(pd, &d->memprops);
#define L(n) d->n = (PFN_vk##n)gdpa(*out, "vk" #n)
	L(DestroyDevice); L(GetDeviceQueue); L(GetDeviceQueue2); L(CreateImage); L(DestroyImage);
	L(GetImageMemoryRequirements); L(AllocateMemory); L(FreeMemory); L(BindImageMemory);
	L(CreateBuffer); L(DestroyBuffer); L(GetBufferMemoryRequirements); L(BindBufferMemory);
	L(MapMemory); L(UnmapMemory); L(InvalidateMappedMemoryRanges); L(CreateCommandPool);
	L(DestroyCommandPool); L(AllocateCommandBuffers); L(BeginCommandBuffer); L(EndCommandBuffer);
	L(CmdPipelineBarrier); L(CmdCopyImageToBuffer); L(QueueSubmit); L(CreateFence); L(DestroyFence);
	L(WaitForFences); L(ResetFences); L(DeviceWaitIdle);
#undef L
	/* remember every queue the application created, with its family */
	for (uint32_t i = 0; i < ci->queueCreateInfoCount; i++)
		for (uint32_t j = 0; j < ci->pQueueCreateInfos[i].queueCount && d->nqueues < 16; j++) {
			VkQueue q;
			d->GetDeviceQueue(*out, ci->pQueueCreateInfos[i].queueFamilyIndex, j, &q);
			*(void **)q = *(void **)*out;      /* loader dispatch, as the trampoline would set */
			d->queues[d->nqueues].q = q;
			d->queues[d->nqueues].family = ci->pQueueCreateInfos[i].queueFamilyIndex;
			d->nqueues++;
		}
	d->internal_queue = d->nqueues ? d->queues[0].q : VK_NULL_HANDLE;
	pthread_mutex_lock(&g_lock);
	d->next = g_dev; g_dev = d;
	pthread_mutex_unlock(&g_lock);
	dbg("device %p, %d queues", (void *)*out, d->nqueues);
	return VK_SUCCESS;
}

static void VKAPI_CALL DestroyDevice(VkDevice device, const VkAllocationCallbacks *a)
{
	struct dev *d = dev_of(device);
	if (!d) return;
	d->DestroyDevice(device, a);
	pthread_mutex_lock(&g_lock);
	for (struct dev **p = &g_dev; *p; p = &(*p)->next) if (*p == d) { *p = d->next; break; }
	pthread_mutex_unlock(&g_lock);
	free(d);
}

/* ---------------------------------------------------------------- extension / layer queries */

static const VkExtensionProperties inst_exts[] = {
	{ VK_KHR_SURFACE_EXTENSION_NAME, 25 },
	{ VK_KHR_WAYLAND_SURFACE_EXTENSION_NAME, 6 },
	{ VK_KHR_XCB_SURFACE_EXTENSION_NAME, 6 },
	{ VK_KHR_XLIB_SURFACE_EXTENSION_NAME, 6 },
	{ VK_KHR_GET_SURFACE_CAPABILITIES_2_EXTENSION_NAME, 1 },
};
static const VkExtensionProperties dev_exts[] = { { VK_KHR_SWAPCHAIN_EXTENSION_NAME, 70 } };
static const VkLayerProperties layer_props = { "VK_LAYER_NANO_wsi", VK_MAKE_VERSION(1, 3, 0), 1,
	"Jetson Nano mainline: WSI through wl_shm / X11 instead of the Tegra display controller" };

static VkResult list_ext(const VkExtensionProperties *src, uint32_t total, uint32_t *n, VkExtensionProperties *p)
{
	if (!p) { *n = total; return VK_SUCCESS; }
	uint32_t k = *n < total ? *n : total;
	memcpy(p, src, k * sizeof(*p));
	*n = k;
	return k < total ? VK_INCOMPLETE : VK_SUCCESS;
}

EXPORT VkResult VKAPI_CALL vkEnumerateInstanceLayerProperties(uint32_t *n, VkLayerProperties *p)
{
	if (!p) { *n = 1; return VK_SUCCESS; }
	if (*n < 1) return VK_INCOMPLETE;
	*p = layer_props; *n = 1;
	return VK_SUCCESS;
}

EXPORT VkResult VKAPI_CALL vkEnumerateInstanceExtensionProperties(const char *layer, uint32_t *n, VkExtensionProperties *p)
{
	if (!layer || strcmp(layer, layer_props.layerName)) return VK_ERROR_LAYER_NOT_PRESENT;
	return list_ext(inst_exts, sizeof(inst_exts) / sizeof(inst_exts[0]), n, p);
}

EXPORT VkResult VKAPI_CALL vkEnumerateDeviceLayerProperties(VkPhysicalDevice pd, uint32_t *n, VkLayerProperties *p)
{
	(void)pd;
	return vkEnumerateInstanceLayerProperties(n, p);
}

/* Introspection only (the loader learns the layer's VK_KHR_swapchain from the manifest). Not in
 * the dispatch chain: forwarding through the loader re-entered the layer and looped forever. */
EXPORT VkResult VKAPI_CALL vkEnumerateDeviceExtensionProperties(VkPhysicalDevice pd, const char *layer, uint32_t *n, VkExtensionProperties *p)
{
	(void)pd;
	if (!layer || strcmp(layer, layer_props.layerName)) return VK_ERROR_LAYER_NOT_PRESENT;
	return list_ext(dev_exts, 1, n, p);
}

/* ---------------------------------------------------------------- proc addr */

#define DEV_FUNCS(X) X(DestroyDevice) X(CreateSwapchainKHR) X(DestroySwapchainKHR) X(GetSwapchainImagesKHR) \
	X(AcquireNextImageKHR) X(AcquireNextImage2KHR) X(QueuePresentKHR) X(GetDeviceGroupSurfacePresentModesKHR)
#define INST_FUNCS(X) X(CreateInstance) X(DestroyInstance) X(CreateDevice) \
	X(CreateWaylandSurfaceKHR) X(CreateXcbSurfaceKHR) X(CreateXlibSurfaceKHR) X(DestroySurfaceKHR) \
	X(GetPhysicalDeviceSurfaceSupportKHR) X(GetPhysicalDeviceWaylandPresentationSupportKHR) \
	X(GetPhysicalDeviceXcbPresentationSupportKHR) X(GetPhysicalDeviceXlibPresentationSupportKHR) \
	X(GetPhysicalDeviceSurfaceCapabilitiesKHR) X(GetPhysicalDeviceSurfaceCapabilities2KHR) \
	X(GetPhysicalDeviceSurfaceCapabilities2EXT) \
	X(GetPhysicalDeviceSurfaceFormatsKHR) X(GetPhysicalDeviceSurfaceFormats2KHR) \
	X(GetPhysicalDeviceSurfacePresentModesKHR) X(GetPhysicalDevicePresentRectanglesKHR)
#define MATCH(n) if (!strcmp(name, "vk" #n)) return (PFN_vkVoidFunction)n;

EXPORT PFN_vkVoidFunction VKAPI_CALL vkGetDeviceProcAddr(VkDevice device, const char *name)
{
	DEV_FUNCS(MATCH)
	struct dev *d = dev_of(device);
	return d ? d->gdpa(device, name) : NULL;
}

EXPORT PFN_vkVoidFunction VKAPI_CALL vkGetInstanceProcAddr(VkInstance instance, const char *name)
{
	INST_FUNCS(MATCH)
	DEV_FUNCS(MATCH)
	if (!strcmp(name, "vkGetInstanceProcAddr")) return (PFN_vkVoidFunction)vkGetInstanceProcAddr;
	if (!strcmp(name, "vkGetDeviceProcAddr")) return (PFN_vkVoidFunction)vkGetDeviceProcAddr;
	if (!strcmp(name, "vkEnumerateInstanceLayerProperties")) return (PFN_vkVoidFunction)vkEnumerateInstanceLayerProperties;
	if (!strcmp(name, "vkEnumerateInstanceExtensionProperties")) return (PFN_vkVoidFunction)vkEnumerateInstanceExtensionProperties;
	if (!instance) return NULL;
	struct inst *in = inst_of(instance);
	return in ? in->gipa(instance, name) : NULL;
}
