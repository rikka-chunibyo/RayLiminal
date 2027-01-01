#include <EGL/egl.h>
#include <GLES3/gl3.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

#include <chrono>
#include <cstdio>
#include <cstring>
#include <iostream>
#include <thread>

extern "C" int rayliminal_receive_gpu_frame(int socket, GLuint *texture, int *width, int *height, int final_frame);

namespace {
struct Context {
    EGLDisplay display = EGL_NO_DISPLAY;
    EGLSurface surface = EGL_NO_SURFACE;
    EGLContext context = EGL_NO_CONTEXT;

    bool open() {
        display = eglGetDisplay(EGL_DEFAULT_DISPLAY);
        if (display == EGL_NO_DISPLAY || !eglInitialize(display, nullptr, nullptr) || !eglBindAPI(EGL_OPENGL_ES_API))
            return false;
        const char *extensions = eglQueryString(display, EGL_EXTENSIONS);
        const bool surfaceless = extensions && std::strstr(extensions, "EGL_KHR_surfaceless_context");
        const EGLint config_attributes[] = {
            EGL_SURFACE_TYPE, surfaceless ? EGL_DONT_CARE : EGL_PBUFFER_BIT, EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
            EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_NONE,
        };
        EGLConfig config{};
        EGLint count = 0;
        if (!eglChooseConfig(display, config_attributes, &config, 1, &count) || count != 1) return false;
        const EGLint surface_attributes[] = {EGL_WIDTH, 1, EGL_HEIGHT, 1, EGL_NONE};
        const EGLint context_attributes[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
        if (!surfaceless) surface = eglCreatePbufferSurface(display, config, surface_attributes);
        context = eglCreateContext(display, config, EGL_NO_CONTEXT, context_attributes);
        return (surfaceless || surface != EGL_NO_SURFACE) && context != EGL_NO_CONTEXT
            && eglMakeCurrent(display, surface, surface, context);
    }

    ~Context() {
        if (display == EGL_NO_DISPLAY) return;
        eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        if (context != EGL_NO_CONTEXT) eglDestroyContext(display, context);
        if (surface != EGL_NO_SURFACE) eglDestroySurface(display, surface);
        eglTerminate(display);
    }
};
}  // namespace

int main(int argc, char **argv) {
    sockaddr_un address{};
    if (argc != 2 || std::strlen(argv[1]) >= sizeof(address.sun_path)) {
        std::cerr << "Usage: rayliminal-kde-gpu-probe /private/directory/frame.sock\n";
        return 2;
    }
    Context context;
    if (!context.open()) {
        std::cerr << "Unable to create an EGL / OpenGL ES 3 context.\n";
        return 1;
    }
    address.sun_family = AF_UNIX;
    std::strcpy(address.sun_path, argv[1]);
    int listener = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0);
    if (listener < 0 || bind(listener, reinterpret_cast<sockaddr *>(&address), sizeof(address)) != 0) {
        std::perror("Create GPU probe socket");
        if (listener >= 0) close(listener);
        return 1;
    }
    std::cout << "Waiting for a portal capture at " << argv[1] << std::endl;
    int peer = listen(listener, 1) == 0 ? accept4(listener, nullptr, nullptr, SOCK_CLOEXEC) : -1;
    close(listener);
    unlink(argv[1]);
    if (peer < 0) return 1;
    GLuint texture = 0;
    int width = 0, height = 0, result = 0;
    for (unsigned attempt = 0; attempt < 1500 && result == 0; ++attempt) {
        result = rayliminal_receive_gpu_frame(peer, &texture, &width, &height, 1);
        if (result == 0) std::this_thread::sleep_for(std::chrono::milliseconds(100));
    }
    close(peer);
    if (result != 1) {
        std::cerr << "No frame could be imported and copied on the GPU.\n";
        return 1;
    }
    glDeleteTextures(1, &texture);
    std::cout << "Imported and copied " << width << 'x' << height << " on "
              << glGetString(GL_RENDERER) << " without CPU pixel readback.\n";
    return 0;
}
