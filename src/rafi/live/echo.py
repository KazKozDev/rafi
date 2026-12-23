"""Takes Rafi's own voice and steady noise out of the microphone (WebRTC),
so the user can break in while it speaks."""

from __future__ import annotations

RATE = 24_000  # PCM16 mono, both ways
FRAME = RATE // 100 * 2  # WebRTC takes exactly 10 ms
SILENCE = bytes(FRAME)
# The microphone and the voice advance together. If the microphone paused for
# longer than this, the part of the voice it missed is skipped.
MAX_LAG_S = 0.2


def create() -> EchoCanceller | None:
    """None where the library is missing: then nobody listens while Rafi speaks."""
    try:
        from livekit import rtc
    except (ImportError, OSError):
        return None
    return EchoCanceller(rtc)


class EchoCanceller:
    def __init__(self, rtc):
        self._frame = rtc.AudioFrame
        self._apm = rtc.AudioProcessingModule(echo_cancellation=True, noise_suppression=True, high_pass_filter=True)
        self._voice = b""  # sent to the client, not yet matched with the microphone
        self._mic = b""  # less than one frame
        self._due_t = 0.0  # when the first byte of `_voice` is heard

    def play(self, voice: bytes, now: float) -> None:
        if not self._voice:
            self._due_t = now
        self._voice += voice

    def flush(self) -> None:
        self._voice = b""

    def clean(self, pcm: bytes, now: float) -> bytes:
        """The microphone without the voice, in whole frames."""
        self._catch_up(now)
        self._mic += pcm
        whole = len(self._mic) // FRAME * FRAME
        ready, self._mic = self._mic[:whole], self._mic[whole:]
        return b"".join(self._clean_frame(ready[i : i + FRAME]) for i in range(0, whole, FRAME))

    def _catch_up(self, now: float) -> None:
        if self._voice and now - self._due_t > MAX_LAG_S:
            missed = int((now - self._due_t) * 100) * FRAME
            self._voice, self._due_t = self._voice[missed:], now

    def _clean_frame(self, mic: bytes) -> bytes:
        voice, self._voice = self._voice[:FRAME], self._voice[FRAME:]
        self._due_t += 0.01
        self._apm.process_reverse_stream(self._pack((voice + SILENCE)[:FRAME]))
        self._apm.set_stream_delay_ms(0)  # it measures the delay itself
        frame = self._pack(mic)
        self._apm.process_stream(frame)
        return bytes(frame.data)

    def _pack(self, pcm: bytes):
        return self._frame(bytearray(pcm), RATE, 1, FRAME // 2)
