/* Stub for <epoxy/gl.h>.
 *
 * We build virglrenderer with the vrend (OpenGL) backend disabled, so only the
 * GL scalar types that vrend_renderer.h still mentions are needed. libepoxy is
 * not available for the Android NDK, so map them onto the NDK's GLES headers.
 */
#ifndef XAGA_STUB_EPOXY_GL_H
#define XAGA_STUB_EPOXY_GL_H

#include <stdint.h>
#include <GLES3/gl3.h>

#ifndef GLint64
typedef int64_t GLint64;
#endif
#ifndef GLuint64
typedef uint64_t GLuint64;
#endif
#ifndef GLbitfield
typedef unsigned int GLbitfield;
#endif

#endif
