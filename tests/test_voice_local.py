"""Kept helpers for other test modules (test_cli_task_history imports
`_fake_capture`): dictation tests lived here until speech-to-text was
removed; voice now streams to Live only."""

from rafi.cli import build_parser


def _fake_capture(monkeypatch):
    from PIL import Image

    from rafi.types import DisplayGeometry

    class Backend:
        name = "test"

        def grab(self, display, max_edge):
            return Image.new("RGB", (320, 200), "white")

    display = DisplayGeometry(1, 0, 0, 320, 200, 1.0)
    monkeypatch.setattr("rafi.capture.backends.make_backend", lambda *a, **k: Backend())
    monkeypatch.setattr("rafi.capture.displays.pick_display", lambda *a, **k: display)
    monkeypatch.setattr("rafi.capture.displays.cursor_position", lambda: (10.0, 10.0))


def test_cli_flags_exist():
    for argv in (
        ["run", "--stt-language", "es"],
        ["serve", "--stt-language", "fr"],
    ):
        assert build_parser().parse_args(argv).stt_language in {"es", "fr", None}
