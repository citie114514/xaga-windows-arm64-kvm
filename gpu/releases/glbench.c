// GL 渲染吞吐：连续画 N 帧全屏三角形，测 FPS 与每帧耗时
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

#ifndef EGL_PLATFORM_SURFACELESS_MESA
#define EGL_PLATFORM_SURFACELESS_MESA 0x31DD
#endif

static const char *VS =
    "attribute vec2 p;\n"
    "void main(){ gl_Position = vec4(p, 0.0, 1.0); }\n";
static const char *FS =
    "precision mediump float;\n"
    "uniform float t;\n"
    "void main(){ gl_FragColor = vec4(t, 0.5, 1.0 - t, 1.0); }\n";

static GLuint mk_shader(GLenum type, const char *src)
{
    GLuint s = glCreateShader(type);
    glShaderSource(s, 1, &src, NULL);
    glCompileShader(s);
    GLint ok = 0;
    glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
    return ok ? s : 0;
}

static double now_sec(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + ts.tv_nsec / 1e9;
}

int main(int argc, char **argv)
{
    const int W = 256, H = 256;
    const int frames = (argc > 1) ? atoi(argv[1]) : 300;

    EGLDisplay dpy = EGL_NO_DISPLAY;
    PFNEGLGETPLATFORMDISPLAYEXTPROC gpd =
        (PFNEGLGETPLATFORMDISPLAYEXTPROC)eglGetProcAddress("eglGetPlatformDisplayEXT");
    if (gpd) dpy = gpd(EGL_PLATFORM_SURFACELESS_MESA, EGL_DEFAULT_DISPLAY, NULL);
    if (dpy == EGL_NO_DISPLAY) dpy = eglGetDisplay(EGL_DEFAULT_DISPLAY);

    EGLint maj, min;
    if (!eglInitialize(dpy, &maj, &min)) { printf("eglInitialize FAILED\n"); return 1; }
    eglBindAPI(EGL_OPENGL_ES_API);

    const EGLint cfg_attr[] = {
        EGL_SURFACE_TYPE, EGL_PBUFFER_BIT,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
        EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8,
        EGL_NONE
    };
    EGLConfig cfg; EGLint n = 0;
    if (!eglChooseConfig(dpy, cfg_attr, &cfg, 1, &n) || n < 1) { printf("chooseConfig FAILED\n"); return 1; }

    const EGLint pb[] = { EGL_WIDTH, W, EGL_HEIGHT, H, EGL_NONE };
    EGLSurface surf = eglCreatePbufferSurface(dpy, cfg, pb);
    const EGLint ca[] = { EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE };
    EGLContext ctx = eglCreateContext(dpy, cfg, EGL_NO_CONTEXT, ca);
    if (!eglMakeCurrent(dpy, surf, surf, ctx)) { printf("makeCurrent FAILED\n"); return 1; }

    printf("GL_RENDERER : %s\n", (const char *)glGetString(GL_RENDERER));
    printf("resolution  : %dx%d, frames=%d\n", W, H, frames);

    GLuint tex = 0;
    glGenTextures(1, &tex);
    glBindTexture(GL_TEXTURE_2D, tex);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, W, H, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);

    GLuint fbo = 0;
    glGenFramebuffers(1, &fbo);
    glBindFramebuffer(GL_FRAMEBUFFER, fbo);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex, 0);
    if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) {
        printf("FBO incomplete\n"); return 1;
    }

    GLuint vs = mk_shader(GL_VERTEX_SHADER, VS);
    GLuint fs = mk_shader(GL_FRAGMENT_SHADER, FS);
    GLuint prog = glCreateProgram();
    glAttachShader(prog, vs); glAttachShader(prog, fs);
    glBindAttribLocation(prog, 0, "p");
    glLinkProgram(prog);
    glUseProgram(prog);
    GLint uloc = glGetUniformLocation(prog, "t");

    static const GLfloat verts[6] = { -1.0f, -1.0f,  3.0f, -1.0f,  -1.0f, 3.0f };
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, verts);
    glEnableVertexAttribArray(0);
    glViewport(0, 0, W, H);

    /* 预热 */
    for (int i = 0; i < 10; i++) {
        glClear(GL_COLOR_BUFFER_BIT);
        glDrawArrays(GL_TRIANGLES, 0, 3);
    }
    glFinish();

    const double t0 = now_sec();
    for (int i = 0; i < frames; i++) {
        glClearColor(0.0f, 0.0f, 0.0f, 1.0f);
        glClear(GL_COLOR_BUFFER_BIT);
        glUniform1f(uloc, (float)(i % 100) / 100.0f);
        glDrawArrays(GL_TRIANGLES, 0, 3);
    }
    glFinish();
    const double dt = now_sec() - t0;

    printf("err         : 0x%x\n", glGetError());
    printf("elapsed     : %.3f s\n", dt);
    printf("FPS         : %.1f\n", frames / dt);
    printf("per frame   : %.3f ms\n", dt * 1000.0 / frames);
    printf("pixels/s    : %.1f M\n", (double)frames * W * H / dt / 1e6);
    printf("=== GLBENCH DONE ===\n");
    return 0;
}
