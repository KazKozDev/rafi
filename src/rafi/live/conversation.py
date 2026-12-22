"""What outlives one Live session.

Live is opened for a request and closed when it is done (`is_idle`), so the
next one starts as a blank conversation. `LiveLog` carries the last exchanges
over, and `on_topic` tells whether something just said nearby continues them.
"""

from __future__ import annotations

import time
from dataclasses import dataclass
from typing import Callable

from ..decide.base import Question

LOG_ENTRIES = 16
LOG_CHARS = 240
LOG_TTL_S = 15 * 60.0
TOPIC_TIMEOUT_S = 6.0
MAX_HEARD_CHARS = 600


class LiveLog:
    """The last things said and done over Live, oldest first."""

    def __init__(self, now: Callable[[], float] = time.monotonic):
        self._now = now
        self._entries: tuple[tuple[float, str], ...] = ()

    def add(self, who: str, text: str) -> None:
        line = " ".join(text.split())[:LOG_CHARS]
        if line:
            self._entries = (*self._entries, (self._now(), f"{who}: {line}"))[-LOG_ENTRIES:]

    def clear(self) -> None:
        self._entries = ()

    def lines(self) -> list[str]:
        return [line for t, line in self._entries if self._now() - t <= LOG_TTL_S]

    def prompt(self) -> str:
        """Instructions for a new session; "" when there is nothing recent."""
        lines = self.lines()
        if not lines:
            return ""
        return (
            "\n\nEarlier in this conversation (a record of what was already said and done; "
            "never repeat these actions, use it only to understand what the user refers to):\n" + "\n".join(lines)
        )


def topic_question() -> Question:
    return Question(
        name="on_topic",
        kind="predicate",
        instructions=(
            "`text` was just heard near the microphone. `state.recent` is the user's last exchange with "
            "Rafi, a voice assistant that controls this computer. Is `text` a request, correction or answer "
            "meant for Rafi (a follow-up to that exchange or a new command for the computer), rather than "
            "talk with another person, a call, or a video playing?"
        ),
    )


async def on_topic(decider, text: str, recent: list[str]) -> bool:
    answers = await decider.decide([topic_question()], text=text[:MAX_HEARD_CHARS], state={"recent": recent})
    return bool(answers) and (answers[0].probability or 0.0) >= 0.5


@dataclass(frozen=True)
class IdleRules:
    """When a Live session opened for one request is over."""

    after_reply_s: float = 4.0  # quiet this long after the last reply or action
    unused_s: float = 12.0  # opened, and nothing was asked
    stuck_s: float = 45.0  # a reply or an end of speech that never came
    # Talk without a typed request or an action: a television or people nearby
    # keep the microphone busy, and Live is paid by the minute. A follow-up
    # opens it again.
    no_work_s: float = 60.0  # close in the next pause
    talk_only_s: float = 120.0  # close even while somebody talks


def is_idle(
    rules: IdleRules, now: float, *, last_event: float, used: bool, waiting: bool, busy: bool, last_work: float
) -> bool:
    """`waiting`: a reply is due or the user is speaking. `busy`: an action, a
    delegated task, a confirmation or the agent's voice is still going."""
    if busy:
        return False
    no_work = now - last_work
    if no_work >= rules.talk_only_s or (no_work >= rules.no_work_s and not waiting):
        return True
    quiet = now - last_event
    if waiting:
        return quiet >= rules.stuck_s
    return quiet >= (rules.after_reply_s if used else rules.unused_s)
