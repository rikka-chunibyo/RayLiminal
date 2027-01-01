#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/classes/image_texture.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/classes/rendering_server.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/godot.hpp>
#include <godot_cpp/variant/dictionary.hpp>

#include <GLES3/gl3.h>
#include <cerrno>
#include <cstring>
#include <mutex>
#include <string>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

extern "C" int rayliminal_receive_gpu_frame_into(int socket, GLuint *texture, int *width, int *height,
        int final_frame, GLuint (*target)(void *, int, int), void *data);

using namespace godot;

class RayLiminalGpuReceiver : public RefCounted {
    GDCLASS(RayLiminalGpuReceiver, RefCounted)

    std::mutex mutex;
    int listener = -1;
    int peer = -1;
    std::string path;
    Ref<ImageTexture> target;
    Ref<ImageTexture> latest;
    int64_t serial = 0;
    bool failed = false;

    static GLuint destination(void *data, int width, int height) {
        auto &receiver = *static_cast<RayLiminalGpuReceiver *>(data);
        auto &texture = receiver.target;
        if (texture.is_null() || texture->get_width() != width || texture->get_height() != height) {
            texture = ImageTexture::create_from_image(Image::create_empty(width, height, false, Image::FORMAT_RGBA8));
        }
        return static_cast<GLuint>(RenderingServer::get_singleton()->texture_get_native_handle(texture->get_rid()));
    }

protected:
    static void _bind_methods() {
        ClassDB::bind_method(D_METHOD("listen_for_frames", "path"), &RayLiminalGpuReceiver::listen_for_frames);
        ClassDB::bind_method(D_METHOD("receive_frame"), &RayLiminalGpuReceiver::receive_frame);
        ClassDB::bind_method(D_METHOD("snapshot"), &RayLiminalGpuReceiver::snapshot);
    }

public:
    ~RayLiminalGpuReceiver() override {
        if (peer >= 0) close(peer);
        if (listener >= 0) close(listener);
        if (!path.empty()) unlink(path.c_str());
    }

    bool listen_for_frames(const String &socket_path) {
        std::lock_guard lock(mutex);
        if (listener >= 0 || peer >= 0) return false;
        sockaddr_un address{};
        const auto utf8 = socket_path.utf8();
        if (utf8.length() <= 0 || static_cast<size_t>(utf8.length()) >= sizeof(address.sun_path)) return false;
        address.sun_family = AF_UNIX;
        std::strcpy(address.sun_path, utf8.get_data());
        listener = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
        if (listener < 0) return false;
        if (bind(listener, reinterpret_cast<sockaddr *>(&address), sizeof(address)) != 0) {
            close(listener);
            listener = -1;
            return false;
        }
        path = address.sun_path;
        return listen(listener, 1) == 0;
    }

    // Only run in the render thread's EGL context.
    void receive_frame() {
        std::lock_guard lock(mutex);
        if (failed) return;
        if (peer < 0) {
            if (listener < 0) return;
            peer = accept4(listener, nullptr, nullptr, SOCK_CLOEXEC | SOCK_NONBLOCK);
            if (peer < 0) {
                failed = errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR;
                return;
            }
        }
        GLuint texture = 0;
        int width = 0, height = 0;
        const int result = rayliminal_receive_gpu_frame_into(peer, &texture, &width, &height, 0, destination, this);
        if (result < 0) {
            close(peer);
            peer = -1;
            failed = true;
        } else if (result > 0) {
            latest = target;
            ++serial;
        }
    }

    Dictionary snapshot() {
        Dictionary result;
        // Never block the scene on a GPU copy that is still in flight.
        std::unique_lock lock(mutex, std::try_to_lock);
        if (lock.owns_lock()) {
            result["serial"] = serial;
            result["texture"] = latest;
            result["failed"] = failed;
        }
        return result;
    }
};

void initialize_gpu(ModuleInitializationLevel level) {
    if (level == MODULE_INITIALIZATION_LEVEL_SCENE) ClassDB::register_class<RayLiminalGpuReceiver>();
}

void deinitialize_gpu(ModuleInitializationLevel) {}

extern "C" GDExtensionBool GDE_EXPORT rayliminal_gpu_init(
        GDExtensionInterfaceGetProcAddress address, GDExtensionClassLibraryPtr library,
        GDExtensionInitialization *initialization) {
    GDExtensionBinding::InitObject init(address, library, initialization);
    init.register_initializer(initialize_gpu);
    init.register_terminator(deinitialize_gpu);
    init.set_minimum_library_initialization_level(MODULE_INITIALIZATION_LEVEL_SCENE);
    return init.init();
}
