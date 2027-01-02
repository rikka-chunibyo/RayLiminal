"""KDE's display layout follows the places of the screens in the glasses."""

import json
from pathlib import Path
import sys
import tempfile
import types
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "linux_bridge"))

import desktop_window
import kwin_workspace

HD = (1920, 1080)
A, B, C = (kwin_workspace.VIRTUAL_PREFIX + name for name in "abc")


def panel(output, x, y=0, width=40.7, height=23.6):
    return {"output": output, "x": x, "y": y, "width": width, "height": height}


class ArrangeTests(unittest.TestCase):
    def test_neighbours_touch_in_the_order_they_are_seen(self):
        places = kwin_workspace.arrange([panel(A, 0), panel(B, -47), panel(C, 47, 4)], dict.fromkeys((A, B, C), HD), (1920, 0))
        self.assertEqual(places, {B: (1920, 0), A: (3840, 0), C: (5760, 0)})

    def test_a_screen_above_lines_up(self):
        places = kwin_workspace.arrange([panel(A, 0), panel(B, 1, 23)], {A: HD, B: HD}, (100, 50))
        self.assertEqual(places, {B: (100, 50), A: (100, 1130)})

    def test_rows_keep_their_offset_but_always_share_an_edge(self):
        half = kwin_workspace.arrange([panel(A, 0), panel(B, 20.35, 23)], {A: HD, B: HD}, (0, 0))
        self.assertAlmostEqual(half[B][0] - half[A][0], 960, delta=2)
        far = kwin_workspace.arrange([panel(A, 0), panel(B, 120, 23)], {A: HD, B: HD}, (0, 0))
        self.assertEqual(far[B][0] - far[A][0], 960)

    def test_a_tall_screen_is_centred_beside_a_wide_one(self):
        places = kwin_workspace.arrange([panel(A, 0), panel(B, 47, 0, 23.6, 40.7)], {A: HD, B: (1080, 1920)}, (0, 0))
        self.assertEqual(places, {A: (0, 420), B: (1920, 0)})


class ArrangerTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = Path(folder.name) / "arrangement.json"
        self.moves = []
        workspace = types.SimpleNamespace(watch_geometry=lambda changed: None, move_outputs=self.moves.append)
        self.arranger = desktop_window.ScreenArranger(workspace, Path(folder.name))
        self.now = 100
        clock = patch.object(desktop_window.time, "monotonic", lambda: self.now)
        clock.start()
        self.addCleanup(clock.stop)

    def outputs(self, **places):
        names = {"real": "DP-1", "a": A, "b": B}
        self.arranger.receive([{"name": names[key], "x": x, "y": 0, "width": 1920, "height": 1080}
                               for key, x in places.items()])

    def test_moves_screens_once_and_then_respects_kde(self):
        self.path.write_text(json.dumps([panel(A, 0), panel(B, -47)]))
        self.outputs(real=0, a=1920, b=3840)
        self.arranger.check()
        self.assertEqual(self.moves, [{B: (1920, 0), A: (3840, 0)}])
        self.outputs(real=0, a=3840, b=1920)
        self.now += 60
        self.arranger.check()
        self.outputs(real=0, a=1920, b=3840)
        self.arranger.check()
        self.assertEqual(len(self.moves), 1)

    def test_gives_up_if_kde_refuses(self):
        self.path.write_text(json.dumps([panel(A, 0), panel(B, -47)]))
        self.outputs(real=0, a=1920, b=3840)
        for _ in range(20):
            self.arranger.check()
            self.now += 1
        self.assertEqual(len(self.moves), 3)

    def test_waits_until_every_screen_is_known(self):
        self.path.write_text(json.dumps([panel(A, 0)]))
        self.outputs(real=0, a=1920, b=3840)
        self.arranger.check()
        self.path.write_text("[]")
        self.arranger.check()
        self.assertEqual(self.moves, [])


if __name__ == "__main__":
    unittest.main()
