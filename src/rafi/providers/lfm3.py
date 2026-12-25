"""LFM3-VL-2B-ComputerUse on this computer, through llama-server. It only finds
elements on a screenshot; it never plans, and nothing leaves the machine.

It always clicks somewhere, also when the target is not there. So it is asked
whether the target is in the part of the screen it chose; a "no" raises, and the
caller asks another model."""

from __future__ import annotations

import asyncio
import base64
import json
from io import BytesIO
from urllib.parse import urlsplit

from PIL import Image

from ..commands import GRID
from ..config import _is_loopback
from ..types import Frame
from ._http import client
from .base import ProviderError

NEAR = 0.3  # the second look: this part of each side, around the first answer
NEAR_SCALE = 2
TIMEOUT_S = 6.0
NOT_RUNNING = "The local element finder is not running. In the Rafi folder, run: make grounder"
CLICK = {
    "type": "function",
    "function": {
        "name": "click",
        "description": f"Click at a point on the screen. Coordinates are normalized 0..{GRID}.",
        "parameters": {
            "type": "object",
            "properties": {"x": {"type": "integer"}, "y": {"type": "integer"}},
            "required": ["x", "y"],
        },
    },
}


def _data_url(image: Image.Image) -> str:
    out = BytesIO()
    image.save(out, "JPEG", quality=85)
    return "data:image/jpeg;base64," + base64.b64encode(out.getvalue()).decode()


def _near(size: tuple[int, int], point: tuple[float, float]) -> tuple[int, int, int, int]:
    """The box around `point` (0..1 of each side), inside the picture."""
    sides = [int(side * NEAR) for side in size]
    starts = [int(min(max(0, p * s - w / 2), s - w)) for p, s, w in zip(point, size, sides)]
    return starts[0], starts[1], starts[0] + sides[0], starts[1] + sides[1]


class LFM3Provider:
    name = "lfm3"

    def __init__(self, model: str, base_url: str):
        self.model, self.base_url = model, base_url

    async def _ask(self, image: str, text: str, **options) -> dict:
        content = [{"type": "image_url", "image_url": {"url": image}}, {"type": "text", "text": text}]
        body = {
            "model": self.model,
            "messages": [{"role": "user", "content": content}],
            "temperature": 0,
            "max_tokens": 60,
            "chat_template_kwargs": {"enable_thinking": False},
            **options,
        }
        try:
            reply = await client(self.base_url).post(f"{self.base_url}/chat/completions", json=body)
            return reply.raise_for_status().json()["choices"][0]["message"]
        except Exception as exc:
            raise ProviderError(NOT_RUNNING) from exc

    async def _sees(self, image: str, target: str) -> bool:
        text = f"Is this visible on the screen: {target}? Answer yes or no."
        reply = await self._ask(image, text, max_tokens=4)  # with a tool in the request it always says no
        return str(reply.get("content") or "").strip().lower().startswith("yes")

    async def _click(self, image: str, target: str) -> tuple[float, float] | None:
        reply = await self._ask(image, target, tools=[CLICK])
        try:
            args = json.loads(reply["tool_calls"][0]["function"]["arguments"])
            x, y = float(args["x"]) / GRID, float(args["y"]) / GRID
        except (KeyError, IndexError, TypeError, ValueError):
            return None
        return (x, y) if 0 <= x <= 1 and 0 <= y <= 1 else None

    async def locate(self, target: str, frame: Frame) -> tuple[int, int]:
        """The centre of `target` in frame pixels, or ProviderError when this
        model is not the one to say."""
        async with asyncio.timeout(TIMEOUT_S):
            with Image.open(BytesIO(frame.jpeg)) as opened:
                screen = opened.convert("RGB")
            first = await self._click(_data_url(screen), target)
            if first is None:
                raise ProviderError("the local model gave no place")
            x0, y0, x1, y1 = box = _near(screen.size, first)
            part = screen.crop(box)
            part = part.resize((part.width * NEAR_SCALE, part.height * NEAR_SCALE), Image.Resampling.LANCZOS)
            near = _data_url(part)
            if not await self._sees(near, target):
                raise ProviderError("the local model does not see it")
            second = await self._click(near, target)
        if second is None:
            x, y = first[0] * screen.width, first[1] * screen.height
        else:
            x, y = x0 + second[0] * (x1 - x0), y0 + second[1] * (y1 - y0)
        return min(frame.width - 1, round(x)), min(frame.height - 1, round(y))


def create(model: str, config) -> LFM3Provider:
    url = config.base_url("lfm3")
    if not _is_loopback(urlsplit(url).hostname or ""):
        raise ProviderError("lfm3 runs on this computer only: its base URL must be a loopback address")
    return LFM3Provider(model or "computer-use", url)
