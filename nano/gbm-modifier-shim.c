// LD_PRELOAD shim for NVIDIA's r36 GBM backend on the Nano's tegra-drm.
//
// NVIDIA's backend (tegra_gbm.so -> libnvidia-allocator) rejects every modifier-less
// gbm_surface_create()/gbm_bo_create(), before any syscall, yet accepts the same request
// with an explicit modifier list. kmscube and Weston pass modifiers; glmark2 and mutter
// (without the "kms-modifiers" experimental feature) do not.
//
// This shim calls the real function first and, only if that fails, retries with the
// modifiers tegra-drm's T210 primary plane scans out (IN_FORMATS): legacy 16Bx2
// block-linear, heights 5..0, then LINEAR. Linear or cursor requests get LINEAR only.
// NANO_GBM_SHIM_DEBUG=1 logs each fallback to stderr. NANO_GBM_SHIM_LINEAR=1 uses LINEAR only.
//
// Every libgbm function is looked up at run time (dlsym), so the shim has no undefined symbols
// and can be preloaded session-wide: programs that never load libgbm are unaffected, even if
// they are linked with immediate binding (-z now).
//
// Build (in /opt/jammy): gcc -O2 -shared -fPIC -o libgbm-modifier-shim.so gbm-modifier-shim.c -ldl
#define _GNU_SOURCE
#include <dlfcn.h>
#include <gbm.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#define MOD_NV_16BX2_BLOCK(h) ((3ULL << 56) | (0x10 | (h)))
#define MOD_LINEAR 0ULL

static const uint64_t mods_block[] = {
    MOD_NV_16BX2_BLOCK(4), MOD_NV_16BX2_BLOCK(5), MOD_NV_16BX2_BLOCK(3),
    MOD_NV_16BX2_BLOCK(2), MOD_NV_16BX2_BLOCK(1), MOD_NV_16BX2_BLOCK(0), MOD_LINEAR,
};
static const uint64_t mods_linear[] = { MOD_LINEAR };

static int debug(void)
{
    static int d = -1;
    if (d < 0) { const char *e = getenv("NANO_GBM_SHIM_DEBUG"); d = e && *e == '1'; }
    return d;
}

typedef struct gbm_surface *(*surf_mods_fn)(struct gbm_device *, uint32_t, uint32_t, uint32_t,
                                             const uint64_t *, const unsigned int);
typedef struct gbm_bo *(*bo_mods_fn)(struct gbm_device *, uint32_t, uint32_t, uint32_t,
                                     const uint64_t *, const unsigned int);

static int linear_only(void)
{
    static int l = -1;
    if (l < 0) { const char *e = getenv("NANO_GBM_SHIM_LINEAR"); l = e && *e == '1'; }
    return l;
}

static void pick(uint32_t flags, const uint64_t **m, unsigned *n)
{
    if (linear_only() || (flags & (GBM_BO_USE_LINEAR | GBM_BO_USE_CURSOR))) { *m = mods_linear; *n = 1; }
    else { *m = mods_block; *n = sizeof(mods_block) / sizeof(mods_block[0]); }
}

struct gbm_surface *gbm_surface_create(struct gbm_device *g, uint32_t w, uint32_t h,
                                       uint32_t fmt, uint32_t flags)
{
    static struct gbm_surface *(*real)(struct gbm_device *, uint32_t, uint32_t, uint32_t, uint32_t);
    if (!real) real = dlsym(RTLD_NEXT, "gbm_surface_create");
    if (!real) return NULL;
    struct gbm_surface *s = real(g, w, h, fmt, flags);
    if (s) return s;
    const uint64_t *m; unsigned n;
    pick(flags, &m, &n);
    static surf_mods_fn with_mods;
    if (!with_mods) with_mods = (surf_mods_fn)dlsym(RTLD_NEXT, "gbm_surface_create_with_modifiers");
    if (!with_mods) return NULL;
    s = with_mods(g, w, h, fmt, m, n);
    if (debug()) fprintf(stderr, "gbm-shim: surface %ux%u fmt %08x flags %x -> modifiers: %s\n",
                         w, h, fmt, flags, s ? "OK" : "FAIL");
    return s;
}

struct gbm_bo *gbm_bo_create(struct gbm_device *g, uint32_t w, uint32_t h,
                             uint32_t fmt, uint32_t flags)
{
    static struct gbm_bo *(*real)(struct gbm_device *, uint32_t, uint32_t, uint32_t, uint32_t);
    if (!real) real = dlsym(RTLD_NEXT, "gbm_bo_create");
    if (!real) return NULL;
    struct gbm_bo *b = real(g, w, h, fmt, flags);
    if (b) return b;
    const uint64_t *m; unsigned n;
    pick(flags, &m, &n);
    static bo_mods_fn with_mods;
    if (!with_mods) with_mods = (bo_mods_fn)dlsym(RTLD_NEXT, "gbm_bo_create_with_modifiers");
    if (!with_mods) return NULL;
    b = with_mods(g, w, h, fmt, m, n);
    if (debug()) fprintf(stderr, "gbm-shim: bo %ux%u fmt %08x flags %x -> modifiers: %s\n",
                         w, h, fmt, flags, b ? "OK" : "FAIL");
    return b;
}

/*
 * With NANO_GBM_SHIM_LINEAR=1, scanout requests that pass their own modifier list (mutter's
 * gbm_surface_create_with_modifiers, SCANOUT-flagged buffers) get LINEAR only. NVIDIA's EGL cannot create a window surface on block-linear scanout buffers when
 * compressible GPU mappings are off (nvgpu.gm20b_compressible_maps=0, needed against the
 * compression corruption), but renders to LINEAR ones.
 */
static int filter(const uint64_t **m, unsigned int *n)
{
    unsigned int i;
    if (!linear_only()) return 0;
    for (i = 0; i < *n; i++)
        if ((*m)[i] == MOD_LINEAR) { *m = mods_linear; *n = 1; return 1; }
    return 0;    /* LINEAR not offered: leave the caller's list alone */
}

struct gbm_surface *gbm_surface_create_with_modifiers(struct gbm_device *g, uint32_t w, uint32_t h,
                                                      uint32_t fmt, const uint64_t *m,
                                                      const unsigned int n)
{
    static surf_mods_fn real;
    unsigned int nn = n;
    if (!real) real = (surf_mods_fn)dlsym(RTLD_NEXT, "gbm_surface_create_with_modifiers");
    if (!real) return NULL;
    if (filter(&m, &nn) && debug())
        fprintf(stderr, "gbm-shim: surface_with_modifiers %ux%u: %u modifiers -> LINEAR\n", w, h, n);
    return real(g, w, h, fmt, m, nn);
}

typedef struct gbm_surface *(*surf_mods2_fn)(struct gbm_device *, uint32_t, uint32_t, uint32_t,
                                              const uint64_t *, const unsigned int, uint32_t);
struct gbm_surface *gbm_surface_create_with_modifiers2(struct gbm_device *g, uint32_t w, uint32_t h,
                                                       uint32_t fmt, const uint64_t *m,
                                                       const unsigned int n, uint32_t flags)
{
    static surf_mods2_fn real;
    unsigned int nn = n;
    if (!real) real = (surf_mods2_fn)dlsym(RTLD_NEXT, "gbm_surface_create_with_modifiers2");
    if (!real) return NULL;
    if (filter(&m, &nn) && debug())
        fprintf(stderr, "gbm-shim: surface_with_modifiers2 %ux%u: %u modifiers -> LINEAR\n", w, h, n);
    return real(g, w, h, fmt, m, nn, flags);
}

/* Plain buffer objects are NOT narrowed: Xwayland's glamor allocates every X pixmap this way and
 * binds it as a GL_TEXTURE_2D, which NVIDIA's GL refuses for LINEAR buffers ("<image> and <target>
 * are incompatible", glamor "fail to create fbo"): every X11 window stayed invisible. Only
 * scanout requests (surfaces above, SCANOUT-flagged buffers below) need LINEAR. */
struct gbm_bo *gbm_bo_create_with_modifiers(struct gbm_device *g, uint32_t w, uint32_t h,
                                            uint32_t fmt, const uint64_t *m, const unsigned int n)
{
    static bo_mods_fn real;
    if (!real) real = (bo_mods_fn)dlsym(RTLD_NEXT, "gbm_bo_create_with_modifiers");
    if (!real) return NULL;
    return real(g, w, h, fmt, m, n);
}

typedef struct gbm_bo *(*bo_mods2_fn)(struct gbm_device *, uint32_t, uint32_t, uint32_t,
                                      const uint64_t *, const unsigned int, uint32_t);
struct gbm_bo *gbm_bo_create_with_modifiers2(struct gbm_device *g, uint32_t w, uint32_t h,
                                             uint32_t fmt, const uint64_t *m,
                                             const unsigned int n, uint32_t flags)
{
    static bo_mods2_fn real;
    unsigned int nn = n;
    if (!real) real = (bo_mods2_fn)dlsym(RTLD_NEXT, "gbm_bo_create_with_modifiers2");
    if (!real) return NULL;
    if (flags & GBM_BO_USE_SCANOUT)
        filter(&m, &nn);
    return real(g, w, h, fmt, m, nn, flags);
}
