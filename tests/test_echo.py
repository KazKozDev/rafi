"""The microphone without Rafi's own voice."""

import array
import math
import random

import pytest

from rafi.live import echo

pytest.importorskip("livekit")
CHUNK_S = 0.04


def pcm(values) -> bytes:
    return array.array("h", (int(max(-1, min(1, v)) * 32_767) for v in values)).tobytes()


def level(data: bytes) -> float:
    a = array.array("h", data)
    return math.sqrt(sum(v * v for v in a) / len(a)) / 32_768


def voice(seconds: float, seed: int) -> list[float]:
    """Noise in syllables: like speech, it never repeats."""
    rnd, low, out = random.Random(seed), 0.0, []
    for i in range(int(seconds * echo.RATE)):
        low += (rnd.uniform(-1, 1) - low) * 0.3
        out.append(low * max(0.0, math.sin(2 * math.pi * 3 * i / echo.RATE)))
    return out


def test_its_own_voice_is_taken_out_and_the_user_stays():
    own, user = voice(5, 1), voice(1, 2)
    delay, start = int(0.12 * echo.RATE), 4 * echo.RATE
    heard = [0.0] * delay + [0.4 * v for v in own[:-delay]]
    both = heard[:start] + [a + 0.4 * b for a, b in zip(heard[start:], user)]
    canceller, size, cleaned = echo.create(), int(CHUNK_S * echo.RATE), b""
    canceller.play(pcm(own), 0.0)
    for n, i in enumerate(range(0, len(both), size)):
        cleaned += canceller.clean(pcm(both[i : i + size]), n * CHUNK_S)
    second = 2 * echo.RATE
    assert len(cleaned) == 5 * second
    alone = level(cleaned[2 * second : 4 * second])
    assert alone < level(pcm(heard)) / 10
    assert level(cleaned[4 * second :]) > 5 * alone


def test_the_voice_missed_by_a_paused_microphone_is_skipped():
    canceller = echo.create()
    canceller.play(bytes(2 * echo.RATE), 10.0)
    canceller.clean(bytes(echo.FRAME), 10.5)
    assert len(canceller._voice) == echo.RATE - echo.FRAME
    canceller.flush()
    assert canceller.clean(bytes(echo.FRAME // 2), 10.6) == b""  # half a frame waits for the rest
