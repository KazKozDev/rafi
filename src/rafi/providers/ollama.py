"""Gemma 4 on this computer, through Ollama. Nothing leaves the machine."""

from __future__ import annotations

import re
from typing import AsyncIterator, Sequence

from ..commands import GRID
from ._http import client
from .base import Frame, Message, ProviderError, ToolSpec
from .openai_compatible import OpenAICompatibleProvider

FAMILY = "gemma4"
BOX = re.compile(r"\[\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*\]")
MISSING = f"Gemma 4 is not on this computer. In Terminal, run: ollama pull {FAMILY}:e4b"
NOT_RUNNING = "Ollama is not running. Open the Ollama app, then try again."


def native_url(base_url: str) -> str:
    """Ollama's own API next to its OpenAI-compatible one."""
    return base_url.rstrip("/").removesuffix("/v1")


async def installed(base_url: str, model: str) -> str:
    """The tag to run. "gemma4" is whichever Gemma 4 here can hear and see;
    never a `cloud` tag, which would send the screen away."""
    if model.endswith("cloud"):
        raise ProviderError(f"{model} runs in Ollama's cloud, not on this computer. {MISSING}")
    if ":" in model:
        return model
    root = native_url(base_url)
    http = client(root)
    try:
        tags = (await http.get(f"{root}/api/tags")).raise_for_status().json()
        names = [str(m.get("name", "")) for m in tags.get("models") or []]
        # The advised size first: 12b hears Russian worse and repeats a finished click.
        for name in sorted((n for n in names if n.startswith(f"{model}:")), key=lambda n: (":e4b" not in n, n)):
            if name.endswith("cloud"):
                continue
            show = (await http.post(f"{root}/api/show", json={"model": name})).raise_for_status().json()
            if {"audio", "vision", "tools"} <= set(show.get("capabilities") or ()):
                return name
    except Exception as exc:
        raise ProviderError(NOT_RUNNING) from exc
    raise ProviderError(MISSING)


class OllamaProvider(OpenAICompatibleProvider):
    async def stream(
        self,
        messages: list[Message],
        *,
        images: Sequence[Frame] = (),
        tools: Sequence[ToolSpec] = (),
        max_tokens: int = 800,
    ) -> AsyncIterator[str]:
        self.model = await installed(self.base_url, self.model)
        async for delta in super().stream(messages, images=images, tools=tools, max_tokens=max_tokens):
            yield delta

    async def locate(self, target: str, frame: Frame) -> tuple[int, int] | None:
        """The centre of `target` in frame pixels. Gemma boxes a control well
        and points at it badly, so it is asked for the box."""
        ask = f'Detect "{target}" in the screenshot. Reply with JSON only: [{{"box_2d":[y1,x1,y2,x2]}}], or [] if it is not there.'
        reply = "".join([part async for part in self.stream([Message("user", ask)], images=[frame], max_tokens=200)])
        m = BOX.search(reply)
        if m is None:
            return None
        y1, x1, y2, x2 = (min(int(n), GRID) for n in m.groups())
        return round((x1 + x2) / 2 / GRID * (frame.width - 1)), round((y1 + y2) / 2 / GRID * (frame.height - 1))


def create(model: str, config) -> OllamaProvider:
    model = model or FAMILY
    return OllamaProvider(
        model,
        config.api_key("ollama"),
        config.base_url("ollama"),
        vendor="ollama",
        think_off=not config.ollama_think(model),
    )
