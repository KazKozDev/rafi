"""Live mode: one always-on realtime session (voice + screen) that acts
through Rafi line commands. See the Live mode section of the README."""

from __future__ import annotations

import importlib
from contextlib import suppress

from ..config import split_spec
from .agent import LIVE_PROMPT, TOOLS, LiveAgent
from .base import PER_MINUTE, PRICES, LiveBackend, LiveEvent, Usage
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
    "PER_MINUTE",
    "Found",
    "ProviderGrounder",
    "Resolver",
    "match_ax",
    "make_backend",
    "make_grounder",
    "fallbacks",
    "is_qwen_omni",
    "takes_text",
    "DEFAULT_LIVE",
]

# The native full-duplex model is the default Live path: the microphone
# streams straight to the model (any language, no local STT layer), and
# FALLBACKS walks back to the half-duplex Gemini Live models when it cannot
# connect. The OpenAI-compatible STT-pipeline backends stay opt-in presets.
DEFAULT_LIVE = "gemini-duplex:gemini-live-duplex-1"
LIVE_VENDORS = {
    "gemini-live": "gemini",
    "gemini": "gemini",
    "gemini-duplex": "interactions",
    "openai-realtime": "openai",
    "realtime": "openai",
    "openai": "openai",
    "qwen": "qwen",
    "qwen-omni": "qwen",
    "dashscope": "qwen",
    "fake": "fake",
}

# One model, two names: the chat-completions id and the realtime websocket
# id are the same Omni model on every Qwen vendor spelling. The websocket
# backend appends the suffix itself (see qwen.create).
QWEN_OMNI_MODELS = {"qwen3.8-omni-flash", "qwen3.8-omni-flash-realtime"}


QWEN_GROUNDER = "dashscope:qwen3.8-omni-flash"


def make_grounder(cfg, live_spec: str) -> ProviderGrounder | None:
    """Finds elements on the screenshot when the app does not list them.

    Without a usable `grounder` setting, a Qwen Live session asks Qwen itself:
    that company gets the whole screen already, so nobody new sees it.
    "none" keeps the search to the app's own element list."""
    if cfg.grounder == "none":
        return None
    for spec in (cfg.grounder, QWEN_GROUNDER if is_qwen_omni(live_spec) else ""):
        if spec:
            with suppress(Exception):  # no key for that company: try the next
                return ProviderGrounder(spec, cfg)
    return None


def is_qwen_omni(spec: str | None) -> bool:
    vendor, model = split_spec(spec or "")
    return LIVE_VENDORS.get(vendor) == "qwen" and model in QWEN_OMNI_MODELS


def takes_text(spec: str | None) -> bool:
    """Whether the model takes typed requests inside the session. The
    full-duplex Gemini model hears only the microphone."""
    vendor, model = split_spec(spec or DEFAULT_LIVE)
    if LIVE_VENDORS.get(vendor) != "interactions":
        return LIVE_VENDORS.get(vendor) is not None
    from .interactions import TEXT_TURN_MODELS

    return model.startswith(TEXT_TURN_MODELS)


def make_backend(spec: str | None, config, **kw) -> LiveBackend:
    vendor, model = split_spec(spec or DEFAULT_LIVE)
    mod = LIVE_VENDORS.get(vendor)
    if mod is None:
        raise ValueError(f"unknown live provider {vendor!r}; known: {', '.join(sorted(LIVE_VENDORS))}")
    module = importlib.import_module(f"{__name__}.{mod}")
    return module.create(model, config, **kw)


# When the chosen Live model cannot connect (quota, model not served), the
# brain tries the next one from the same company and protocol family. Never
# another company: the app named this one to the user before Live started.
FALLBACKS: dict[tuple[str, str], tuple[str, ...]] = {
    ("gemini", "gemini-live-1"): ("gemini-live:gemini-4-live",),
    ("interactions", "gemini-live-duplex-1"): ("gemini-live:gemini-live-1", "gemini-live:gemini-4-live"),
}


def fallbacks(spec: str | None) -> tuple[str, ...]:
    """Specs to try, in order, after `spec` fails to connect."""
    vendor, model = split_spec(spec or DEFAULT_LIVE)
    return FALLBACKS.get((LIVE_VENDORS.get(vendor, ""), model), ())
