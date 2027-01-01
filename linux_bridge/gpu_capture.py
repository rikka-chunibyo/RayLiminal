"""Export one outstanding PipeWire DMA-BUF at a time to a native renderer."""

import os
import socket
import struct
import time

FRAME = struct.Struct("<4sII4sQII")
RGB_FORMATS = {"XR24", "AR24", "XB24", "AB24"}
# PipeWire drops DMA_DRM caps without an explicit drm-format. Bare fourccs advertise
# the linear modifier, which the importer supports without a driver-specific layout.
DMA_CAPS = ("video/x-raw(memory:DMABuf),format=DMA_DRM,drm-format=(string){"
            + ",".join(sorted(RGB_FORMATS)) + "}")


def frame_packet(sample, video, allocators):
    """Get the layout and borrowed fd of a single-plane RGB DMA-BUF without mapping it."""
    caps = sample.get_caps()
    description = caps.get_structure(0)
    if not caps.get_features(0).contains("memory:DMABuf") or description.get_string("format") != "DMA_DRM":
        raise RuntimeError("PipeWire did not negotiate DMA-BUF video.")
    fourcc, _, modifier = (description.get_string("drm-format") or "").partition(":")
    if fourcc not in RGB_FORMATS:
        raise RuntimeError(f"Unsupported DMA-BUF format: {fourcc}")
    modifier = int(modifier, 16) if modifier else 0
    width, height = description.get_value("width"), description.get_value("height")
    buffer = sample.get_buffer()
    metadata = video.buffer_get_video_meta(buffer)
    if (not metadata or metadata.n_planes != 1 or (metadata.width, metadata.height) != (width, height)
            or buffer.n_memory() != 1 or metadata.stride[0] <= 0):
        raise RuntimeError("DMA-BUF did not provide a supported single-plane layout.")
    memory = buffer.peek_memory(0)
    if not allocators.is_dmabuf_memory(memory):
        raise RuntimeError("PipeWire delivered system memory.")
    _, offset, _ = memory.get_sizes()
    return (FRAME.pack(b"RLG1", width, height, fourcc.encode("ascii"), modifier,
                       offset + metadata.offset[0], metadata.stride[0]),
            allocators.dmabuf_memory_get_fd(memory))


def send_frame(connection, packet, fd):
    socket.send_fds(connection, [packet], [fd])
    # The GstSample remains live until the renderer has finished using this buffer.
    acknowledgement = connection.recv(2)
    if acknowledgement not in (b"\x01", b"\x02"):
        raise RuntimeError("GPU receiver disconnected or rejected the frame.")
    return acknowledgement == b"\x01"


def load_bindings():
    import gi

    gi.require_version("GstVideo", "1.0")
    gi.require_version("GstAllocators", "1.0")
    from gi.repository import GstAllocators, GstVideo

    return GstVideo, GstAllocators


def stream(portal, gst, receiver_path, node=None, stop_when=lambda: False, on_frame=lambda: None, fps=60, service_input=None, restart_when=lambda: False, rate=None):
    """Use the existing portal session. A failed import ends the GPU stream."""
    GstVideo, GstAllocators = load_bindings()
    with socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET) as connection:
        connection.settimeout(2)
        connection.connect(str(receiver_path))
        if node is None:
            node = portal.open()
        while receive_frames(portal, gst, node, connection, GstVideo, GstAllocators, stop_when,
                             on_frame, fps, service_input, restart_when, rate):
            # The portal owns the output and the socket owns the renderer. Recreate only the
            # pipeline and its PipeWire connection, so both survive a capture restart.
            pass


def receive_frames(portal, gst, node, connection, video, allocators, stop_when,
                   on_frame, fps, service_input, restart_when, rate):
    from panel_host import FramePacer

    remote_fd = portal.remote()
    pipeline = None
    try:
        pipeline = gst.parse_launch(
            f"pipewiresrc name=pipewire fd={remote_fd} path={node} ! {DMA_CAPS} ! "
            "appsink name=frames max-buffers=1 drop=true sync=false enable-last-sample=false"
        )
        if rate is not None:
            rate.attach(pipeline, gst)
        bus = pipeline.get_bus()
        sink = pipeline.get_by_name("frames")
        context = portal.glib.MainContext.default()
        start_failed = pipeline.set_state(gst.State.PLAYING) == gst.StateChangeReturn.FAILURE
        deadline = time.monotonic() + 15
        pacer = FramePacer(fps)
        pull_timeout = (10 if service_input is not None else 50) * gst.MSECOND
        while start_failed or (not portal.cancelled and not portal.closed and not stop_when()):
            while context.pending():
                context.iteration(False)
            event = bus.pop_filtered(gst.MessageType.ERROR | gst.MessageType.EOS)
            if event:
                if event.type == gst.MessageType.ERROR:
                    error, _ = event.parse_error()
                    raise RuntimeError(f"PipeWire DMA-BUF negotiation failed: {error.message}")
                raise RuntimeError("The PipeWire DMA-BUF stream ended.")
            if start_failed:
                raise RuntimeError("PipeWire DMA-BUF startup failed without a GStreamer bus error.")
            if restart_when():
                return True
            if service_input is not None:
                service_input()
            if rate is not None:
                rate.sample()
            wait = pacer.wait(time.monotonic())
            if wait > 0:
                time.sleep(min(wait, 0.01))
                continue
            sample = sink.emit("try-pull-sample", pull_timeout)
            if sample is not None:
                packet, fd = frame_packet(sample, video, allocators)
                keep_running = send_frame(connection, packet, fd)
                sample = None
                if deadline is not None:
                    on_frame()
                    deadline = None
                pacer.accept(time.monotonic())
                if not keep_running:
                    return
            elif deadline is not None and time.monotonic() >= deadline:
                raise RuntimeError("The compositor did not send DMA-BUF frames.")
    finally:
        if pipeline is not None:
            pipeline.set_state(gst.State.NULL)
        os.close(remote_fd)
