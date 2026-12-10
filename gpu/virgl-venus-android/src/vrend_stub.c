/*
 * vrend_stub.c — link-time stubs for the vrend (OpenGL) backend.
 *
 * xaga: when virglrenderer is built without a GL platform, src/meson.build does
 * not compile the vrend sources, but src/virglrenderer.c still references the
 * vrend entry points behind its `state.vrend_initialized` checks. The Android
 * linker resolves every undefined symbol at load time, so the symbols must
 * exist even though a venus-only renderer never calls them.
 *
 * Each stub therefore does nothing except record the fact that it was reached:
 * if one of them is ever actually hit, the venus path took a branch it should
 * not have, and the log line says which.
 *
 * This file is only compiled when the vrend backend is excluded.
 */

#include "virglrenderer.h"
#include "vrend/vrend_renderer.h"
#include "vrend/vrend_winsys.h"
#include "vrend/vrend_iov.h"

#include <stdio.h>
#include <string.h>

#define VREND_STUB_HIT(name) \
   do { \
      static bool warned; \
      if (!warned) { \
         warned = true; \
         fprintf(stderr, "vrend stub reached: %s (venus-only build)\n", name); \
      } \
   } while (0)

size_t
vrend_get_iovec_size(const struct iovec *iov, int iovlen)
{
   size_t total = 0;
   if (!iov)
      return 0;
   for (int i = 0; i < iovlen; i++)
      total += iov[i].iov_len;
   return total;
}

struct virgl_context *
vrend_renderer_context_create(uint32_t handle, uint32_t nlen, const char *name)
{
   (void)handle; (void)nlen; (void)name;
   VREND_STUB_HIT("vrend_renderer_context_create");
   return NULL;
}

int
vrend_renderer_create_ctx0_fence(uint32_t fence_id)
{
   (void)fence_id;
   VREND_STUB_HIT("vrend_renderer_create_ctx0_fence");
   return -1;
}

int
vrend_renderer_export_query(struct pipe_resource *pres,
                            struct virgl_renderer_export_query *export_query)
{
   (void)pres; (void)export_query;
   VREND_STUB_HIT("vrend_renderer_export_query");
   return -1;
}

void
vrend_renderer_fill_caps(uint32_t set, uint32_t version, union virgl_caps *caps)
{
   (void)set; (void)version; (void)caps;
   VREND_STUB_HIT("vrend_renderer_fill_caps");
}

void
vrend_renderer_fini(void)
{
   VREND_STUB_HIT("vrend_renderer_fini");
}

void
vrend_renderer_force_ctx_0(void)
{
   VREND_STUB_HIT("vrend_renderer_force_ctx_0");
}

void
vrend_renderer_get_cap_set(uint32_t cap_set, uint32_t *max_ver, uint32_t *max_size)
{
   (void)cap_set;
   if (max_ver)
      *max_ver = 0;
   if (max_size)
      *max_size = 0;
   VREND_STUB_HIT("vrend_renderer_get_cap_set");
}

void *
vrend_renderer_get_cursor_contents(struct pipe_resource *pres, uint32_t *width,
                                   uint32_t *height)
{
   (void)pres;
   if (width)
      *width = 0;
   if (height)
      *height = 0;
   VREND_STUB_HIT("vrend_renderer_get_cursor_contents");
   return NULL;
}

const struct virgl_resource_pipe_callbacks *
vrend_renderer_get_pipe_callbacks(void)
{
   VREND_STUB_HIT("vrend_renderer_get_pipe_callbacks");
   return NULL;
}

int
vrend_renderer_get_poll_fd(void)
{
   VREND_STUB_HIT("vrend_renderer_get_poll_fd");
   return -1;
}

void
vrend_renderer_get_rect(struct pipe_resource *pres, const struct iovec *iov,
                        unsigned int num_iovs, uint32_t offset, int x, int y,
                        int width, int height)
{
   (void)pres; (void)iov; (void)num_iovs; (void)offset;
   (void)x; (void)y; (void)width; (void)height;
   VREND_STUB_HIT("vrend_renderer_get_rect");
}

int
vrend_renderer_init(const struct vrend_if_cbs *cbs, uint32_t flags)
{
   (void)cbs; (void)flags;
   VREND_STUB_HIT("vrend_renderer_init");
   return -1;
}

void
vrend_renderer_poll(void)
{
   VREND_STUB_HIT("vrend_renderer_poll");
}

void
vrend_renderer_prepare_reset(void)
{
   VREND_STUB_HIT("vrend_renderer_prepare_reset");
}

void
vrend_renderer_reset(void)
{
   VREND_STUB_HIT("vrend_renderer_reset");
}

struct pipe_resource *
vrend_renderer_resource_create(const struct vrend_renderer_resource_create_args *args,
                               void *image_eos)
{
   (void)args; (void)image_eos;
   VREND_STUB_HIT("vrend_renderer_resource_create");
   return NULL;
}

int
vrend_renderer_resource_d3d11_texture2d(struct pipe_resource *res, void **handle)
{
   (void)res;
   if (handle)
      *handle = NULL;
   VREND_STUB_HIT("vrend_renderer_resource_d3d11_texture2d");
   return -1;
}

void
vrend_renderer_resource_get_info(struct pipe_resource *pres,
                                 struct vrend_renderer_resource_info *info)
{
   (void)pres;
   if (info)
      memset(info, 0, sizeof(*info));
   VREND_STUB_HIT("vrend_renderer_resource_get_info");
}

uint32_t
vrend_renderer_resource_get_map_info(struct pipe_resource *pres)
{
   (void)pres;
   VREND_STUB_HIT("vrend_renderer_resource_get_map_info");
   return 0;
}

int
vrend_renderer_resource_map(struct pipe_resource *pres, void **map, uint64_t *out_size)
{
   (void)pres;
   if (map)
      *map = NULL;
   if (out_size)
      *out_size = 0;
   VREND_STUB_HIT("vrend_renderer_resource_map");
   return -1;
}

int
vrend_renderer_resource_unmap(struct pipe_resource *pres)
{
   (void)pres;
   VREND_STUB_HIT("vrend_renderer_resource_unmap");
   return -1;
}

int
vrend_renderer_transfer_pipe(struct pipe_resource *pres,
                             const struct vrend_transfer_info *info, int transfer_mode)
{
   (void)pres; (void)info; (void)transfer_mode;
   VREND_STUB_HIT("vrend_renderer_transfer_pipe");
   return -1;
}

void
vrend_winsys_cleanup(void)
{
   VREND_STUB_HIT("vrend_winsys_cleanup");
}

virgl_renderer_gl_context
vrend_winsys_create_context(struct virgl_gl_ctx_param *param)
{
   (void)param;
   VREND_STUB_HIT("vrend_winsys_create_context");
   return NULL;
}

void
vrend_winsys_destroy_context(virgl_renderer_gl_context ctx)
{
   (void)ctx;
   VREND_STUB_HIT("vrend_winsys_destroy_context");
}

int
vrend_winsys_get_attrs_for_texture(uint32_t tex_id, uint32_t format, int *fourcc,
                                   bool *has_dmabuf_export, int *planes,
                                   uint64_t *modifier)
{
   (void)tex_id; (void)format;
   if (fourcc)
      *fourcc = 0;
   if (has_dmabuf_export)
      *has_dmabuf_export = false;
   if (planes)
      *planes = 0;
   if (modifier)
      *modifier = 0;
   VREND_STUB_HIT("vrend_winsys_get_attrs_for_texture");
   return -1;
}

int
vrend_winsys_get_fd_for_texture(uint32_t tex_id, int *fd)
{
   (void)tex_id;
   if (fd)
      *fd = -1;
   VREND_STUB_HIT("vrend_winsys_get_fd_for_texture");
   return -1;
}

int
vrend_winsys_get_fd_for_texture2(uint32_t tex_id, int *fd, int *stride, int *offset)
{
   (void)tex_id;
   if (fd)
      *fd = -1;
   if (stride)
      *stride = 0;
   if (offset)
      *offset = 0;
   VREND_STUB_HIT("vrend_winsys_get_fd_for_texture2");
   return -1;
}

int
vrend_winsys_init(uint32_t flags, int preferred_fd)
{
   (void)flags; (void)preferred_fd;
   VREND_STUB_HIT("vrend_winsys_init");
   return -1;
}

int
vrend_winsys_init_external(void *egl_display)
{
   (void)egl_display;
   VREND_STUB_HIT("vrend_winsys_init_external");
   return -1;
}

int
vrend_winsys_make_context_current(virgl_renderer_gl_context ctx)
{
   (void)ctx;
   VREND_STUB_HIT("vrend_winsys_make_context_current");
   return -1;
}
