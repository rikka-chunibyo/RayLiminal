import os
from pathlib import Path
import socket
import sys
from types import SimpleNamespace
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "linux_bridge"))
import gpu_capture


class GpuCaptureTests(unittest.TestCase):
    def sample(self, fd):
        caps_values = {"format": "DMA_DRM", "drm-format": "XR24:0x100000000000001",
                       "width": 1920, "height": 1080}
        caps = SimpleNamespace(
            get_structure=lambda _index: SimpleNamespace(get_string=caps_values.get, get_value=caps_values.get),
            get_features=lambda _index: SimpleNamespace(contains=lambda name: name == "memory:DMABuf"),
        )
        memory = SimpleNamespace(get_sizes=lambda: (8192, 16, 8192))
        buffer = SimpleNamespace(n_memory=lambda: 1, peek_memory=lambda _index: memory)
        sample = SimpleNamespace(get_caps=lambda: caps, get_buffer=lambda: buffer)
        metadata = SimpleNamespace(n_planes=1, width=1920, height=1080, offset=[64], stride=[7680])
        video = SimpleNamespace(buffer_get_video_meta=lambda _buffer: metadata)
        allocators = SimpleNamespace(is_dmabuf_memory=lambda _memory: True, dmabuf_memory_get_fd=lambda _memory: fd)
        return sample, video, allocators

    def test_preserves_gpu_layout_and_descriptor(self):
        fd = os.memfd_create("transport-test")
        self.addCleanup(os.close, fd)
        packet, borrowed = gpu_capture.frame_packet(*self.sample(fd))
        self.assertEqual(gpu_capture.FRAME.unpack(packet),
                         (b"RLG1", 1920, 1080, b"XR24", 0x100000000000001, 80, 7680))
        producer, renderer = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        with producer, renderer:
            renderer.send(b"\x01")
            self.assertTrue(gpu_capture.send_frame(producer, packet, borrowed))
            message, received, _, _ = socket.recv_fds(renderer, len(packet), 1)
            try:
                self.assertEqual(message, packet)
                self.assertEqual(len(received), 1)
                self.assertEqual(os.fstat(received[0]).st_ino, os.fstat(fd).st_ino)
            finally:
                for handle in received:
                    os.close(handle)

    def test_refuses_system_memory(self):
        sample, video, allocators = self.sample(-1)
        allocators.is_dmabuf_memory = lambda _memory: False
        with self.assertRaisesRegex(RuntimeError, "system memory"):
            gpu_capture.frame_packet(sample, video, allocators)

    def test_stops_on_renderer_rejection(self):
        fd = os.memfd_create("rejected-frame")
        self.addCleanup(os.close, fd)
        producer, renderer = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        with producer, renderer:
            renderer.send(b"\x00")
            with self.assertRaisesRegex(RuntimeError, "rejected"):
                gpu_capture.send_frame(producer, b"frame", fd)
