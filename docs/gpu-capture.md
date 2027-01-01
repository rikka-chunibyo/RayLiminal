# GPU capture

Linux releases try DMA-BUF capture automatically on KDE Wayland with the bundled extension. Run the main executable directly. Use `./RayLiminal.x86_64 -- --cpu-capture` to opt out for one launch.

## KDE Plasma on Wayland

The capture helper opens the usual ScreenCast portal and negotiates `memory:DMABuf,format=DMA_DRM` directly between PipeWire and an appsink. The caps advertise explicit linear packed RGB DRM formats, which PipeWire requires to negotiate DMA-BUF. The helper passes one packed RGB plane as a Unix descriptor with its DRM modifier, stride and offset. It holds the PipeWire sample until the renderer acknowledges it.

The EGL importer blits into a Godot-owned texture on the render thread. The sample stays alive until that work completes. Allocation or a size change may upload an empty texture once. Capture frames are transferred by GPU blit without CPU pixel readback. The prototype waits for GPU completion with `glFinish`; a future version can use per-frame fences to avoid that stall.

Run `./linux_bridge/setup-linux.sh --gpu-capture` to verify and install the GPU capture dependencies. On Ubuntu and Debian, `gir1.2-gst-plugins-base-1.0` provides GstVideo and GstAllocators. Open a new screen after installing them so its capture worker can try DMA-BUF again.

For a local build, use the Godot 4.5 C++ bindings. You can use an out-of-tree extension for development:

```sh
cmake -S linux_bridge/godot_gpu -B /tmp/rayliminal-gpu-build \
  -DGODOT_CPP_DIR=/absolute/path/to/godot-cpp-4.5 \
  -DGODOTCPP_TARGET=template_release -DCMAKE_BUILD_TYPE=Release
cmake --build /tmp/rayliminal-gpu-build -j4
RAYLIMINAL_GPU_EXTENSION=/tmp/rayliminal-gpu-build/rayliminal_gpu.gdextension \
  ./RayLiminal.x86_64
```

Use **Add screen** for a KDE virtual monitor, or share a desktop window or monitor through the workspace menu. If negotiation or import fails, the helper reopens the same approved portal stream with the existing CPU pipeline. Rotation and resolution changes switch that screen to the existing pipeline for the rest of its session. Input sent through the portal works while DMA-BUF capture is active. The GPU path uses the compositor’s native frame size.

The performance overlay shows **PipeWire FPS** for each portal capture. It counts video buffers received before app-side conversion or frame pacing. It ignores corrupted buffers and duplicate sequence numbers when available. Sequence gaps do not count as delivered frames. **Capture FPS** counts frames RayLiminal actually publishes to its workspace. Unchanged content can produce fewer PipeWire frames.

The standalone probe requests one frame and prints the renderer and size.

Build from the repository root with EGL and GLES development libraries. The probe also needs GStreamer with its PipeWire plugin and the GstVideo and GstAllocators Python introspection bindings.

```sh
g++ -std=c++17 -O2 linux_bridge/gpu_import.cpp linux_bridge/gpu_probe.cpp \
    -lEGL -lGLESv2 -o /tmp/rayliminal-kde-gpu-probe
probe_dir=$(mktemp -d)
EGL_PLATFORM=wayland /tmp/rayliminal-kde-gpu-probe "$probe_dir/frame.sock"
```

After the probe prints its socket path, run the capture helper from a second terminal and pass that path.

```sh
/usr/bin/python3 linux_bridge/desktop_window.py --monitor --gpu-socket /path/from/the/probe/frame.sock
```

Select a monitor when KDE asks. Remove the temporary directory after the probe exits. The producer rejects software-memory frames and unsupported layouts. The standalone probe exercises read-only sharing. Continuous GPU rotation and resizing, format negotiation against the renderer’s supported modifiers, and asynchronous GPU buffering remain integration work. An Xvfb screen uses a separate capture backend.

## Windows

The Direct3D probe captures one frame with DXGI, copies it to a shared GPU texture on a Direct3D 11 device, and verifies that a Direct3D 12 queue can consume it after a shared fence. The probe leaves the pixels in graphics resources.

```sh
x86_64-w64-mingw32-g++ -std=c++17 -O2 -static -municode \
    windows_bridge/gpu_capture_probe.cpp -ld3d11 -ld3d12 -ldxgi \
    -o RayLiminal-gpu-probe.exe
```

Run `RayLiminal-gpu-probe.exe DISPLAY1` from PowerShell, using the active physical or virtual display’s Windows device number. The test uses the output's adapter for both devices. RayLiminal still needs a native bridge into Godot’s D3D12 render device and a policy for displays on a different adapter.
