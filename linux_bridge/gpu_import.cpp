#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES3/gl3.h>
#include <GLES2/gl2ext.h>
#include <sys/socket.h>
#include <unistd.h>

#include <array>
#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <cstring>

namespace {
struct FramePacket {
    char magic[4];
    std::uint32_t width, height, fourcc;
    std::uint64_t modifier;
    std::uint32_t offset, pitch;
};
static_assert(sizeof(FramePacket) == 32);

bool receive_frame(int socket, FramePacket &frame, int &fd) {
    iovec payload{&frame, sizeof(frame)};
    alignas(cmsghdr) std::array<char, CMSG_SPACE(sizeof(int) * 4)> ancillary{};
    msghdr message{};
    message.msg_iov = &payload;
    message.msg_iovlen = 1;
    message.msg_control = ancillary.data();
    message.msg_controllen = ancillary.size();
    const auto size = recvmsg(socket, &message, MSG_CMSG_CLOEXEC | MSG_DONTWAIT);
    if (size <= 0) return false;
    unsigned count = 0;
    for (auto *control = CMSG_FIRSTHDR(&message); control; control = CMSG_NXTHDR(&message, control)) {
        if (control->cmsg_level != SOL_SOCKET || control->cmsg_type != SCM_RIGHTS) continue;
        auto *data = CMSG_DATA(control);
        const auto bytes = control->cmsg_len - CMSG_LEN(0);
        for (std::size_t i = 0; i + sizeof(int) <= bytes; i += sizeof(int)) {
            int received;
            std::memcpy(&received, data + i, sizeof(received));
            if (++count == 1) fd = received;
            else close(received);
        }
    }
    return size == sizeof(frame) && !(message.msg_flags & (MSG_TRUNC | MSG_CTRUNC)) && count == 1
        && std::memcmp(frame.magic, "RLG1", 4) == 0 && frame.width && frame.width <= 8192
        && frame.height && frame.height <= 8192 && frame.pitch && frame.pitch <= INT32_MAX
        && frame.offset <= INT32_MAX;
}

using TargetTexture = GLuint (*)(void *, int, int);

GLuint import_frame(EGLDisplay display, const FramePacket &frame, int fd, TargetTexture destination, void *data) {
    auto create_image = reinterpret_cast<PFNEGLCREATEIMAGEKHRPROC>(eglGetProcAddress("eglCreateImageKHR"));
    auto destroy_image = reinterpret_cast<PFNEGLDESTROYIMAGEKHRPROC>(eglGetProcAddress("eglDestroyImageKHR"));
    auto bind_image = reinterpret_cast<PFNGLEGLIMAGETARGETTEXTURE2DOESPROC>(eglGetProcAddress("glEGLImageTargetTexture2DOES"));
    if (!create_image || !destroy_image || !bind_image) return 0;

    EGLint attributes[] = {
        EGL_WIDTH, static_cast<EGLint>(frame.width), EGL_HEIGHT, static_cast<EGLint>(frame.height),
        EGL_LINUX_DRM_FOURCC_EXT, static_cast<EGLint>(frame.fourcc), EGL_DMA_BUF_PLANE0_FD_EXT, fd,
        EGL_DMA_BUF_PLANE0_OFFSET_EXT, static_cast<EGLint>(frame.offset),
        EGL_DMA_BUF_PLANE0_PITCH_EXT, static_cast<EGLint>(frame.pitch),
        EGL_NONE, 0, EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT, static_cast<EGLint>(frame.modifier >> 32), EGL_NONE,
    };
    const char *extensions = eglQueryString(display, EGL_EXTENSIONS);
    if (!extensions || !std::strstr(extensions, "EGL_EXT_image_dma_buf_import")) {
        std::fputs("The EGL display does not support DMA-BUF imports.\n", stderr);
        return 0;
    }
    if (std::strstr(extensions, "EGL_EXT_image_dma_buf_import_modifiers")) {
        attributes[12] = EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT;
        attributes[13] = static_cast<EGLint>(frame.modifier);
    } else if (frame.modifier != 0) {
        return 0;
    }
    auto image = create_image(display, EGL_NO_CONTEXT, EGL_LINUX_DMA_BUF_EXT, nullptr, attributes);
    if (image == EGL_NO_IMAGE_KHR) {
        std::fprintf(stderr, "EGL DMA-BUF import failed (0x%x) for %.4s modifier 0x%llx, %ux%u, stride %u, offset %u.\n",
                static_cast<unsigned>(eglGetError()), reinterpret_cast<const char *>(&frame.fourcc),
                static_cast<unsigned long long>(frame.modifier), frame.width, frame.height, frame.pitch, frame.offset);
        return 0;
    }

    const GLuint target = destination ? destination(data, frame.width, frame.height) : 0;
    if (destination && !target) {
        destroy_image(display, image);
        return 0;
    }

    // An older error of the renderer must not count as a failed copy. A lost context never stops reporting one.
    for (int i = 0; i < 16 && glGetError() != GL_NO_ERROR; ++i) {}
    GLint previous_texture, previous_read, previous_draw;
    glGetIntegerv(GL_TEXTURE_BINDING_2D, &previous_texture);
    glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &previous_read);
    glGetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &previous_draw);
    const bool scissor = glIsEnabled(GL_SCISSOR_TEST);
    GLuint texture[2], framebuffer[2];
    glGenTextures(destination ? 1 : 2, texture);
    if (destination) texture[1] = target;
    glGenFramebuffers(2, framebuffer);
    glBindTexture(GL_TEXTURE_2D, texture[0]);
    bind_image(GL_TEXTURE_2D, image);
    if (!destination) {
        glBindTexture(GL_TEXTURE_2D, texture[1]);
        glTexStorage2D(GL_TEXTURE_2D, 1, GL_RGBA8, frame.width, frame.height);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    }
    glBindFramebuffer(GL_READ_FRAMEBUFFER, framebuffer[0]);
    glFramebufferTexture2D(GL_READ_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, texture[0], 0);
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, framebuffer[1]);
    glFramebufferTexture2D(GL_DRAW_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, texture[1], 0);
    bool copied = false;
    const auto read_status = glCheckFramebufferStatus(GL_READ_FRAMEBUFFER);
    const auto draw_status = glCheckFramebufferStatus(GL_DRAW_FRAMEBUFFER);
    if (read_status == GL_FRAMEBUFFER_COMPLETE && draw_status == GL_FRAMEBUFFER_COMPLETE) {
        if (scissor) glDisable(GL_SCISSOR_TEST);
        glBlitFramebuffer(0, 0, frame.width, frame.height, 0, 0, frame.width, frame.height, GL_COLOR_BUFFER_BIT, GL_NEAREST);
        if (scissor) glEnable(GL_SCISSOR_TEST);
        const auto error = glGetError();
        copied = error == GL_NO_ERROR;
        if (!copied) std::fprintf(stderr, "OpenGL DMA-BUF copy failed (0x%x).\n", error);
        // The compositor reuses the buffer after the acknowledgement, so the copy has to be complete by then.
        glFinish();
    } else {
        std::fprintf(stderr, "DMA-BUF framebuffer is incomplete (read 0x%x, draw 0x%x).\n", read_status, draw_status);
    }
    glBindTexture(GL_TEXTURE_2D, previous_texture);
    glBindFramebuffer(GL_READ_FRAMEBUFFER, previous_read);
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, previous_draw);
    glDeleteFramebuffers(2, framebuffer);
    glDeleteTextures(1, texture);
    destroy_image(display, image);
    if (copied) return texture[1];
    if (!destination) glDeleteTextures(1, texture + 1);
    return 0;
}
}  // namespace

// Call on the current GLES 3 render context. The caller owns the returned texture.
// Returns 1 for a frame, 0 for no queued frame and -1 for a failed or closed stream.
extern "C" int rayliminal_receive_gpu_frame_into(int socket, GLuint *texture, int *width, int *height,
        int final_frame, TargetTexture target, void *data) {
    FramePacket frame{};
    int fd = -1;
    errno = 0;
    if (!receive_frame(socket, frame, fd)) {
        if (fd >= 0) close(fd);
        if (errno == EAGAIN || errno == EWOULDBLOCK) return 0;
        shutdown(socket, SHUT_RDWR);
        return -1;
    }
    const auto display = eglGetCurrentDisplay();
    *texture = display == EGL_NO_DISPLAY ? 0 : import_frame(display, frame, fd, target, data);
    close(fd);
    const char acknowledgement = *texture ? (final_frame ? 2 : 1) : 0;
    if (send(socket, &acknowledgement, 1, MSG_NOSIGNAL) != 1 || !*texture) {
        if (*texture && !target) glDeleteTextures(1, texture);
        shutdown(socket, SHUT_RDWR);
        return -1;
    }
    *width = static_cast<int>(frame.width);
    *height = static_cast<int>(frame.height);
    return 1;
}

extern "C" int rayliminal_receive_gpu_frame(int socket, GLuint *texture, int *width, int *height, int final_frame) {
    return rayliminal_receive_gpu_frame_into(socket, texture, width, height, final_frame, nullptr, nullptr);
}
