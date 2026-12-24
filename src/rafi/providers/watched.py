"""A planner whose silence is noticed: the user is told when the model takes
long to begin its reply, and every reply leaves one line of timings."""

from __future__ import annotations

import asyncio
import time
from contextlib import suppress
from typing import Any, AsyncIterator, Awaitable, Callable

from .base import Provider

LATE_AFTER_S = 8.0  # by now the user wonders whether they were heard


class WatchedProvider:
    """`late(True)` is called when no reply has begun for long, `late(False)`
    once that wait is over. `report` gets the timings, never any content."""

    def __init__(
        self,
        provider: Provider,
        *,
        late: Callable[[bool], Awaitable[None]],
        report: Callable[[str], None],
        late_after_s: float = LATE_AFTER_S,
    ) -> None:
        self._provider, self._late, self._report = provider, late, report
        self._late_after_s = late_after_s

    def __getattr__(self, name: str) -> Any:
        if name.startswith("_"):
            raise AttributeError(name)
        return getattr(self._provider, name)

    async def stream(self, messages, **options) -> AsyncIterator[str]:
        start = time.monotonic()
        reply = self._provider.stream(messages, **options)
        first = asyncio.ensure_future(anext(reply))
        # Stop, a correction or a refused line ends the reading early: no failure of the model.
        outcome, began, told = "cut short", None, False
        try:
            await asyncio.wait({first}, timeout=self._late_after_s)
            if not first.done():
                told = True
                await self._late(True)
            chunk = await first
            began = time.monotonic() - start
            if told:
                told = False
                await self._late(False)
            yield chunk
            async for chunk in reply:
                yield chunk
            outcome = "ok"
        except StopAsyncIteration:
            outcome = "empty"
        except Exception:
            outcome = "failed"
            raise
        finally:
            first.cancel()
            await asyncio.gather(first, return_exceptions=True)
            with suppress(Exception):  # the reply has already told what went wrong
                await reply.aclose()  # type: ignore[attr-defined]
            if told:
                await self._late(False)
            begun = "none" if began is None else f"{began:.1f} s"
            self._report(f"model reply {outcome}: began {begun}, ended {time.monotonic() - start:.1f} s")
