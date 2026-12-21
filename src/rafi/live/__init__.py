"""Live mode: one always-on realtime session (voice + screen) that acts
through Rafi line commands. See the Live mode section of the README."""

from __future__ import annotations

import importlib

from ..config import split_spec
from .agent import LIVE_PROMPT, TOOLS, LiveAgent
from .base import PER_MINUTE, PRICES, LiveBackend, LiveEvent, Usage
from .resolve import Found, ProviderGrounder, Resolver, match_ax

__all__ = [
    "LIVE_PROMPT",
    "TOOLS",
    "LiveAgent",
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
    "fallbacks",
    "is_qwen_omni",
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
    "compat-live": "openai_compat_live",
    "deepseek-live": "openai_compat_live",
    "dashscope-live": "openai_compat_live",
    "alibaba-live": "openai_compat_live",
    "deepinfra-live": "openai_compat_live",
    "fireworks-live": "openai_compat_live",
    "baseten-live": "openai_compat_live",
    "openrouter-live": "openai_compat_live",
    "openai-compat-live": "openai_compat_live",
    "ollama-live": "openai_compat_live",
    "fake": "fake",
}

COMPAT_LIVE_PREFIXES = {
    "deepseek-live": "deepseek",
    "dashscope-live": "dashscope",
    "alibaba-live": "alibaba",
    "deepinfra-live": "deepinfra",
    "fireworks-live": "fireworks",
    "baseten-live": "baseten",
    "openrouter-live": "openrouter",
    "openai-compat-live": "openai-compatible",
    "ollama-live": "ollama",
}


# One model, two names: the chat-completions id and the realtime websocket
# id are the same Omni model on every Qwen vendor spelling. The websocket
# backend appends the suffix itself (see qwen.create).
QWEN_OMNI_MODELS = {"qwen3.8-omni-flash", "qwen3.8-omni-flash-realtime"}


def is_qwen_omni(spec: str | None) -> bool:
    vendor, model = split_spec(spec or "")
    return LIVE_VENDORS.get(vendor) == "qwen" and model in QWEN_OMNI_MODELS


def uses_local_stt_pipeline(spec: str | None) -> bool:
    """True when the Live backend transcribes audio via config.stt rather than
    streaming raw microphone PCM to a cloud audio model."""
    vendor, _ = split_spec(spec or DEFAULT_LIVE)
    return LIVE_VENDORS.get(vendor) == "openai_compat_live"


def make_backend(spec: str | None, config, **kw) -> LiveBackend:
    vendor, model = split_spec(spec or DEFAULT_LIVE)
    mod = LIVE_VENDORS.get(vendor)
    if mod is None:
        raise ValueError(f"unknown live provider {vendor!r}; known: {', '.join(sorted(LIVE_VENDORS))}")
    module = importlib.import_module(f"{__name__}.{mod}")
    if vendor in COMPAT_LIVE_PREFIXES:
        kw = {**kw, "vendor_prefix": COMPAT_LIVE_PREFIXES[vendor]}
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
