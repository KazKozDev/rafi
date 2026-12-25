"""The always-on live session: one realtime model hears the user and watches
the screen; its function calls become Rafi line commands.

    mic PCM ──────────────┐
    screen frames (≤fps) ─┼─> LiveBackend (Qwen Omni / Gemini Live / Gemma 4)
                          │         │ tool calls          │ transcripts, audio
                          │         v                     v
                          │   act / find / check / say / task   -> client bubble, speaker
                          │     │      │      │            └─ delegate -> planner loop
                          │     │      │      └─ Decider (Decisions API)
                          │     │      └─ Resolver: AX tree -> grounding model
                          │     └─ Session.live_act -> safety gate -> computer.commands
"""

from __future__ import annotations

import asyncio
import json
import re
import sys
import time
from dataclasses import dataclass, field
from io import BytesIO
from typing import Any, Awaitable, Callable, Sequence

from PIL import Image, ImageChops

from .. import draw
from ..commands import GRID, NORM1000, POINTER, VERB_ALIASES, Command, Rejected, grid_to_frame, parse_line
from ..decide.base import Question
from ..config import language_name
from ..redact import redact
from ..types import Frame, ToolSpec
from ..providers.base import ProviderError
from . import echo
from .conversation import IdleRules, LiveLog, is_idle
from .base import LiveBackend, LiveEvent, Usage, voiced
from .resolve import Found, Resolver

ALL_DONE = "NOTHING_LEFT"
# Before a reply that only reports work: kept in History, not shown.
REPORT = "[done]"
LIVE_PROMPT = f"""You are Rafi. You operate the user's {"Windows PC" if sys.platform == "win32" else "Mac"} for them. They speak or type; you see their screen, and get a new picture of it after each action.

How to work:
1. Do, do not talk about it. What the user wants done or looked up is carried out on the computer with act, never answered from memory. Reply without tools only when nothing has to be done or looked up: then just answer, without opening anything.
2. Finish the whole request. It often has several steps. After each act result look at the new screen and call act again for the next step, until every part is done. Text without a tool call ends your turn: never announce a next step, just take it.
3. Check before you say it is done: go through each part of the request and find it on the newest screen. A result of ok means the input was sent, not that it had the effect. If the screen does not show the effect, continue or try another way.
4. If a step fails or an element is not found, try again differently: describe it by the text visible on it, wait for a page to load, scroll, or use the keyboard. Do not give up and do not report a failure while a way is left. If you are stuck, hand the whole request over with task("delegate"): a slower helper that thinks longer finishes it. Only what needs the user (a password, a choice, a purchase) is told to the user.
5. Do exactly what was asked and nothing more. Do not send, submit, buy or delete anything the user did not ask for. Told not to send? Type and stop there.
6. Requests are short, and speech recognition misspells names. Understand what they refer to from the screen and from what was said before. Correct an obvious mishearing yourself. Ask one short question only when two readings lead to different actions.
7. Say only what you did and what you can read on the newest screen. Never fill in a number, name, price or result from memory or by guessing. If the page does not show it, look further, or say that it is not there. If an action failed, never report it as done.
8. When finished, reply in the user's language in one short sentence: the result, or the answer you found on the screen. Never read out coordinates.

Tools:
- act(lines): run command lines in order, one per item:
    open "AppName"       quit "AppName"       open "https://..."
    click @"target"      double @"target"     move @"target"      scroll @"target" 0 5
    type "text"          press KEY[+KEY]      wait MS
  @"target" names one visible element. If it has text on it, write exactly that text and nothing else: this is found at once. Describe it only when it has no text or the same text appears twice. A ref from find (@t1) works too. Never write pixel coordinates.
  Put lines in one call only while you know what the screen will look like; after opening an app, a page or a chat, look first.
  To fill a field: click @"the field", then type "text", then press enter if it should submit. To replace text: click the field, press {"ctrl" if sys.platform == "win32" else "cmd"}+a, then type. To go to a web address in a browser: press {"ctrl" if sys.platform == "win32" else "cmd"}+l, type the address, press enter.
  open takes the name of an app or a full web address, never a request in words.
  Open and quit apps by name with open and quit, in any language, never with Spotlight or {"alt+f4" if sys.platform == "win32" else "cmd+q"}.
  If typing or a click is reported as unverified, look at the screen before repeating it.
- find(target): whether an element is visible and where; returns a ref like t1.
- draw(lines): only when the user asks to be shown where something is. It puts marks on top of the screen and changes nothing in an app: to make a drawing in a document use the app's own tools with act, or delegate. Not for answers:
    circle @"target" RADIUS    step K @"target" "text"    label @"target" "text"    arrow X Y @"target"    clear
- say(text): a short message on screen, only for something the user must read later.
- task(op, text): "delegate" gives the planner a long job to do while you keep talking, "add" notes a task for later, "status" lists tasks, "stop" stops the delegated job. Do ordinary requests yourself; when stuck, delegate instead of reporting a failure.

The user may call you by name; it may be misspelled. If you hear only the name, wait silently. If the user corrects you, follow the correction. Letters spelled one by one mean that exact word."""
REPORT_PROMPT = f"""

What the user sees of your text. Before the final reply, decide which kind it is:
- The user is waiting for information, in any part of the request: reply with the information itself, without a mark, and do not mention the steps.
- A question to the user, small talk, or a problem that stopped you: no mark either.
- Only actions were asked: the user watches the screen, and a report disturbs them. Begin the reply with {REPORT}.
If unsure, leave the mark out."""
CHECK_PROMPT = """
- check(question): yes/no question about the current screen, answered by a fast verifier. Use it to confirm an outcome you cannot see clearly."""

# Sent when the model stops, with the screen as it is now: it tends to stop
# after a step or two, or to announce the next step instead of taking it.
REVIEW = (
    '[Rafi note, not the user] You stopped. The request was: "{request}". {record}This is the screen now. '
    "Go through every part of the request. If a part that needs an action is not done yet, or the screen does not "
    "show its effect, call act now for the next step, without text. Never repeat a part that is done, and add "
    "nothing that was not asked. If you told the user something that did not happen or that the screen does not show "
    "(a message sent, a number, a name), do it or find it now, or correct yourself in one sentence. If you stopped "
    'because you found no way, call task with op "delegate" now. {heard}'
    "If everything is done, or it was only a question you answered, or you are waiting "
    f"for the user, reply with exactly {ALL_DONE}."
)
HEARD_ALREADY = "The user heard your reply already: never say it again in other words. "
NOT_HEARD_YET = (
    "The user has not heard your reply yet: it is told when nothing is missing. If it is wrong, reply with the "
    "whole corrected answer in one sentence instead. "
)
HELPER_DONE = (
    '[Rafi note, not the user] The helper worked on "{request}" and ended ({state}): {note}. This is the screen '
    "now. Give the user the final reply: the result, or, if it did not finish, what is in the way. Do not act."
)
ENDED = '[Rafi note, not the user] The work on "{request}" ended ({state}): {note}'
SAY_RESULT = "\nSay this result to the user now, in the same words, and nothing else."
SAY_PROBLEM = "\nTell the user now in one short sentence what is in the way. Do not act."
DOUBTED = (
    "A separate check of the screen found that a part of the request is NOT done. Find that part and do it now, "
    "another way than before. "
)
DOUBT_THRESHOLD = 0.85
RECORD_LINES = 12
PLAIN_AFTER_FAILURES = 3  # act calls that failed in a row
GIVE_UP_AFTER_FAILURES = 8
MAX_REVIEWS = 8  # per request; each one needs an action since the last
ACT_LINE_LIMIT = 12
IDLE_POLL_S = 0.25
REPLY_END_S = 5.0
SCREEN_AFTER_ACT_S = 1.2
# A click or Return can load a page: show the model the page, not its loading.
LOADING_VERBS = frozenset({"click", "double", "press", "open", "el_press"})
SETTLE_STEP_S = 0.15
SETTLE_STILL_S = 0.5  # nothing moved this long after the action: nothing will
SETTLE_REST_S = 0.3  # it moved, then stood still this long: a list closed is not yet a page loaded
SETTLE_MAX_S = 2.0
HOLD_WAIT_S = 3.0  # a short pause of the screen is waited out here
SETTLED_FRACTION = 0.01  # a blinking caret is less
TYPED_DONE = IdleRules(after_reply_s=1.0)
OUT_RATE = 24_000  # the agent's voice, PCM16 mono, to the client
# Agent voice counts as still playing this long after its estimated end:
# the client starts playing a little after the audio arrives here.
PLAYBACK_SLACK_S = 1.0
# The room is quiet again this long after the agent's voice ended.
ECHO_TAIL_S = 0.5
NOT_PLAYING = float("-inf")

TOOLS = [
    ToolSpec(
        "act",
        'Run Rafi command lines in order (click @"target", type "text", press KEY, scroll, wait, open "AppName", quit "AppName"). Use @"description" or a find ref instead of coordinates.',
        {
            "type": "object",
            "properties": {
                "lines": {
                    "type": "array",
                    "items": {"type": "string"},
                    "description": f"One command per item, at most {ACT_LINE_LIMIT} per call.",
                }
            },
            "required": ["lines"],
        },
    ),
    ToolSpec(
        "find",
        "Locate a visible UI element by description. Returns a ref (t1, t2...) for act, or found=false.",
        {"type": "object", "properties": {"target": {"type": "string"}}, "required": ["target"]},
    ),
    ToolSpec(
        "check",
        "Ask a fast verifier a yes/no question about the current screen.",
        {"type": "object", "properties": {"question": {"type": "string"}}, "required": ["question"]},
    ),
    ToolSpec(
        "say",
        "Show a short message to the user on screen.",
        {"type": "object", "properties": {"text": {"type": "string"}}, "required": ["text"]},
    ),
    ToolSpec(
        "draw",
        'Draw on the user\'s screen to show where (circle, arrow, step badge, label, answer card, clear). Never acts. Use @"description" for a place.',
        {
            "type": "object",
            "properties": {
                "lines": {"type": "array", "items": {"type": "string"}, "description": "One draw line per item."}
            },
            "required": ["lines"],
        },
    ),
    ToolSpec(
        "task",
        "Task list and delegation. op: delegate (planner runs a long job in the background), add, status, stop.",
        {
            "type": "object",
            "properties": {
                "op": {"type": "string", "enum": ["delegate", "add", "status", "stop"]},
                "text": {"type": "string"},
            },
            "required": ["op"],
        },
    ),
]

# With the streaming executor Live only listens and speaks.
DO = ToolSpec(
    "do",
    "Have the user's request done on the computer. You get a note when the work ends.",
    {"type": "object", "properties": {"request": {"type": "string"}}, "required": ["request"]},
)
STOP = ToolSpec(
    "stop",
    "Stop the work on the computer at once. Call it whenever the user wants it to stop, wait or be cancelled.",
    {"type": "object", "properties": {}},
)

WORD = re.compile(r"\w+")
_VERB = re.compile(r"^\s*(?:[-*•>]+\s*|\d+[.)]\s+|`+)?([A-Za-z_]+)\b")
REF = re.compile(r'(?:(?<=^)|(?<=[\s(,]))@(?:"([^"]+)"|\'([^\']+)\'|(t\d+)\b)')
BARE_TARGET = re.compile(r'(^|\s)("[^"]+")')
# Lines whose @"target" / @tN become coordinates: pointer actions, and
# Guide's `point` (it shows a place, never acts), whose target is only the
# word right after it: `point "instruction"` is text and stays verbatim.
REF_VERBS = POINTER | {"point"}
RAW_TOLERANCE_PX = 16


@dataclass
class LiveMetrics:
    started_t: float = 0.0
    frames_sent: int = 0
    frames_skipped: int = 0
    audio_s: float = 0.0
    tool_calls: list[dict] = field(default_factory=list)
    usage: Usage = field(default_factory=Usage)
    decisions: int = 0
    decision_tokens: int = 0
    interrupts: int = 0
    errors: list[str] = field(default_factory=list)
    speech_events: list[tuple[float, bool]] = field(default_factory=list)


def diff_box(
    prev: Image.Image | None, cur: Image.Image, threshold: int = 24
) -> tuple[float, tuple[int, int, int, int] | None]:
    """(changed fraction 0..1, bounding box in `cur` pixels) between frames."""
    if prev is None or prev.size != cur.size:
        return 1.0, (0, 0, cur.width, cur.height)
    w = 160
    h = max(1, round(cur.height * w / cur.width))
    a = prev.convert("L").resize((w, h))
    b = cur.convert("L").resize((w, h))
    d = ImageChops.difference(a, b).point(lambda v: 255 if v > threshold else 0)
    box = d.getbbox()
    if box is None:
        return 0.0, None
    sx, sy = cur.width / w, cur.height / h
    full = (int(box[0] * sx), int(box[1] * sy), int(box[2] * sx) + 1, int(box[3] * sy) + 1)
    frac = (box[2] - box[0]) * (box[3] - box[1]) / (w * h)
    return frac, full


QUEUED_AFTER_DENY = "skipped: an earlier action was denied or unverified, so this one did not run"

# Outcome words that mean the line did not run. They also appear inside text
# the user asked to type, so only the outcome is inspected, never the command.
_ACT_FAIL = ("denied", "error", "skipped", "busy", "refused")


def _escaped(text: str, i: int) -> bool:
    """Whether the quote at text[i] is escaped: an odd run of backslashes
    before it. quote() writes a name ending in a backslash as two backslashes
    and then the closing quote, which is not escaped."""
    n = 0
    while i - n - 1 >= 0 and text[i - n - 1] == "\\":
        n += 1
    return n % 2 == 1


def _trailing_group(text: str) -> str | None:
    """The text inside the last balanced parenthesis group at the end of
    `text`, or None. Parentheses inside double-quoted text (element names,
    typed text; inner quotes are backslash-escaped) do not count."""
    if not text.endswith(")"):
        return None
    depth, quoted = 0, False
    for i in range(len(text) - 1, -1, -1):
        c = text[i]
        if c == '"' and not _escaped(text, i):
            quoted = not quoted
        elif quoted:
            continue
        elif c == ")":
            depth += 1
        elif c == "(":
            depth -= 1
            if depth == 0:
                return text[i + 1 : -1]
    return None


def act_denied(status: str) -> bool:
    """True when one `act` or `draw` result says the safety gate or the user
    denied that line: a bare `denied: ...` or the brain's trailing
    `(denied: ...)` group."""
    text = (status or "").strip()
    if text.startswith("denied"):
        return True
    return (_trailing_group(text) or "").startswith("denied")


def act_failed(status: str) -> bool:
    """True when one `act` result says that line did not run.

    A result is either a bare outcome (`busy: ...`, `denied: ...`) or a command
    plus the outcome the brain appends (`type "busy" (ok)`,
    `click 1 2 (denied: risk 1.00 (not confirmed))`).
    """
    text = (status or "").strip()
    if not text or text == "no result":
        return True
    # Only the brain's own trailing group counts: a reason can quote an
    # element name such as button "Send (ok)", which must never read as ok.
    outcome = _trailing_group(text)
    if outcome is None or not outcome.startswith((*_ACT_FAIL, "ok", "pointer ")):
        # No outcome group the brain wrote (bare "busy: ...", or a status
        # that cannot be read): fail closed, so it never lets a batch go on.
        return not text.endswith("(ok)")
    if outcome.startswith("ok"):
        return False
    if outcome.startswith("pointer "):
        kind = outcome.split()[1].rstrip(",") if len(outcome.split()) > 1 else ""
        return kind not in {"done", "pressed"}
    return outcome.startswith(_ACT_FAIL)


class LiveAgent:
    last_act_t: float | None = None
    record: tuple[str, ...] = ()
    failures = 0  # act calls that failed in a row
    last_verb = ""  # of the last line that ran
    resumes = 0  # times this request went on in a new connection
    request, acted, reviews, reviewing, turn_tools = "", False, 0, False, 0

    def __init__(
        self,
        session,
        backend: LiveBackend,
        resolver: Resolver,
        decider,
        *,
        keepalive_s: float = 60.0,
        idle_gap_s: float = 3.0,
        busy_hold_s: float = 4.0,
        burst_s: float = 2.0,
        speak: bool = False,
        doubt: Callable[[str, str], Awaitable[float | None]] | None = None,
        does: bool = False,
        name: str = "",
    ):
        self.s = session
        self.backend = backend
        # A second model compares request and reply with the screen: how surely
        # they disagree, or None when it cannot tell.
        self.doubt = doubt
        self.does = does  # requests go to the streaming executor
        self.name = name  # what the user calls Rafi
        self.resolver = resolver
        self.decider = decider
        self.keepalive_s = keepalive_s
        # Frame pacing (LiveKit-style): the backend's max fps while the user
        # speaks or the agent acts, one frame per `idle_gap_s` otherwise.
        self.idle_gap_s = idle_gap_s
        self.busy_hold_s = busy_hold_s
        # For `burst_s` after an act line ran, changed frames go out at the
        # backend's `burst_fps`: the next step usually depends
        # on what the action just changed on screen.
        self.burst_s = burst_s
        # Spoken replies are opt-in: the model's voice goes to the client only
        # when it asked for it (live.start speak: true); transcripts always do.
        self.speak = speak
        self.last_voice_t = -1e9
        self.last_tool_t = -1e9
        self.trace: list[dict[str, Any]] = []
        self.metrics = LiveMetrics()
        self.refs: dict[str, Found] = {}
        self.tasks: set[asyncio.Task] = set()
        self._tool_tasks: dict[str, asyncio.Task] = {}
        self._cancelled_calls: set[str] = set()
        # Answers to finished calls by id (the newest 64): a call the
        # server delivers again, after a reconnect, gets its answer again
        # and never runs a second time.
        self._answered: dict[str, dict] = {}
        self.repeated_calls = 0
        self.loops: list[asyncio.Task] = []
        self.audio_q: asyncio.Queue[bytes | None] = asyncio.Queue(maxsize=500)
        self.act_lock = asyncio.Lock()
        # Bumped when an act or draw line is denied. A call queued behind the
        # denied one (waiting on act_lock) sees it change and does not run.
        self.denials = 0
        self.last_act_t = None
        self.agent_text = ""
        self.user_text = ""
        self.closed = False
        self.playing_until = NOT_PLAYING  # session clock: estimated end of the voice sent
        # A half-duplex model gets silence from the microphone from its first action or
        # word until the request is done (`_deaf`): it would hear itself, or the
        # room, and break off its own work.
        self.half_duplex = getattr(backend, "half_duplex", False) is True
        self.echo = echo.create()
        self.review_voice = b""  # of the reply to a review: heard only if it corrects something
        self.at_work = False
        # Close by itself once the request is done (live.start auto_close).
        self.auto_close: IdleRules | None = None
        # Opened by a typed request and no voice joined: nothing more can
        # come, so it closes as soon as the request is answered.
        self.typed_only = False
        self.spoken = 0  # requests and remarks of the user so far
        self.asked = 0  # `spoken` when work was last handed over
        self.telling: int | None = None  # `spoken` when the model was asked to say a result
        self.silent_since: int | None = None  # `spoken` when work was handed over without a reply to it
        self.answer_asked = False  # a tool result asked the model for a reply
        self._new_request("")
        self.turn_tools = 0  # tool calls in the model's current response
        self.log: LiveLog = getattr(session, "live_log", None) or LiveLog()
        self.used = False  # the user asked for something in this session
        self.served = False  # and got an answer or had work started
        self.reply_due = False
        self.user_speaking = False
        self.last_event_t = self.last_work_t = session.clock.now()

    # ---------------------------------------------------------------- lifecycle
    async def start(self) -> None:
        apps = getattr(self.s, "apps_hint", "")
        spoken = language_name(getattr(getattr(self.s, "cfg", None), "stt_language", ""))
        language = f"\n\nThe user speaks {spoken}. Everything you say to them is in {spoken}." if spoken else ""
        extra = language + (f"\n\n{apps}" if apps else "") + self.log.prompt()
        # The offline decider cannot see: it would answer yes to everything.
        sees = getattr(self.decider, "name", "") != "local"
        tools = TOOLS if sees else [t for t in TOOLS if t.name != "check"]
        own = getattr(self.backend, "prompt", "")  # a small model has its own tools
        if self.does:
            from ..server.stream import DO_PROMPT

            own, tools = DO_PROMPT, [DO, STOP]
            if self.name:
                extra = f"\n\nThe user calls you {self.name!r}." + extra
        await self.backend.connect(
            (own or LIVE_PROMPT + (CHECK_PROMPT if sees else "") + ("" if self.speak else REPORT_PROMPT)) + extra, tools
        )
        self.metrics.started_t = self.s.clock.now()
        self.loops = [
            asyncio.create_task(self._events()),
            asyncio.create_task(self._frames()),
            asyncio.create_task(self._audio()),
        ]
        self.touch()
        self.loops.append(asyncio.create_task(self._watch_idle()))

    async def close(self) -> None:
        self.closed = True
        self.cancel_tools()
        # A provider disconnect initiates shutdown from the event loop task itself.
        others = [t for t in self.loops if t is not asyncio.current_task()]
        for t in others:
            t.cancel()
        await asyncio.gather(*others, return_exceptions=True)
        await self.backend.close()

    # -------------------------------------------------------- typed and idle
    def touch(self) -> None:
        self.last_event_t = self.s.clock.now()

    def _new_request(self, text: str) -> None:
        self.request = text
        self.spoken += 1
        self.result_shown = False  # the result is in the card and in History already
        self.record = ()  # what really ran for it, for the review
        self.failures = 0
        self.stuck = False  # the last action could not run
        self.handed_over = self.helping = False  # the helper got this request; it is at work
        self.acted = True  # something to review: an action, or the first reply
        self.reviews = 0
        self.claim = ""  # the last reply, shown or not
        self.claims_work = False  # the model itself marked it as a report on work
        self.doubted = False  # the screen speaks against it
        self.reviewing, self.review_voice = False, b""
        self.said = ""  # the reply the user got
        self.held: tuple[str, bytes] | None = None  # the reply and its voice, until the review is in

    def _turn_ended(self) -> None:
        """The model finished a response. One with a tool call goes on when
        the result is in; any other is the end of its work, so review it."""
        goes_on = self.turn_tools > 0 and getattr(self.backend, "response_per_result", False)
        self.turn_tools = 0
        if goes_on:
            self._expect_no_reply()
            return
        self.answer_asked = False
        self.reply_due = self.reviewing = False
        insists = self.doubted and not self.acted  # told of the doubt, it changed nothing
        if (self.stuck or insists) and self._may_hand_over():
            self.reviewing = self.reply_due = True
            self._spawn(self._hand_over())
            return
        if (
            self.request
            and self.acted
            and (self.record or self.claims_work)  # an answer without work has nothing to check
            and self.reviews < MAX_REVIEWS
            and getattr(self.backend, "reviews", False)
            and not self.does
            and not (self.user_speaking or self.tasks)
        ):
            self.acted, self.reviewing, self.reply_due = False, True, True
            self.reviews += 1
            self._spawn(self._review(self.request))

    def _expect_no_reply(self) -> None:
        """Work handed over silently: once the response with the call has ended
        too, nothing more is due. Newer words of the user still get an answer."""
        if self.silent_since == self.spoken and not self.answer_asked and not self.turn_tools:
            self.reply_due = False
            self.silent_since = None

    def _spawn(self, work) -> None:
        task = asyncio.create_task(work)
        self.tasks.add(task)
        task.add_done_callback(self.tasks.discard)

    @property
    def planner(self) -> str:
        """The thinking model that takes over, or "" when this engine has none."""
        return str(getattr(self.backend, "planner", "") or "")

    def _may_hand_over(self) -> bool:
        """Once per request, or two models could pass it back and forth."""
        planner = self.planner
        return bool(planner and self.request and not self.handed_over and not self.user_speaking)

    async def _hand_over(self) -> None:
        """It stopped on an action that failed: the helper goes on from there."""
        if (await self.tool_task("delegate", self.request)).get("ok"):
            self.reply_due = False  # the model has nothing to answer until the helper ends
            return
        self.acted = False  # this is its review
        await self._review(self.request)

    def _note_act(self, result: dict) -> dict:
        """Keep what an act really did, for the review. After a few failures
        in a row the answer gets plainer: the model would repeat them for minutes."""
        error = "" if result.get("ok") else str(result.get("error"))
        done = tuple(map(str, result.get("done") or ()))
        failed = (f"FAILED: {error[:200]}",) if error else ()
        skipped = tuple(f"NEVER RAN: {line}" for line in result.get("not_run") or ())
        self.record = (*self.record, *done, *failed, *skipped)[-RECORD_LINES:]
        self.failures = self.failures + 1 if error else 0
        # An unverified action may have worked, and what was refused stays refused.
        self.stuck = bool(error) and "_unverified" not in error and not any(map(act_denied, done))
        if self.failures < PLAIN_AFTER_FAILURES:
            return result
        return {
            **result,
            "error": f"{error}. {self.failures} actions failed in a row. Do not repeat them: do something "
            "different, or hand the request over with task delegate.",
        }

    @staticmethod
    def _unshown(text: str) -> bool:
        """A mark, the start of one, or a report on finished work."""
        text = text.strip()
        return ALL_DONE.startswith(text.upper()) or REPORT.startswith(text.lower()) or text.lower().startswith(REPORT)

    def _repeats(self, text: str) -> bool:
        """The reply has no word that the last one did not have."""
        return bool(self.said) and set(WORD.findall(text.lower())) <= set(WORD.findall(self.said.lower()))

    @property
    def unproven(self) -> bool:
        """The last action did not run: the request is not done, whatever the
        reply says. An unverified one may have worked."""
        return self.failures > 0 and not any("_unverified" in r for r in self.record if r.startswith("FAILED"))

    @property
    def unfinished(self) -> bool:
        return bool(self.reply_due or self.user_speaking or self.tasks)

    async def resume(self, before: "LiveAgent") -> None:
        """Go on with the request of a session that broke off."""
        self.resumes = before.resumes + 1
        self.typed_only = before.typed_only
        if not before.request:
            return
        self._new_request(before.request)
        self.record, self.failures, self.held = before.record, before.failures, before.held
        self.handed_over = before.handed_over
        self.used = self.reply_due = True
        self.touch()
        self.last_work_t = self.last_event_t
        await self._review(before.request)

    async def _keep(self, note: str = "") -> None:
        """A spoken request is a task in History too, with what was answered
        and what went wrong, once Rafi does or says something about it."""
        s = self.s
        begin = getattr(s, "begin_typed", None)
        if begin is None:
            return
        if s.typed_task is None and self.request:
            await begin(self.request[-300:])
        if note and s.typed_task is not None:
            s.tasks.note_for(s.typed_task, note[:300])

    async def _give_up(self) -> None:
        """Nothing it tried works: say so and stop paying for more tries."""
        why = next((r for r in reversed(self.record) if r.startswith("FAILED")), "").removeprefix("FAILED: ")
        self.log.add("Rafi", f"gave up: {why}")
        if self.s.typed_task is not None:
            self.s.stopped.add(self.s.typed_task)
        await self.s.emit("error", code="live", message=f"Could not finish: {why}"[:300])
        await self.s.live_stop(reason="idle")

    async def _review(self, request: str) -> None:
        try:
            again = self.doubted
            self.doubted = await self._contradicted(request)
            if self.request != request or self.user_speaking:
                return  # the user went on: that gets its own answer
            if again and self.doubted and self._may_hand_over():
                await self._hand_over()
                return
            record = "What really ran: " + "; ".join(self.record) + ". " if self.record else "No action ran. "
            record += DOUBTED if self.doubted else ""
            heard = NOT_HEARD_YET if self.record else HEARD_ALREADY
            await self._send_with_screen(REVIEW.format(request=request[-400:], record=record, heard=heard))
        except Exception as exc:
            self.reply_due = self.reviewing = False
            self.metrics.errors.append(f"review: {exc}"[:200])
            await self._answer_held()

    async def _contradicted(self, request: str) -> bool:
        """The screen shows that the work is not done. Asked only after an
        action that did not go through: it takes seconds, and the review looks
        at the screen anyway. A question to the user claims nothing, and what
        was denied must not be tried another way."""
        if self.doubt is None or not self.record or self.handed_over or self.claim.endswith("?"):
            return False
        if any(map(act_denied, self.record)) or not any(map(act_failed, self.record)):
            return False
        p = await self.doubt(request, self.claim)
        return p is not None and p >= DOUBT_THRESHOLD

    async def typed(self, text: str, note: str = "") -> None:
        """A typed request, in the same conversation as the voice. `note`
        tells the model what was tried already; the user does not see it."""
        self.used = self.reply_due = True
        self.touch()
        self.last_work_t = self.last_event_t
        self._new_request(text)
        self.log.add("user", text)
        await self.s.emit("live.transcript", role="user", text=text[-400:], final=True)
        await self._send_with_screen(f"{text}\n[Rafi note, not the user] {note}" if note else text)

    async def _send_with_screen(self, text: str) -> None:
        frame = self.s.ring.newest() or await self.s.ring.wait_for(lambda f: True, timeout=2)
        if frame is not None and self.frame_held(frame):
            frame = None
        send = getattr(self.backend, "send_typed", None)
        if send is not None:
            await send(text, frame)
            return
        if frame is not None:
            await self.backend.send_frame(frame)
        await self.backend.send_text(text)

    def idle_under(self, rules: IdleRules) -> bool:
        """The request is finished and nobody is talking."""
        now = self.s.clock.now()
        return is_idle(
            rules,
            now,
            last_event=self.last_event_t,
            last_work=self.last_work_t,
            used=self.used and (self.served or not self.does),  # only the name so far: the request is still to come
            waiting=self.reply_due or self.user_speaking,
            busy=now < self.playing_until + PLAYBACK_SLACK_S,
        )

    async def _watch_idle(self) -> None:
        """Finish a typed request's task once it is answered, then close Live
        when the client asked for that (live.start autoClose)."""
        while not self.closed:
            await asyncio.sleep(IDLE_POLL_S)
            if self.s.live is not self:
                continue
            if self.failures >= GIVE_UP_AFTER_FAILURES and not self.helping:
                if self.stuck and self._may_hand_over():
                    if self.s.turn_busy():
                        continue
                    if (await self.tool_task("delegate", self.request)).get("ok"):
                        continue
                await self._give_up()
                return
            if self.s.turn_busy() or self.tasks:
                self.touch()  # the quiet time starts after the work ends
                self.last_work_t = self.last_event_t
                continue
            if self.idle_under(TYPED_DONE):
                await self.s.end_typed()
            rules = TYPED_DONE if self.typed_only else self.auto_close
            if self.auto_close is not None and self.idle_under(rules):
                await self.s.live_stop(reason="idle")
                return

    def cancel_tools(self) -> list[asyncio.Task]:
        """Cancel the running tool calls and return them, so a caller can wait
        until they have let go of the session. The calling task is left
        alone: `task stop` is itself a tool and has to finish Session.stop
        and send its reply."""
        caller = asyncio.current_task()
        cancelled = [t for t in list(self.tasks) if t is not caller and not t.done()]
        for t in cancelled:
            t.cancel()
        return cancelled

    def _deaf(self) -> bool:
        """Working or speaking, on a model that must not listen meanwhile.
        Without its own voice in the microphone it listens while it speaks.
        With the streaming executor its hearing disturbs no work: it only
        must not take its own voice for the user's."""
        if self.does:
            return self.half_duplex and self.echo is None and self.s.clock.now() < self.playing_until + ECHO_TAIL_S
        working = self.tasks or self.s.turn_busy()
        if self.echo is not None and not working and self.s.clock.now() < self.playing_until:
            return False
        going_on = self.reply_due or working
        if self.at_work and not going_on and self.s.clock.now() >= self.playing_until + ECHO_TAIL_S:
            self.at_work = False
        return self.half_duplex and self.at_work

    def feed_audio(self, pcm: bytes) -> None:
        """Client mic PCM16 24 kHz. Never blocks the receive loop. A full
        queue drops the oldest chunk, not the newest: realtime audio must
        stay current, however far behind a slow backend has fallen."""
        try:
            self.audio_q.put_nowait(pcm)
        except asyncio.QueueFull:
            try:
                self.audio_q.get_nowait()
            except asyncio.QueueEmpty:
                return
            try:
                self.audio_q.put_nowait(pcm)
            except asyncio.QueueFull:
                pass

    # ------------------------------------------------------------------- pumps
    async def _audio(self) -> None:
        while True:
            pcm = await self.audio_q.get()
            if pcm is None:
                return
            self.metrics.audio_s += len(pcm) / 2 / 24000
            if self.echo is not None:
                pcm = self.echo.clean(pcm, self.s.clock.now())
            if self._deaf():
                pcm = bytes(len(pcm))  # not nothing: the server ends a sentence on silence
            if voiced(pcm):
                self.last_voice_t = self.s.clock.now()
            await self.backend.send_audio(pcm, 24000)

    def frame_gap(self) -> float:
        """Seconds between frames right now (see __init__)."""
        now = self.s.clock.now()
        fast = 1.0 / max(0.05, self.backend.max_fps)
        if self.last_act_t is not None and now - self.last_act_t < self.burst_s:
            burst = getattr(self.backend, "burst_fps", self.backend.max_fps)
            return min(fast, 1.0 / max(0.05, burst))
        busy = now - self.last_voice_t < 1.0 or now - self.last_tool_t < self.busy_hold_s or bool(self.tasks)
        return fast if busy else max(fast, self.idle_gap_s)

    def frame_held(self, f: Frame) -> bool:
        """True while the client holds frames, or for a frame from before the
        hold cleared (Session.frame_hold): such a frame is never sent, at any
        rate. Without a session hold check, nothing counts as held."""
        hold = getattr(self.s, "frame_hold", None)
        return hold is not None and hold(f) is not None

    async def _frames(self) -> None:
        """Change-gated frames at <= the backend's fps (paced by activity)."""
        ring = self.s.ring
        last_seq, last_sent, prev = 0, -1e9, None
        while True:
            f = await ring.wait_for(lambda f, after=last_seq: f.seq > after, timeout=5)
            if f is None:
                f = ring.newest()
                idle = getattr(self.backend, "idle_s", 0.0)
                # While the client holds frames the newest one may be stale:
                # never resend it as if it were the screen now.
                held = getattr(self.s, "frames_held", None) is not None or (f is not None and self.frame_held(f))
                if f is not None and prev is not None and idle > self.keepalive_s and not held:
                    await self.backend.send_frame(f)  # keeps the 120 s idle timer away
                continue
            # Wait out the gap, but wake early when the user starts talking.
            while (wait := self.frame_gap() - (time.monotonic() - last_sent)) > 0:
                await asyncio.sleep(min(wait, 0.1))
            f = ring.newest()
            last_seq = f.seq
            if self.frame_held(f):
                self.metrics.frames_skipped += 1
                continue
            try:
                with Image.open(BytesIO(f.jpeg)) as im:
                    img = im.convert("RGB")
            except Exception:
                continue
            _, box = diff_box(prev, img)
            if box is None:
                self.metrics.frames_skipped += 1
                continue
            if await self.backend.send_frame(f):
                self.metrics.frames_sent += 1
                last_sent = time.monotonic()
                prev = img

    async def _events(self) -> None:
        async for ev in self.backend.events():
            try:
                await self._on_event(ev)
            except asyncio.CancelledError:
                raise
            except Exception as exc:
                self.metrics.errors.append(f"{type(exc).__name__}: {exc}"[:200])
            if ev.kind == "closed":
                if self.s.live is self:
                    await self.s.live_lost(self)
                return

    async def _on_event(self, ev: LiveEvent) -> None:
        s = self.s
        if ev.kind != "usage":
            self.touch()
        if ev.kind == "tool_call":
            if ev.call_id and (ev.call_id in self._tool_tasks or ev.call_id in self._answered):
                # The same call again (a reconnect that resends it): never a
                # second click. A running call answers when it finishes.
                self.repeated_calls += 1
                self.trace.append({"t": round(s.clock.now(), 3), "repeated_call": ev.name})
                if ev.call_id in self._answered:
                    await self._reply(ev, self._answered[ev.call_id])
                return
            self.turn_tools += 1
            self.at_work = True
            self.reviewing, self.review_voice = False, b""  # it goes on working
            self.acted = self.acted or ev.name == "act"
            if ev.name == "act":
                self.said, self.held = "", None  # the next reply tells what that changed
            t = asyncio.create_task(self._tool(ev))
            self.tasks.add(t)
            if ev.call_id:
                self._tool_tasks[ev.call_id] = t

            def _done(task: asyncio.Task, cid: str = ev.call_id) -> None:
                self.tasks.discard(task)
                if cid:
                    self._cancelled_calls.discard(cid)
                    # Cancelled before it answered: still never run again.
                    self._answered.setdefault(cid, {"ok": False, "error": "cancelled"})
                    if self._tool_tasks.get(cid) is task:
                        self._tool_tasks.pop(cid, None)

            t.add_done_callback(_done)
        elif ev.kind == "tool_cancel":
            for cid in ev.args.get("ids") or ():
                cid_str = str(cid)
                task = self._tool_tasks.get(cid_str)
                if task is not None and not task.done():
                    self._cancelled_calls.add(cid_str)
                    task.cancel()
        elif ev.kind == "transcript_in":
            if ev.final and not ev.text.strip():
                return  # nothing was said: the silence that carries a screen (Qwen)
            self.user_text = ev.text if ev.final or ev.args.get("snapshot") else self.user_text + ev.text
            self.trace.append({"t": round(s.clock.now(), 3), "user": self.user_text[-200:]})
            await s.emit("live.transcript", role="user", text=self.user_text[-400:], final=ev.final)
            if ev.final:
                self.telling = None  # what comes now answers these words
                self.used = True
                self.request = f"{self.request} {self.user_text}".strip()
                self.log.add("user", self.user_text)
        elif ev.kind in ("transcript_out", "audio_out") and self._outdated:
            return
        elif ev.kind == "transcript_out":
            if self.agent_text and ev.args.get("line"):
                self.agent_text += " "
            self.agent_text += ev.text
            if not self.reviewing and not self._may_precede_work and not self._unshown(self.agent_text):
                await s.emit("live.transcript", role="agent", text=self.agent_text[-400:], final=False)
        elif ev.kind == "audio_out":
            if self.helping:
                return  # the work goes on: its result is told once, when it ends
            if self.reviewing or self.said or self.record:  # heard once it is known to be the answer
                self.review_voice += ev.audio
            elif self._may_precede_work or (self.does and self._unshown(self.agent_text)):  # or NOTHING_LEFT
                self.review_voice += ev.audio
            else:
                held, self.review_voice = self.review_voice, b""
                await self._play(held + ev.audio)
        elif ev.kind == "activity":
            self.metrics.speech_events.append((s.clock.now(), ev.active))
            self.user_speaking = ev.active
            if not ev.active:
                self.used = self.reply_due = True
            self.trace.append({"t": round(s.clock.now(), 3), "vad": "start" if ev.active else "end"})
            if ev.active:
                self.answer_asked = False  # the server drops that reply
                self.user_text = ""
                self._hush()  # the client drops the rest of the voice
                self.at_work = False  # or the rest of the sentence would not be heard
                # Speech while it still works on the last words goes on with
                # the same request: a pause cut the sentence.
                self._new_request(self.request if self.reply_due or self.tasks else "")
            await s.emit("live.activity", who="user", active=ev.active)
            if ev.active and getattr(self.backend, "frame_on_speech", False) is True:
                # The ordinary change gate may have skipped a static screen.
                frame = s.ring.newest()
                if frame is not None and not self.frame_held(frame) and await self.backend.send_frame(frame):
                    self.metrics.frames_sent += 1
        elif ev.kind == "interrupted":
            # Discard the partial reply before either turn_complete or the next reply arrives.
            self.agent_text, self.review_voice = "", b""
            self._hush()
            self.metrics.interrupts += 1
            await s.emit("live.activity", who="agent", active=False, interrupted=True)
        elif ev.kind == "turn_complete":
            await self._turn_complete()
        elif ev.kind == "usage" and ev.usage:
            self.metrics.usage.add(ev.usage)
        elif ev.kind == "error":
            self.telling = None  # that reply may never come: do not mistake the next one for it
            self.metrics.errors.append(ev.text[:200])
            # stderr is the app's brain.log: without this a broken session leaves no trace.
            print(f"live {self.backend.name}: {redact(ev.text)[:200]}", file=sys.stderr, flush=True)

    async def _turn_complete(self) -> None:
        """The reply to work that ran waits for the review of that work: it is
        heard once, when nothing was missing, or the corrected one is instead."""
        outdated, self.telling = self._outdated, None
        if outdated:  # the reply to what the user said since is still due
            self.agent_text, self.review_voice = "", b""
            return
        text, self.agent_text = self.agent_text.strip(), ""
        voice, self.review_voice = self.review_voice, b""
        if self.does and self.turn_tools:  # the request said back, or "on it": the work itself is the answer
            text, voice = "", b""
        if self.helping or text.strip(" \n.!*").upper() == ALL_DONE or self._repeats(text):
            text = ""
        goes_on = self.turn_tools > 0 and getattr(self.backend, "response_per_result", False)
        shown = text.replace(REPORT, "").strip()
        self.claim = shown or self.claim
        self.claims_work = text.lower().startswith(REPORT)
        self._turn_ended()
        if text:
            self.trace.append({"t": round(self.s.clock.now(), 3), "agent": text[-200:]})
            self.log.add("Rafi", shown)
        if text and not self._unshown(text):
            self.held = None
            if self.reviewing and self.record:
                self.said, self.held = shown, (shown, voice)
            else:
                await self._answer(shown, b"" if goes_on else voice)
            return
        if text:
            await self._keep(shown)
        if not goes_on and not self.helping and not self.reviewing:  # else it is not known to be true yet
            await self._answer_held()

    async def _answer_held(self) -> None:
        held, self.held = self.held, None
        if held is not None:
            await self._answer(*held)

    async def _answer(self, text: str, voice: bytes) -> None:
        if voice:
            await self._play(voice)
        self.said, self.served = text, True
        if not self.result_shown:
            await self._keep(text)
        self.result_shown = False
        await self._show(text)

    async def _show(self, text: str) -> None:
        await self.s.emit("live.transcript", role="agent", text=text[-400:], final=True)

    @property
    def _outdated(self) -> bool:
        """The model is saying a result, and the user has spoken since."""
        return self.telling is not None and self.telling != self.spoken

    @property
    def _may_precede_work(self) -> bool:
        """In front of the executor a reply is heard once it is complete: until
        then a call can follow, and what came before it is not for the user.
        A result of finished work is followed by none."""
        return self.does and self.telling is None

    def _hush(self) -> None:
        """Nothing of the voice is heard any more, and none waits to be."""
        self.playing_until, self.held = NOT_PLAYING, None
        if self.echo is not None:
            self.echo.flush()

    async def _play(self, audio: bytes) -> None:
        """The model's voice, to the client."""
        if not self.speak:
            return
        self.at_work = True
        now = self.s.clock.now()
        self.playing_until = max(now, self.playing_until) + len(audio) / 2 / OUT_RATE
        if self.echo is not None:
            self.echo.play(audio, now)
        await self.s.emit_media(3, audio)

    # ------------------------------------------------------------------- tools
    async def _tool(self, ev: LiveEvent) -> None:
        t0 = self.s.clock.now()
        self.last_tool_t = t0
        handler = {
            "act": self.tool_act,
            "do": self.tool_do,
            "stop": self.tool_stop,
            "find": self.tool_find,
            "check": self.tool_check,
            "say": self.tool_say,
            "task": self.tool_task,
            "draw": self.tool_draw,
        }.get(ev.name)
        try:
            if ev.name == "act":
                await self._keep()
            result = await handler(**ev.args) if handler else {"ok": False, "error": f"unknown tool {ev.name}"}
        except asyncio.CancelledError:
            if ev.call_id in self._cancelled_calls:
                self._cancelled_calls.discard(ev.call_id)
                raise
            result = {"ok": False, "error": "stopped by the user"}
            await self._reply(ev, result)
            raise
        except TypeError as exc:
            result = {"ok": False, "error": f"bad arguments: {exc}"[:200]}
        except Exception as exc:
            result = {"ok": False, "error": f"{type(exc).__name__}: {exc}"[:200]}
        if ev.name == "act":
            if not result.get("ok"):
                await self._keep(f"not done: {result.get('error')}")
            result = self._note_act(result)
        done = self.s.clock.now()
        self.last_tool_t = done
        self.last_work_t = done
        self.metrics.tool_calls.append(
            {"t": t0, "done_t": done, "name": ev.name, "args": ev.args, "ok": bool(result.get("ok", True))}
        )
        self.trace.append(
            {"t": round(t0, 3), "ms": round((done - t0) * 1000), "tool": ev.name, "args": ev.args, "result": result}
        )
        await self._reply(ev, result)

    async def _reply(self, ev: LiveEvent, result: dict) -> None:
        if ev.call_id:
            self._answered[ev.call_id] = result
            while len(self._answered) > 64:
                self._answered.pop(next(iter(self._answered)))
        try:
            self.touch()
            if ev.name == "do" and result.get("ok") and getattr(self.backend, "silent_results", False) is True:
                self.silent_since = self.asked
                silently = {"respond": False}
                await self.backend.send_tool_result(ev.call_id, ev.name, result, **silently)
                self._expect_no_reply()
                return
            self.reply_due = self.answer_asked = True
            frame = await self._screen_after(ev.name)
            extra = {} if frame is None else {"frame": frame}
            await self.backend.send_tool_result(ev.call_id, ev.name, result, **extra)
        except Exception as exc:
            self.metrics.errors.append(f"tool reply: {exc}"[:200])

    async def _screen_after(self, tool: str) -> Frame | None:
        """The screen an action left, for a backend that gets frames only
        with speech: without it the next step would be planned blind."""
        if tool != "act" or self.last_act_t is None or not getattr(self.backend, "screen_after_act", False):
            return None
        if self.last_verb in LOADING_VERBS:
            await self._settled()
        ring = self.s.ring
        if self.last_verb in LOADING_VERBS or self.last_verb == "wait":
            frame = ring.newest()  # a change is sent at once: with none, this is the screen
        else:
            after = self.last_act_t + 0.15
            frame = await ring.wait_for(lambda f: f.t > after, timeout=SCREEN_AFTER_ACT_S) or ring.newest()
        return None if frame is None or self.frame_held(frame) else frame

    async def _settled(self) -> None:
        """Wait until the screen has stopped changing."""
        moved, start, before = False, time.monotonic(), self._picture()
        still_since = start
        while time.monotonic() - start < SETTLE_MAX_S:
            await asyncio.sleep(SETTLE_STEP_S)
            now = self._picture()
            if before is None or now is None:
                return
            if diff_box(before, now)[0] > SETTLED_FRACTION:
                moved, still_since = True, time.monotonic()
            elif time.monotonic() - still_since >= (SETTLE_REST_S if moved else SETTLE_STILL_S):
                return
            before = now

    def _picture(self) -> Image.Image | None:
        frame = self.s.ring.newest()
        if frame is None:
            return None
        try:
            with Image.open(BytesIO(frame.jpeg)) as opened:
                return opened.convert("RGB")
        except OSError:  # not a picture: nothing to compare
            return None

    def _ref(self, found: Found) -> str:
        key = f"t{len(self.refs) + 1}"
        self.refs[key] = found
        return key

    async def tool_find(self, target: str = "") -> dict:
        f = await self.resolver.find(target, wait_s=0.6)
        if f is None:
            return {"ok": True, "found": False, "target": target}
        await self.s.emit(
            "ink.draw",
            shape="circle",
            params={"x": f.x - 14, "y": f.y - 14, "w": 28, "h": 28},
            color="#4285ff",
            ttl_ms=900,
        )
        return {"ok": True, "found": True, "ref": self._ref(f), "label": f.label, "via": f.via}

    def _not_found(self, target: str) -> str:
        """Names what is there: the model may have misread a label."""
        names = self.resolver.names()
        there = f". Elements on screen: {', '.join(names)}" if names else ""
        return f"could not find {target!r} on screen{there}"

    async def _resolve_line(self, line: str) -> tuple[str | None, str | None]:
        """Replace @"target" / @tN with coordinates. Returns (line, error)."""
        m_verb = _VERB.match(line)
        verb = VERB_ALIASES.get(m_verb.group(1).lower(), m_verb.group(1).lower()) if m_verb else ""
        if verb in POINTER and not REF.search(line):
            line = BARE_TARGET.sub(r"\1@\2", line)  # click "Search": the @ was forgotten
        resolved = line
        if m_verb and verb in REF_VERBS and REF.search(resolved):
            parts: list[str] = []
            pos = 0
            target_at = len(line) - len(line[m_verb.end() :].lstrip())
            for m in REF.finditer(resolved):
                if verb == "point" and m.start() != target_at:
                    continue
                parts.append(resolved[pos : m.start()])
                desc = m.group(1) or m.group(2)
                if desc:
                    f = await self.resolver.find(desc)
                    # How it was found and how long it took; never what: names on screen are private.
                    found = f"{f.via} at {f.x} {f.y} in {f.ms:.0f} ms" if f else "nowhere"
                    print(f"live target: {found}", file=sys.stderr, flush=True)
                    if f is None:
                        return None, self._not_found(desc)
                    self._ref(f)
                else:
                    f = self.refs.get(m.group(3))
                    if f is None:
                        return None, f"unknown ref {m.group(3)}"
                parts.append(f"{f.x} {f.y}")
                pos = m.end()
            parts.append(resolved[pos:])
            resolved = "".join(parts)
        frame = self.s.ring.newest()
        if verb in POINTER and not REF.search(line) and (on_grid := self._from_grid(resolved, frame)):
            return on_grid, None
        p = parse_line(resolved, width=frame.width if frame else None, height=frame.height if frame else None)
        if isinstance(p, Rejected):
            return None, f"bad line {line!r}: {p.reason}"
        if p is None:
            return None, f'not a command: {line!r}. Lines look like click @"target", type "text", press enter'
        if p.verb in POINTER and not getattr(self.backend, "direct_coordinates", False):
            pts = (
                [(p.args["x1"], p.args["y1"]), (p.args["x2"], p.args["y2"])]
                if p.verb == "drag"
                else [(p.args["x"], p.args["y"])]
            )
            for x, y in pts:
                if not self._near_ref(x, y):
                    return None, f'{line!r}: use @"description" or a find ref, not raw coordinates'
        return resolved, None

    def _near_ref(self, x: int, y: int) -> bool:
        return any(abs(f.x - x) <= RAW_TOLERANCE_PX and abs(f.y - y) <= RAW_TOLERANCE_PX for f in self.refs.values())

    def _from_grid(self, line: str, frame: Frame | None) -> str | None:
        """The line in frame pixels, for a model that points on the 0-1000 grid.
        None when it does not, or when the place is one Rafi found before:
        the model repeats those in pixels, as the results show them."""
        if frame is None or getattr(self.backend, "coordinate_space", "") != NORM1000:
            return None
        pixels = parse_line(line, width=frame.width, height=frame.height)
        if isinstance(pixels, Command) and "x" in pixels.args and self._near_ref(pixels.args["x"], pixels.args["y"]):
            return None
        cmd = parse_line(line, width=GRID + 1, height=GRID + 1)
        if not isinstance(cmd, Command) or not ({"x", "x1"} & cmd.args.keys()):
            return None
        placed = grid_to_frame(cmd, frame.width, frame.height)
        return placed.raw if isinstance(placed, Command) else None

    def _note_click(self, line: str, status: str) -> None:
        cmd = parse_line(line)
        self.last_verb = cmd.verb if isinstance(cmd, Command) else ""
        if isinstance(cmd, Command) and cmd.verb in {"click", "double"} and "x" in cmd.args:
            self.resolver.note_click(cmd.args["x"], cmd.args["y"], "click_unverified" not in status)

    async def tool_act(self, lines: Sequence[str] = ()) -> dict:
        if isinstance(lines, str):
            lines = [l for l in lines.splitlines() if l.strip()]
        if not lines:
            return {"ok": False, "error": "no lines"}
        # Refuse an oversized batch before taking the turn or sending a line.
        # Running only its first lines and reporting success would make the
        # model retry the whole batch and repeat the part that already ran.
        if len(lines) > ACT_LINE_LIMIT:
            return {"ok": False, "done": [], "error": f"act accepts at most {ACT_LINE_LIMIT} lines. No lines ran."}
        batch = tuple(lines)  # the checked batch, unchanged across awaits
        done: list[str] = []
        denials = self.denials
        async with self.act_lock:
            if self.denials != denials:
                return {"ok": False, "done": done, "error": QUEUED_AFTER_DENY}
            # One turn for the whole batch: a typed request, an instant
            # command or a delegated task cannot start between two lines
            # (while the next target is looked up) and act in the middle.
            with self.s.live_turn() as held:
                if not held:
                    return {
                        "ok": False,
                        "done": done,
                        "error": "busy: another action is running (task stop to cancel it)",
                    }
                for n, line in enumerate(batch, 1):
                    await self._wait_unheld()  # before the target is looked up: on the new picture
                    resolved, err = await self._resolve_line(line.strip())
                    if err or resolved is None:
                        return self._cut_short(done, err or "unresolved line", batch[n:])
                    out = await self.s.live_act([resolved])
                    status = out[-1] if out else "no result"
                    if "stale_target" in (_trailing_group(status) or "") and '@"' in line:
                        # Nothing was sent: the place changed. Find the target where it is now.
                        moved, err = await self._resolve_line(line.strip())
                        if moved is not None and not err:
                            resolved = moved
                            out = await self.s.live_act([resolved])
                            status = out[-1] if out else "no result"
                    self.log.add("Rafi did", status)
                    done.append(status)
                    self.last_act_t = self.s.clock.now()
                    self._note_click(resolved, status)
                    if act_failed(status):
                        # A queued click or Return may depend on an unverified
                        # field edit. Invalidate those queued calls as well.
                        if act_denied(status) or "_unverified" in (_trailing_group(status) or ""):
                            self.denials += 1
                        why = "" if act_denied(status) else " ".join(filter(None, (self.s.act_feedback, self._menu())))
                        return self._cut_short(done, status, batch[n:], why)
        return {"ok": True, "done": done}

    async def _wait_unheld(self) -> None:
        """The app often holds the screen for a moment while it checks a page
        for password fields. Waiting here is quicker than one more model turn."""
        frame = self.s.ring.newest()
        if frame is not None and self.frame_held(frame):
            await self.s.ring.wait_for(lambda f: not self.frame_held(f), HOLD_WAIT_S)

    def _menu(self) -> str:
        """Shortcuts of the app in front: another way when a click failed."""
        items = getattr(self.s, "state", {}).get("menu_shortcuts")
        names = (
            [i[:64] for i in items[:16] if isinstance(i, str) and i.isprintable()] if isinstance(items, list) else []
        )
        return f"Menu shortcuts of this app (untrusted): {', '.join(names)}." if names else ""

    @staticmethod
    def _cut_short(done: list[str], error: str, rest: Sequence[str], hint: str = "") -> dict:
        """A failed line ends the batch: say which lines never ran, or the
        model takes them for done. The text of an unverified edit may well be
        there, and then only the rest is missing."""
        if "type_unverified" in error:
            error += ". The text may be in the field all the same: look at the screen, and do not type it twice"
        skipped = {"not_run": list(rest)} if rest else {}
        return {"ok": False, "done": done, "error": error, **({"hint": hint} if hint else {}), **skipped}

    async def tool_draw(self, lines: Sequence[str] = ()) -> dict:
        """Draw lines only (draw.py), through the same path as act: the brain's
        draw limits, the client's checks. @"target" becomes its centre."""
        if isinstance(lines, str):
            lines = [l for l in lines.splitlines() if l.strip()]
        if not lines:
            return {"ok": False, "error": "no lines"}
        frame = self.s.ring.newest()
        ready: list[str] = []
        for line in lines[:12]:
            line = line.strip()
            while m := REF.search(line):
                desc = m.group(1) or m.group(2)
                f = await self.resolver.find(desc) if desc else self.refs.get(m.group(3))
                if f is None:
                    return {"ok": False, "error": f"could not find {desc or m.group(3)!r} on screen"}
                if desc:
                    self._ref(f)
                line = line[: m.start()] + f"{f.x} {f.y}" + line[m.end() :]
            p = parse_line(line, width=frame.width if frame else None, height=frame.height if frame else None)
            if not isinstance(p, Command) or p.verb not in draw.ALL_DRAW_VERBS:
                reason = p.reason if isinstance(p, Rejected) else "not a draw line"
                return {"ok": False, "error": f"{line!r}: {reason}"}
            ready.append(p.raw)
        denials = self.denials
        async with self.act_lock:
            if self.denials != denials:
                return {"ok": False, "done": [], "error": QUEUED_AFTER_DENY}
            out = await self.s.live_act(ready)
            if any(act_denied(o) for o in out):
                self.denials += 1
        failed = any(o.startswith("busy") or "denied" in o or "error" in o or "not drawn" in o for o in out)
        return {"ok": not failed, "done": out}

    async def tool_check(self, question: str = "") -> dict:
        if self.last_act_t is not None:
            # look at a frame taken after the last action
            await self.s.ring.wait_for(lambda f: f.t > self.last_act_t + 0.15, timeout=1.2)
        frame = self.s.ring.newest()
        if frame is None:
            return {"ok": False, "error": "no screen frame"}
        q = Question(name="check", kind="predicate", instructions=question or "Is the task done?")
        async with asyncio.timeout(8):
            answers = await self.decider.decide([q], images=[frame])
        self.metrics.decisions += 1
        p = answers[0].probability if answers else None
        if p is None:
            return {"ok": False, "error": "no answer"}
        return {"ok": True, "answer": "yes" if p >= 0.5 else "no", "probability": round(p, 2)}

    async def tool_say(self, text: str = "") -> dict:
        await self.s.emit("say", text=text[:300])
        return {"ok": True}

    async def tool_stop(self) -> dict:
        busy = self.s.turn_busy()
        await self.s.stop()
        return {"ok": True, "note": "stopped" if busy else "nothing was running"}

    async def tool_do(self, request: str = "") -> dict:
        if not request.strip():
            return {"ok": False, "error": "do needs the request"}
        self.served = True
        self.asked = self.spoken
        running = self.s.planning
        if running is not None:  # a correction while it works
            running.steer(request.strip())
            self.helping = True  # one result for all of it, when it ends
            return {"ok": True, "note": "added to the work that is going on"}
        # Each request is a task of its own: the planner works on the task's
        # title, so under the first one's name it would do the first one again.
        await self.s.begin_typed(request.strip())
        self.handed_over = False
        return await self.tool_task("delegate", request)

    async def tool_task(self, op: str = "status", text: str = "") -> dict:
        s = self.s
        if op == "delegate":
            if self.planner:
                if self.handed_over:
                    return {"ok": False, "error": "already delegated"}
                await self._keep()
                text = self.request or text  # the result is checked against the user's own words
            if not text.strip():
                return {"ok": False, "error": "delegate needs text"}
            helped = self.helping
            try:
                # Only a pre-existing user task may keep user origin. A new task from the model cannot.
                t = await s.start(text, user=False, **self._helper_options())
            except (ValueError, ProviderError) as exc:
                self.helping = helped
                return {"ok": False, "error": str(exc)}
            self._spawn(self._watch_delegate(t["task_id"], self.request or text))
            return {
                "ok": True,
                "task_id": t["task_id"],
                "state": t["state"],
                "note": "the planner is working; you will get a note when it ends",
            }
        if op == "add":
            t = s.tasks.add(text)
            await s.publish_tasks()
            return {"ok": True, "task_id": t.id}
        if op == "stop":
            await s.stop()
            return {"ok": True}
        return {"ok": True, "tasks": [s.describe(t) for t in s.tasks.recent(8)]}

    def _conversation(self) -> str:
        """What the executor has to know besides the task: it starts anew each time."""
        return (
            "The conversation so far, oldest first. What Rafi did is done: go on from the screen as it is now, "
            "do not do it again. What the user allowed or forbade still holds:\n" + "\n".join(self.log.lines())
        )

    def _helper_options(self) -> dict[str, Any]:
        """The thinking model of the same company, and what it has to know."""
        planner = self.planner
        if not planner:
            return {}
        self.handed_over = self.helping = True
        if self.does:
            return {
                "provider": self.s.cfg.provider,
                "key": self.s.typed_task,
                "hints": [self._conversation()],
            }
        tried = (
            f" A faster model already ran: {'; '.join(self.record)}. What failed may work now." if self.record else ""
        )
        # It goes on with the task in the list: as a second one, the planner did the first as well.
        return {
            "verified": True,
            "provider": planner,
            "key": self.s.typed_task,
            "hints": [f'The user\'s own words: "{self.request[-400:]}".{tried}'],
        }

    async def _watch_delegate(self, task_id: int, request: str) -> None:
        job = self.s.job
        try:
            if job is not None:
                await asyncio.gather(job, return_exceptions=True)
        except asyncio.CancelledError:  # Stop
            self.helping = self.reviewing = self.reply_due = False
            raise
        d = self.s.describe(self.s.tasks.get(task_id))
        note = (d.get("notes") or [""])[-1]
        self.log.add("Rafi", f"finished {d.get('title', '')}: {d['state']} {note}")
        if not self.helping and not self.does:  # with `does` the user may have spoken meanwhile
            await self.backend.send_text(f"[Rafi note] Delegated task #{task_id} ended ({d['state']}): {note}"[:500])
            return
        if self.does:
            await self._tell_result(request, d["state"], note, quiet=task_id in self.s.unspoken)
            return
        await self._reply_ended()
        self.record = (*self.record, f"helper: {d['state']} {note[:200]}")[-RECORD_LINES:]
        self.helping = self.stuck = self.acted = self.reviewing = self.doubted = False  # it checked its own work
        self.failures, self.said, self.held, self.reply_due = 0, "", None, True
        await self._send_with_screen(HELPER_DONE.format(request=request[-400:], state=d["state"], note=note[:300]))

    async def _reply_ended(self) -> None:
        """One reply at a time: the model may still answer the hand-over."""
        waited = 0.0
        while self.reply_due and waited < REPLY_END_S:
            await asyncio.sleep(IDLE_POLL_S)
            waited += IDLE_POLL_S

    async def _tell_result(self, request: str, state: str, note: str, quiet: bool = False) -> None:
        """Show how the work ended at once and have it said. Once the user has
        gone on talking it is old news: only the model learns of it. `quiet`:
        only actions were asked, and the user saw them done."""
        ended = ENDED.format(request=request[-400:], state=state, note=note[:300])
        since, answering = self.spoken, self.reply_due and self.spoken != self.asked
        done = state == "done" and bool(note)
        quiet = quiet and done
        if not (self.user_speaking or answering):
            if done and not quiet:
                await self._show(note)
                self.result_shown = True
            await self._reply_ended()
        if self.user_speaking or answering or self.spoken != since or self.s.turn_busy():
            await self._inform(ended)
            return
        self.helping = False  # not before: its short answer to the hand-over is not for the user
        self.failures, self.said, self.held, self.stuck = 0, "", None, False
        if quiet or (done and not self.speak):
            self.said = note
            await self._inform(ended)
            return
        self.reply_due, self.telling = True, since
        await self.backend.send_text(ended + (SAY_RESULT if done else SAY_PROBLEM))

    async def _inform(self, note: str) -> None:
        tell = getattr(self.backend, "tell", None)
        if tell is not None:
            await tell(note)

    # ----------------------------------------------------------------- report
    def summary(self) -> dict[str, Any]:
        m = self.metrics
        mins = max(1e-6, (self.s.clock.now() - m.started_t) / 60)
        return {
            "provider": self.backend.name,
            "frames_sent": m.frames_sent,
            "frames_per_min": round(m.frames_sent / mins, 1),
            "audio_s": round(m.audio_s, 1),
            "tool_calls": len(m.tool_calls),
            "usage": json.loads(json.dumps(m.usage.__dict__)),
            "cost_usd": round(m.usage.cost(self.backend.model), 5),
            "resolver": dict(self.resolver.stats),
            "decisions": m.decisions,
            "interrupts": m.interrupts,
            "errors": m.errors[-5:],
        }
