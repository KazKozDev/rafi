"""Live mode: one always-on realtime session (voice + screen) that acts
through Rafi line commands. See the Live mode section of the README."""

from __future__ import annotations

import importlib
from contextlib import suppress
from dataclasses import replace
from typing import Any

from ..config import split_spec
from .agent import LIVE_PROMPT, TOOLS, LiveAgent
from .base import PRICES, LiveBackend, LiveEvent, Usage
from .conversation import IdleRules, LiveLog
from .resolve import Found, ProviderGrounder, Resolver, match_ax

__all__ = [
    "LIVE_PROMPT",
    "TOOLS",
    "IdleRules",
    "LiveAgent",
    "LiveLog",
    "LiveBackend",
    "LiveEvent",
    "Usage",
    "PRICES",
    "Found",
    "ProviderGrounder",
    "Resolver",
    "match_ax",
    "make_backend",
    "make_grounder",
    "fallbacks",
    "DEFAULT_LIVE",
]

DEFAULT_LIVE = "qwen:qwen3.8-omni-flash-realtime"
LIVE_VENDORS = {
    "qwen": "qwen",
    "qwen-omni": "qwen",
    "dashscope": "qwen",
    "gemini-live": "gemini",
    "gemini": "gemini",
    "ollama": "ollama",
    "fake": "fake",
}

# Who finds elements on the screenshot in each Live session: the company (or
# this computer) that gets the whole screen already, so nobody new sees it.
GROUNDERS = {
    "qwen": "dashscope:qwen3.8-omni-flash",
    "gemini": "gemini-computer-use:gemini-3.5-flash-lite",
    "ollama": "ollama:gemma4",
}


def _engine(spec: str | None) -> tuple[str, str]:
    """(module, model) of a Live spec; an unknown vendor has no module."""
    vendor, model = split_spec(spec or DEFAULT_LIVE)
    return LIVE_VENDORS.get(vendor, ""), model


class LocalFirst:
    """The finder on this computer; the engine's own when that one is not
    running or does not see the target."""

    def __init__(self, local: Any, other: "ProviderGrounder | LocalFirst | None"):
        self.local, self.other, self.name = local, other, local.name

    async def locate(self, target, frame):
        try:
            return await self.local.locate(target, frame)
        except Exception:  # it says so itself, or the server is off
            return await self.other.locate(target, frame) if self.other is not None else None


def make_grounder(cfg, live_spec: str) -> ProviderGrounder | LocalFirst | None:
    """Finds elements on the screenshot when the app does not list them: the
    one the user named (`grounder`), else the Live engine's own. "none" keeps
    the search to the app's own element list."""
    if cfg.grounder == "none":
        return None
    if split_spec(cfg.grounder)[0] == "lfm3":
        from ..providers import lfm3

        with suppress(Exception):
            return LocalFirst(
                lfm3.create(split_spec(cfg.grounder)[1], cfg), make_grounder(replace(cfg, grounder=""), live_spec)
            )
    for spec in (cfg.grounder, GROUNDERS.get(_engine(live_spec)[0], "")):
        if spec:
            with suppress(Exception):  # no key for that company: try the next
                return ProviderGrounder(spec, cfg)
    return None


def speaks(spec: str | None) -> bool:
    """Whether the engine takes the `speak` and `voice` options."""
    return _engine(spec)[0] == "qwen"


def make_backend(spec: str | None, config, **kw) -> LiveBackend:
    mod, model = _engine(spec)
    if not mod:
        raise ValueError(f"unknown live provider {split_spec(spec)[0]!r}; known: {', '.join(sorted(LIVE_VENDORS))}")
    module = importlib.import_module(f"{__name__}.{mod}")
    return module.create(model, config, **kw)


# When the chosen Live model cannot connect (quota, model not served), the
# brain tries the next one from the same company. Never another company: the
# app named this one to the user before Live started.
FALLBACKS: dict[tuple[str, str], tuple[str, ...]] = {
    ("gemini", "gemini-live-1"): ("gemini-live:gemini-4-live",),
}


def fallbacks(spec: str | None) -> tuple[str, ...]:
    """Specs to try, in order, after `spec` fails to connect."""
    return FALLBACKS.get(_engine(spec), ())
