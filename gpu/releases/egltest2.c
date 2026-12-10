// 最小 EGL + GLES2 测试：打印 renderer / vendor / version
// 无头 guest 先试 surfaceless 平台，再退回默认 display
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>
#include <stdio.h>

#ifndef EGL_PLATFORM_SURFACELESS_MESA
#define EGL_PLATFORM_SURFACELESS_MESA 0x31DD
#endif

static EGLDisplay get_display(void)
{
    EGLDisplay dpy = EGL_NO_DISPLAY;
    PFNEGLGETPLATFORMDISPLAYEXTPROC getPlatformDisplay =
        (PFNEGLGETPLATFORMDISPLAYEXTPROC)eglGetProcAddress("eglGetPlatformDisplayEXT");

    if (getPlatformDisplay) {
        dpy = getPlatformDisplay(EGL_PLATFORM_SURFACELESS_MESA, EGL_DEFAULT_DISPLAY, NULL);
        printf("surfaceless display = %p\n", (void *)dpy);
    }
    if (dpy == EGL_NO_DISPLAY) {
        dpy = eglGetDisplay(EGL_DEFAULT_DISPLAY);
        printf("default display = %p\n", (void *)dpy);
    }
    return dpy;
}

int main(void)
{
    EGLDisplay dpy = get_display();
    if (dpy == EGL_NO_DISPLAY) { printf("no EGL display\n"); return 1; }

    EGLint major = 0, minor = 0;
    if (!eglInitialize(dpy, &major, &minor)) {
        printf("eglInitialize FAILED (0x%x)\n", eglGetError());
        return 1;
    }
    printf("EGL version: %d.%d\n", major, minor);
    printf("EGL vendor : %s\n", eglQueryString(dpy, EGL_VENDOR));
    printf("EGL client : %s\n", eglQueryString(dpy, EGL_CLIENT_APIS));

    if (!eglBindAPI(EGL_OPENGL_ES_API)) { printf("eglBindAPI FAILED\n"); return 1; }

    const EGLint cfg_attr[] = {
        EGL_SURFACE_TYPE, EGL_PBUFFER_BIT,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
        EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8,
        EGL_NONE
    };
    EGLConfig cfg;
    EGLint n = 0;
    if (!eglChooseConfig(dpy, cfg_attr, &cfg, 1, &n) || n < 1) {
        printf("eglChooseConfig FAILED (n=%d)\n", n);
        return 1;
    }

    const EGLint pb_attr[] = { EGL_WIDTH, 16, EGL_HEIGHT, 16, EGL_NONE };
    EGLSurface surf = eglCreatePbufferSurface(dpy, cfg, pb_attr);
    if (surf == EGL_NO_SURFACE) { printf("eglCreatePbufferSurface FAILED\n"); return 1; }

    const EGLint ctx_attr[] = { EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE };
    EGLContext ctx = eglCreateContext(dpy, cfg, EGL_NO_CONTEXT, ctx_attr);
    if (ctx == EGL_NO_CONTEXT) {
        printf("eglCreateContext FAILED (0x%x)\n", eglGetError());
        return 1;
    }

    if (!eglMakeCurrent(dpy, surf, surf, ctx)) {
        printf("eglMakeCurrent FAILED (0x%x)\n", eglGetError());
        return 1;
    }

    printf("GL_VENDOR   : %s\n", (const char *)glGetString(GL_VENDOR));
    printf("GL_RENDERER : %s\n", (const char *)glGetString(GL_RENDERER));
    printf("GL_VERSION  : %s\n", (const char *)glGetString(GL_VERSION));

    glClearColor(0.2f, 0.4f, 0.6f, 1.0f);
    glClear(GL_COLOR_BUFFER_BIT);
    printf("glClear -> err=0x%x\n", glGetError());
    printf("=== EGLTEST DONE ===\n");
    return 0;
}
