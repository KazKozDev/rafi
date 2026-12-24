"""Per-run bridge from the streaming planner to an acknowledging client."""

import asyncio
import base64
import math
import os
import uuid
from dataclasses import replace
from contextlib import suppress
from io import BytesIO

from PIL import Image
from . import end_check
from .element_facts import same_target, shows_text
from .freshness import same_geometry, same_place
from .labels import unique_element
from .progress import EDIT_ERRORS, Progress
from .stream import listed_table, described, pixel_lines, submits
from .. import draw
from ..act.quartz import DryRunBackend
from ..act.executor import Executor, ExecResult
from ..brain.loop import STOPPED_BEFORE_SEND, Brain
from ..clock import ActionTiming
from ..commands import (
    COORD_VERBS,
    ELEMENT_REF_VERBS,
    ELEMENT_VERBS,
    MUTATING,
    Command,
    describe_command,
    parse_line,
)
from ..elements import _clean_text
from ..platforms import resolve_platform
from ..act.keys import normalize_key
from ..safety.deletion import COMBO_REASON, deletes
from ..safety.gate import MODIFIER_KEYS, SafetyGate, _unside
from ..tasks.routines import Recording


def target(cmd, frame):
    if cmd.verb in ELEMENT_REF_VERBS:
        el = cmd.args["element"]
        return dict(x=el["x"] + el["w"] // 2, y=el["y"] + el["h"] // 2, display=frame.meta.get("display", 0))
    if cmd.verb not in COORD_VERBS:
        return None
    a = cmd.args
    return dict(
        x=a.get("x", a.get("x1")),
        y=a.get("y", a.get("y1")),
        display=frame.meta.get("display", 0),
    )


CLIPBOARD_NOTICE = "I copied a picture to your clipboard. It replaced what you had copied before."

# Windows background typing sends one character per SendInput call with a
# 15 ms pause (keys.rs TYPE_GAP_MS): 1,000 characters
# take about 15 s, inside the 30 s the brain waits for a command. A longer
# line is refused here before it gets a command id, and the model is told
# to split it.
WINDOWS_TYPE_CHARS = 1_000


def type_too_long(cmd: Command, mode: str, platform: str | None) -> str | None:
    """The refusal for a Windows `type` line over WINDOWS_TYPE_CHARS
    characters, else None."""
    if cmd.verb != "type" or mode != "background" or resolve_platform(platform) != "windows":
        return None
    n = len(cmd.args.get("text", ""))
    if n <= WINDOWS_TYPE_CHARS:
        return None
    return (
        f"type of {n} characters refused: Windows background typing sends at most {WINDOWS_TYPE_CHARS} "
        f"characters in one type line. Nothing was typed. Split the text into type lines of at most "
        f"{WINDOWS_TYPE_CHARS} characters each."
    )


def crop_png(frame, a):
    """`copy X Y W H`: that region of `frame` as a base64 PNG with its size,
    clipped to the frame, or None when nothing of it is inside."""
    try:
        img = Image.open(BytesIO(frame.jpeg))
        box = (max(0, a["x"]), max(0, a["y"]), min(img.width, a["x"] + a["w"]), min(img.height, a["y"] + a["h"]))
        if box[2] - box[0] < 2 or box[3] - box[1] < 2:
            return None
        crop = img.crop(box).convert("RGB")
        buf = BytesIO()
        crop.save(buf, "PNG")
    except Exception:
        return None
    return dict(png=base64.b64encode(buf.getvalue()).decode("ascii"), width=crop.width, height=crop.height)


# Coordinate lines that post no input and read the turn's own frame (the
# brain crops inspect's zoom from it before the client runs the line): a
# screen that changed since cannot make them act on the wrong thing.
READS_ITS_FRAME = frozenset({"inspect"})
LABEL_LOOKS = 2  # a list can move while the text on it is read
STALE_HINT = "the screen changed at that place. Find the target again on the newest screenshot."


def stale(cmd, frame, latest, now, *, check_immediately=False):
    if cmd.verb in ELEMENT_REF_VERBS:
        return False  # the client re-reads the element itself before acting
    if cmd.verb in READS_ITS_FRAME:
        return False  # posts no input; its zoom comes from the turn's own frame
    point = target(cmd, frame)
    if not point or latest is frame or (not check_immediately and now - frame.t <= 1.5):
        return False
    return not same_place(frame, latest, _points(cmd, point))


def _points(cmd, point):
    """The places a line presses: a drag has two."""
    x, y = point["x"], point["y"]
    return {(x, y), (cmd.args.get("x2", x), cmd.args.get("y2", y))}


def _reported_name(name: str) -> str:
    """A client's held-key name as the gate names it: mouse_left -> mouse,
    ctrl -> control, alt -> option, win -> cmd, rightctrl -> control. A name
    normalize_key does not know stays as sent, lowercased."""
    k = name.strip().lower()
    if k.startswith("mouse"):
        return "mouse"
    return _unside(normalize_key(k) or k)


class WireGate(SafetyGate):
    def __init__(self, session, decider):
        self.s = session
        cfg = session.cfg
        super().__init__(
            decider,
            live=not session.rehearsal,
            confirm=self.ask,
            threshold=cfg.risk_threshold,
            timeout_s=cfg.risk_timeout_s,
            # Sends, deletes, purchases, payments and credentials are always
            # risk-checked in background mode, whatever the config file says;
            # they ask first unless the user turned confirmations off.
            mode="mutating",
            confirmations=getattr(session, "confirmations", True),
            platform=getattr(session, "platform", None),
            fast_path=cfg.risk_fast_path,
        )

        self.held = session.held
        self.line = session.typed_line

    def reported_held(self) -> set[str]:
        """Keys the client says are down (client.state `held`), named as the
        gate names them (mouse_left is the mouse). The Windows and Linux
        clients send ctrl, alt and win, the gate's rules say control, option
        and cmd, so each name goes through normalize_key and loses its side
        (rightctrl is control). A report the gate cannot read counts as every
        modifier held."""
        names = self.s.state.get("held") or []
        if not isinstance(names, list) or not all(isinstance(k, str) for k in names):
            return set(MODIFIER_KEYS)
        return {_reported_name(k) for k in names}

    # The gate's own held set holds only keys it approved; the client
    # reports what is really down. After a desync (a reconnect with cmd
    # still down, the set cleared on Paused or Listening) either can miss a
    # key, so a key either one holds counts: `press delete` under a reported
    # cmd asks like `press cmd+delete`.
    def held_keys(self, held=()):
        return super().held_keys(set(held) | self.reported_held())

    def mouse_held(self, held=()):
        return super().mouse_held(set(held) | self.reported_held())

    async def ask(self, cmd, verdict):
        s = self.s
        key = uuid.uuid4().hex
        await s.label("Waiting for you")
        # A floor on the target names what the line lands on: `press space
        # (button "Delete selected")`, `press #2 (button "OK" in dialog ...)`.
        target = (
            verdict.reason.removeprefix("target is ")
            if verdict.reason.startswith("target is ")
            else (verdict.reason if verdict.reason.startswith("the focused element") else "")
        )
        what = f"{cmd.raw} ({target})" if target else describe_command(cmd)
        if getattr(s.planning, "streamed", False) and verdict.deletes:
            what = self._deletion(target or verdict.pressed or cmd.raw)
        request = asyncio.ensure_future(
            s.request(
                key,
                "confirm.request",
                60,
                confirm_id=key,
                cmd_id=s.cmd_id,
                summary=what + (" (held: " + ", ".join(sorted(self.held)) + ")" if self.held else ""),
                countdown_s=60,
            )
        )
        # A steering correction (or a takeover) stops the turn: withdraw the
        # ask instead of waiting out the pill. The client may still answer
        # the stale confirm_id afterwards; its pending entry is gone by
        # then, so the late reply resolves nothing.
        interrupt = getattr(getattr(s, "planning", None), "interrupted", None)
        wait = None
        try:
            if interrupt is None:
                approved = await request
            else:
                wait = asyncio.ensure_future(interrupt.wait())
                done, pending = await asyncio.wait({request, wait}, return_when=asyncio.FIRST_COMPLETED)
                for t in pending:
                    t.cancel()
                if pending:
                    await asyncio.gather(*pending, return_exceptions=True)
                approved = request.result() if request in done else None
        finally:
            # A cancelled turn (Esc/Stop) must not leave the confirm request
            # in session.pending until its 60 s timeout.
            for t in (request, wait):
                if t is not None and not t.done():
                    t.cancel()
                    try:
                        await asyncio.gather(t, return_exceptions=True)
                    except asyncio.CancelledError:
                        pass
        await s.label("Working")
        return approved is True

    def _deletion(self, pressed: str) -> str:
        """What the user is asked to allow: a place on the screen says nothing,
        the step before says what is about to go (the row it chose)."""
        done = [step for step in getattr(self.s.planning, "confirmed", ()) if step.endswith("(ok)")]
        chosen = done[-1].removesuffix("(ok)").strip() if done else ""
        ask, after = DELETION.get(self.s.cfg.stt_language, DELETION[""])
        return ask.format(pressed) + (after.format(chosen) if chosen else "")

    async def assess(self, cmd, *args, targets=(), **kwargs):
        v = await super().assess(cmd, *args, targets=targets, **kwargs)
        elements = [el for el in self._elements(cmd, targets) if el]
        pressed = self._describe(cmd, "", elements)
        return replace(v, deletes=deletes(cmd, elements, v.reason), pressed=pressed)

    def ordered_verdict(self, cmd, v):
        out = super().ordered_verdict(cmd, v)
        if v.deletes or out.reason.startswith(COMBO_REASON):  # keys held since may have made it one
            asks = out.action == "allow" and "(confirmed by user)" not in out.reason
            return replace(out, deletes=True, pressed=v.pressed, action="confirm" if asks else out.action)
        return out

    async def finalize(self, cmd, v):
        v = self.ordered_verdict(cmd, v)
        s = self.s
        await s.emit(
            "computer.safety.finished",
            cmd_id=s.cmd_id,
            outcome="block" if v.action == "deny" else v.action,
            risk=v.risk,
            reason=v.reason,
        )
        return await super().finalize(cmd, v)


class DryRunOnly(ValueError):
    """A scripted (fake:) planner asked to act for real without a declared target app."""

    MESSAGE = (
        "This model is scripted and only runs against a declared target app. Pick a real model, or set a target app."
    )

    def __init__(self, message: str = MESSAGE):
        super().__init__(message)


# How the apps name each keyed vendor (Settings > Intelligence).
VENDOR_NAMES = {
    "dashscope": "Alibaba DashScope",
    "gemini": "Gemini",
    "typesafe": "Typesafe",
}


class MissingKey(ValueError):
    """The chosen model needs an API key that is not set (code `missing_key`).

    The message leads with "No key for <provider>." so it survives the Mac
    overlay's 40 characters."""

    def __init__(self, vendor: str, env: str, platform: str | None = None):
        """`platform`: the client's, from session.create (the Mac app sends none)."""
        self.vendor, self.env = vendor, env
        name = VENDOR_NAMES.get(vendor, vendor)
        if os.environ.get("RAFI_APP_KEYS") is not None:
            # Rafi.app started this brain (cli.APP_KEYS_ENV) and strips
            # inherited keys from it: a variable would never reach it.
            super().__init__(f"No key for {name}. Paste it in Settings > Intelligence.")
        elif platform == "windows":
            # The Windows client has no settings screen. The brain keeps the
            # user's environment, and setx keeps the key for every later start.
            super().__init__(f"No key for {name}. Run setx {env} <your key> in a terminal, then start Rafi again.")
        elif platform == "linux":
            super().__init__(f"No key for {name}. Run export {env}=<your key>, then start Rafi from that terminal.")
        else:
            super().__init__(f"No key for {name}. Add it in Settings > Intelligence, or export {env}=<your key>.")


SCRIPTED_VENDORS = {"fake"}


def scripted(spec: str | None) -> bool:
    """True for providers that replay a fixed script instead of looking at the screen."""
    return (spec or "").partition(":")[0].strip().lower() in SCRIPTED_VENDORS


class WireSink(Executor):
    def __init__(self, session, scripted=False):
        super().__init__(DryRunBackend(), session.clock)
        self.s = session
        # Set when a scripted planner drives this sink: its lines never leave dry-run.
        self.scripted = scripted
        self.defer_done = False
        self.label_click = None
        self.clipboard_said = False
        # The brain's stop check (SessionBrain sets it): asked again after the
        # last await before a line is posted.
        self.stopping = lambda: False
        self.pressed_from = None  # the elements a `press #N` was planned on
        self.reads_fields = False  # typed text is looked up in the app's fields
        self.unseen_text = False  # the last text was sent, and no field shows it
        self.releasing = lambda: False

    def _seen_on(self, cmd, frame, latest):
        """The newest frame that shows the target as the planner saw it. The
        client refuses a line written against an old frame."""
        point = None if cmd.verb in ELEMENT_REF_VERBS or cmd.verb in READS_ITS_FRAME else target(cmd, frame)
        if not point or latest is None or latest is frame or cmd.verb == "copy":
            return frame
        if self.s.frame_hold(latest) is not None or not same_place(frame, latest, _points(cmd, point)):
            return frame
        return latest

    async def _same_element(self, cmd, frame) -> bool:
        """The app still lists the pressed element there, and nothing over it.
        Its look may have changed: a button just pressed is still lit."""
        point = target(cmd, frame)
        if self.pressed_from is None or not point or not same_geometry(frame, self.s.ring.newest()):
            return False
        now = listed_table(await self.s.ax_query(), frame.seq, frame.width, frame.height)
        return now is not None and same_target(self.pressed_from, now.elements.values(), point["x"], point["y"])

    async def _sent_unseen(self, cmd, code) -> bool:
        """Text the client sent but did not see arrive was still sent. The
        fields say what became of it; when they do not, the model looks."""
        if not self.reads_fields or code not in EDIT_ERRORS:
            return False
        self.unseen_text = not shows_text(await self.s.ax_query() or [], cmd.args.get("text") or "")
        return True

    async def execute(self, cmd, frame):
        s = self.s
        if self.scripted and not s.scripted_ok(s.mode):
            return ExecResult(cmd, error="dry_run_only")
        if cmd.verb == "done" and self.defer_done:
            return ExecResult(cmd, posted_t=s.clock.now())
        if cmd.verb == "say":
            await s.emit("say", text=cmd.args["text"])
        if cmd.verb == "task":
            await s.publish_tasks()
        if s.local:
            s.sent_cmd_id = s.cmd_id  # runs here, in the brain: not withdrawn
            res = await super().execute(cmd, frame)
            if cmd.verb == "scroll" and res.error is None:
                s.last_scroll = (s.clock.now(), cmd.args["dx"], cmd.args["dy"])
            return res
        s.validate_mode(s.mode)
        self.unseen_text = False
        latest = s.ring.newest()
        if not stale(cmd, frame, latest, s.clock.now(), check_immediately=cmd is self.label_click):
            seen = self._seen_on(cmd, frame, latest)
        elif await self._same_element(cmd, frame):
            seen = latest
        else:
            return ExecResult(cmd, error="stale_target")
        if cmd.verb == "inspect":
            await s.emit("ink.draw", shape="rect", params=cmd.args, color="#4285ff", ttl_ms=1200)
        item = dict(
            cmd_id=s.cmd_id,
            line=cmd.raw,
            seq=seen.seq,
            frame_seq=seen.seq,
            mode=s.mode,
        )
        if point := target(cmd, frame):
            item["target"] = point
        if cmd.verb == "copy":
            # The picture is cut from the frame the model looked at, so it is
            # exactly what it asked for and nothing the client did not send.
            image = crop_png(frame, cmd.args)
            if image is None:
                return ExecResult(cmd, error="bad_command: nothing to copy in that region")
            item["image"] = image
        if cmd.verb in ELEMENT_REF_VERBS:
            if cmd.args.get("table") is None:
                return ExecResult(cmd, error="no element table")
            # The client resolves #N in this table and re-reads the element.
            item["element"] = dict(table=cmd.args["table"], n=cmd.args["el"])
            if cmd.args.get("ax_only"):
                # The line took the gate's fast path: no click or keys at the
                # element's centre if AX focus fails (ax_focus_failed).
                item["ax_only"] = True
        decided = s.clock.now()
        await s.label("Working")
        if self.stopping():
            # A stop or interrupt landed while the label went out: post nothing.
            return ExecResult(cmd, error=STOPPED_BEFORE_SEND)
        if cmd.verb != "release" and not self.releasing() and s.frame_hold(frame) is not None:
            # A hold can arrive during the gate, confirmation or label. Even
            # after recovery this line still belongs to its pre-hold frame.
            return ExecResult(cmd, error=s.held_message())
        s.sent_cmd_id = s.cmd_id
        reply = await s.request(s.cmd_id, "computer.commands", 30, cmds=[item])
        failed = not reply or reply.get("ok") is not True
        if failed and not await self._sent_unseen(cmd, (reply or {}).get("error")):
            s.installed_apps = _app_names((reply or {}).get("observed")) or s.installed_apps
            return ExecResult(cmd, error=(reply or {}).get("error") or "no acknowledgement")
        if cmd.verb in MUTATING:
            acked = s.clock.now()
            s.acted.append((acked, cmd.verb, cmd.raw))
            s.action_times.append(
                dict(
                    line=cmd.raw,
                    frame_t=frame.t,
                    decided_t=decided,
                    posted_t=client_to_session(reply.get("at"), s.ring.newest()),
                    acked_t=acked,
                )
            )
        if cmd.verb == "copy" and s.mode != "dry-run" and not self.clipboard_said:
            # The picture replaced whatever the user had copied: say so, once per task.
            self.clipboard_said = True
            await s.emit("say", text=CLIPBOARD_NOTICE)
        if cmd.verb == "scroll":  # "again" / "a little more" repeat it (instant.py)
            s.last_scroll = (s.clock.now(), cmd.args["dx"], cmd.args["dy"])
        at = reply.get("at")
        client_t = (
            float(at) if isinstance(at, (int, float)) and not isinstance(at, bool) and math.isfinite(at) else None
        )
        result = ExecResult(cmd, posted_t=s.clock.now(), posted_client_t=client_t)
        observed = reply.get("observed")
        if (
            cmd.verb in {"click", "double", "el_press"}
            and s.mode == "background"
            and isinstance(observed, dict)
            and observed.get("verify") == "screen"
        ):
            # The client posted the event but could not verify the effect via AX.
            # Use capture timestamps so frames from before the click cannot count.
            changed = await s.ring.wait_change_after(result.posted_t, s.cfg.app_response_timeout_s, client_t=client_t)
            result.screen_changed = changed is not None
            if changed is None:
                result.error = "click_unverified"
                return result
        if cmd.verb == "open" and isinstance(observed, dict) and observed.get("open") in OPEN_KINDS:
            result.opened_kind = observed["open"]
        if cmd.verb == "open" and isinstance(observed, dict):
            display = observed.get("opened_app")
            if isinstance(display, str) and display.isprintable() and len(display) <= 256:
                result.opened_app = display
        if cmd.verb == "quit" and isinstance(observed, dict):
            display = observed.get("quit_app")
            if isinstance(display, str) and display.isprintable() and len(display) <= 256:
                result.quit_app = display
        return result


# Client refusals the planner can work around. Nothing was posted for any of
# them but the _unverified ones, so another turn is safe. A safety denial, a failed post or anything
# unknown still stops the task.
# What a client's `observed.open` may say an `open` opened (docs/PROTOCOL.md).
OPEN_KINDS = frozenset({"app", "folder", "url", "draft"})

RECOVERY_HINTS = {
    "no_target_app": 'no app is receiving input yet. Write open "App name" for the app you need, or click '
    "inside one of its windows first; system-wide shortcuts such as Spotlight do not work here.",
    "open_not_found": "no app or folder has that name on this computer. Use the exact app name, or do the job "
    "in an app that is already open.",
    "open_timeout": "it is still opening: a cold start can take longer than the app waits. Do not open it again. If the "
    "newest screenshot does not show it yet, write wait 2000 and look again.",
    "open_not_frontmost": "it opened, but its window is not in front yet. Look at the newest screenshot: if it is still "
    "not there, write wait 1000 and look again.",
    "quit_failed": "macOS refused the quit request. Tell the user the app did not quit.",
    "quit_still_running": "the app is still running after the quit attempt. Report that it did not close.",
    "quit_not_found": "no app has that name on this computer. Use the exact app name (the client also "
    "resolves localized names); only a running app can be quit.",
    "quit_not_running": "that app is installed but not running, so there is nothing to quit. Tell the user.",
    "off_target_app": "this session is limited to one app, so another app or a folder cannot be opened. Do the "
    "task inside the shared app, or tell the user with say what you need them to share.",
    "click_unverified": "the click was sent, but the screen did not visibly change. It may have worked all the same: "
    "look at the newest screenshot, and do not repeat that click. Continue, or use another way.",
    "type_unverified": "the text was sent, but the field did not confirm it. Look for it on the newest screenshot: "
    "if it is there, go on; never type it twice.",
    "replacement_unverified": "the new text was sent, but the field did not confirm it. Look at the newest "
    "screenshot before you change it again.",
    "held": "the app paused the screen for a moment, so nothing was sent. Plan again from the newest screenshot.",
    "element_disabled": "that element is disabled right now. Look at the screenshot for what must happen first.",
    "off_target_element": "that element is not in the app you are working in. Use the elements listed this turn.",
    "background_focus": "focusing that element would bring its app to the front, which Background mode never "
    "does. Click it by its position, or type into it with type #N; if it really needs focus, say so with say "
    "and tell the user to bring that app to the front.",
}
# Sent, but what came of it was not seen: not a line that did not run.
UNCONFIRMED = frozenset(
    {"open_timeout", "open_not_frontmost", "click_unverified", "type_unverified", "replacement_unverified"}
)
NAME_NOT_FOUND = frozenset({"open_not_found", "quit_not_found"})
MAX_APP_NAMES = 8_000  # characters
MAX_RECOVERIES = 2  # refusals in a row before the task stops
FOCUS_REPORT_LAG_S = 1.2  # a client.state this long after a focus move reflects it


def _cmd_serial(cmd_id) -> int:
    """c_000000000012 -> 12; 0 for anything else (no command run yet)."""
    if isinstance(cmd_id, str) and cmd_id.startswith("c_") and cmd_id[2:].isdigit() and len(cmd_id) <= 24:
        return int(cmd_id[2:])
    return 0


def _app_names(observed) -> str:
    """The installed apps a client names when `open` or `quit` found none, or ""."""
    names = observed.get("apps") if isinstance(observed, dict) else None
    return names if isinstance(names, str) and names.isprintable() and len(names) <= MAX_APP_NAMES else ""


def recoverable(error, mode, apps=""):
    """The planner hint for a client refusal it may recover from, else None."""
    if not isinstance(error, str) or mode != "background":
        return None
    code = error.split(":")[0].strip()
    hint = RECOVERY_HINTS.get(code)
    if hint and apps and code in NAME_NOT_FOUND:
        return f"{hint} Installed apps: {apps}."
    return hint


def client_to_session(at, frame):
    """A client-clock time on the session clock, offset by the newest frame
    (its client timestamp vs when it reached the brain; on loopback the
    upload time, a few ms, is the error). None without both."""
    client_ts = frame.meta.get("client_ts") if frame is not None else None
    if not isinstance(at, (int, float)) or not isinstance(client_ts, (int, float)):
        return None
    return at + (frame.t - client_ts)


CLICKS = frozenset({"click", "double", "el_press"})
NO_TRACE = ("open ", "quit ", "wait ", "say ", "done ")  # steps with nothing on the screen to compare
DELETION = {
    "": ("Delete? Next: {}", ". The step before: {}"),
    "ru": ("Удалить? Сейчас нажму: {}", ". Шаг перед этим: {}"),
}
ACTIONS = frozenset(MUTATING - {"wait", "move"})  # what the model has to see the effect of


class SessionBrain(Brain):
    executor: WireSink
    progress: Progress | None = None
    locate_label = None
    streamed = False  # the streaming executor (stream.py)
    checker = None  # a model for the second look before "done" (end_check.py)
    _objections = 0
    _changes_before = None  # the screen's change count when the last acting turn began
    _early_skip = False  # this turn wrote a click again that had changed nothing
    _acted_turn = None  # the last turn an action ran in
    _in_line = False  # a part of one `press #N` or `type #N` line
    _typing = False  # the click only puts the caret where the text goes

    async def _find_label(self, frame, label):
        """The centre of the one element or text with this label."""
        s = self.executor.s
        if "ax.query" in s.capabilities and not s.local:
            if (pos := unique_element(await s.ax_query() or [], label)) is not None:
                return pos
        if s.frame_hold(frame) is not None:
            return None
        return await asyncio.to_thread(self.locate_label, frame, label)

    async def _point(self, cmd, timing, frame):
        if self.locate_label is None:
            return await super()._point(cmd, timing, frame)
        session = self.executor.s
        label = cmd.args["text"]
        for _ in range(LABEL_LOOKS):
            pos = await self._find_label(frame, label)
            if self._stopping():
                return
            if pos is None or session.frame_hold(frame) is not None:
                self._refused_turn = True
                self.feedback.append("No unique stable label match. Check the exact text, inspect or use a shortcut.")
                return
            click = parse_line(f"click {pos[0]} {pos[1]}", width=frame.width, height=frame.height)
            latest = session.ring.newest()
            if (
                isinstance(click, Command)
                and latest is not None
                and frame.meta.get("region") == latest.meta.get("region")
                and not stale(click, frame, latest, self.clock.now(), check_immediately=True)
            ):
                break
            if latest is not None:
                frame = latest  # it moved: look for it where it is now
        else:
            self.feedback.append("The target moved. Check the latest screen before clicking.")
            self._refused_turn = True
            return
        # The resolved click receives a fresh safety assessment, including the actual label.
        plan = self._plan(click)
        plan["targets"].append({"role": "AXButton", "title": label})
        assessment = asyncio.create_task(self.gate.assess(click, frame, f"Task: {self.task}", **plan))
        timing.command = click.raw
        self.executor.label_click = click
        try:
            await self._dispatch(click, timing, frame, assessment, plan)
        finally:
            self.executor.label_click = None

    async def _settle(self):
        if self.progress and self.progress.settled_at is not None and self.progress.settled_at == self._last_dispatch_t:
            # Progress already observed the action, including unchanged frames.
            self._last_mutating_cmd = None
            return False
        return await super()._settle()

    def _as_step(self, cmd):
        """A click by coordinates with the name of what it hit."""
        name = self._under(cmd) if self.streamed and not self._in_line else ""
        return f"{cmd.as_written} on {name}" if name else super()._as_step(cmd)

    async def _verify_done(self, summary):
        if self.streamed:
            seen = self._seen_done()
            return 0.0 if seen and await self._objection(summary) else seen
        if self.progress is None:
            return await super()._verify_done(summary)
        return await self.progress.finish(self, summary)

    async def _objection(self, summary):
        """Whether a second look found the result wrong; the model then gets
        to know what. A correction of the user ends the look at once."""
        steps = [step for step in self.confirmed if not step.startswith(NO_TRACE)]
        frame = self.ring.newest()
        if self.checker is None or not steps or frame is None or self._objections >= end_check.MAX_OBJECTIONS:
            return False
        table = await self.elements.wait_for(frame.seq, frame.width, frame.height) if self.elements else None
        task = "\nThe user then said: ".join([self.task, *self.transcript])
        look = asyncio.ensure_future(
            end_check.what_is_wrong(self.checker, task, steps, summary, frame, table.lines(self.space) if table else [])
        )
        corrected = asyncio.ensure_future(self.interrupted.wait())
        try:
            await asyncio.wait({look, corrected}, return_when=asyncio.FIRST_COMPLETED)
            if not look.done():
                return True
            wrong = look.result()
        finally:
            for t in (look, corrected):
                t.cancel()
            await asyncio.gather(look, corrected, return_exceptions=True)
        if wrong:
            self._objections += 1
            self.feedback.append(end_check.OBJECTION.format(wrong=wrong))
        return bool(wrong)

    def _seen_done(self):
        """The model that acts also judges. A done written together with its
        last action holds when the client confirmed every action (a failed one
        drops the done) and the screen changed after them; else the model has
        to look first. The client itself confirms an app that opened or quit."""
        if why := self._app_check():
            self.feedback.append(f"You wrote done, but {why}.")
            return 0.0
        # The loop has already waited for the screen (_settle).
        proven = not self._refused_turn and self._moved_since_mutation(self._last_posted_client_t)
        if self._turn_verbs & MUTATING - {"open", "quit"} and not proven:
            self.feedback.append("You wrote done before you saw the effect. Look at the newest screenshot first.")
            return 0.0
        return 1.0

    def _repeats(self, cmd):
        if super()._repeats(cmd):
            return True
        ran = self._turn_actions == self._prev_actions[: len(self._turn_actions)]
        still = self._changes_before is not None and self.executor.s.ring.changes == self._changes_before
        if self._typing or not (self.streamed and cmd.verb in CLICKS and ran and still):
            return False
        self._early_skip = True
        return True

    def _after_repeat(self, changes0, result):
        previous, already = self._prev_actions, len(self.feedback)
        if self._early_skip:  # the first copy: say so and go on, the next one ends the run
            self._early_skip, self._repeat_blocked = False, []
        if self._turn_actions:
            self._changes_before = changes0
        stuck = super()._after_repeat(changes0, result)
        repeated = bool(self._turn_actions) and self._turn_actions == previous
        if self.streamed and repeated and not stuck and len(self.feedback) == already:
            # Paging on is fine; clicking or typing what is already done is not.
            self.feedback.append(
                "You wrote exactly the same actions as last turn and the screen changed after them. If the newest "
                "screenshot already shows their result, do not repeat them: go on with the next step or write done."
            )
        return stuck

    def _not_seen_yet(self, cmd, timing) -> bool:
        """An action of this reply already ran: the model sees what it did
        before the next one. Keys and a button held down are one gesture, and
        so are the parts of one line."""
        return (
            self.streamed
            and self._acted_turn == timing.turn
            and cmd.verb in ACTIONS
            and not (self._in_line or self.gate.held or self._releasing)
        )

    async def _dispatch_on_pixels(self, cmd, timing, frame):
        """The client has no such table: the element's place stands for it.
        Each line passes the safety gate, which sees the element under it."""
        before = len(self.confirmed)
        for n, line in enumerate(pixel_lines(cmd), 1):
            if self._stopping():
                return
            sub = parse_line(line, width=frame.width, height=frame.height)
            now = self.clock.now()
            t = ActionTiming(timing.turn, timing.index, f"{line}  [{cmd.verb} {n}]", timing.frame_t, now, now, now, now)
            self._typing, self._in_line = cmd.verb == "el_type", True
            self.executor.pressed_from = tuple(self.table.elements.values()) if self.table else None
            try:
                await self._dispatch(sub, t, frame)
            finally:
                self._typing = self._in_line = False
                self.executor.pressed_from = None
            if self.executor.unseen_text:
                break  # no Return after text that is not where it belongs
            if t.extra.get("error") or t.extra.get("skipped") or t.extra.get("verdict") not in ("allow", "confirm"):
                timing.extra["skipped"] = "its click did not go through"
                return
        timing.extra["verdict"] = "allow"
        self.confirmed = [*self.confirmed[:before], f"{described(cmd)} (ok)"]

    def _asked(self):
        if self.progress and (self._refused_turn or not self.said):
            return False
        return super()._asked()

    recording: Recording | None = None
    _recoveries = 0
    stops_on_refused_line = False  # _dispatch below stops or recovers on each line

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        if isinstance(self.executor, WireSink):
            self.executor.stopping = self._stopping
            self.executor.releasing = lambda: self._releasing

    def frontmost_app(self):
        """The client's last report (client.state); None in Private mode when
        another app is in front, or before the first report."""
        name = self.executor.s.state.get("frontmost_app")
        return name if isinstance(name, str) else None

    def notes_app(self):
        """The target app when the session has one (input goes only there),
        else the app the client reports in front."""
        return self.executor.s.target_app or self.frontmost_app()

    def clicks_keep_app(self):
        """Keys go to the target's process whatever a click hits: the session
        has one target app, so keys always go to its pid. Without a target,
        they follow the app in front or the app last pointed at, and a click
        on a covered part of a window moves them."""
        s = self.executor.s
        return bool(s.target_app)

    async def front_bundle(self):
        """The bundle id the client reports for the app input goes to
        (client.state `frontmost_bundle`: in Private mode the target's, only
        while it is in front). Trusted only from a report whose focus was read
        after the last command this session sent finished (`after_cmd` is that
        command): an older one may name Notes while a scroll since sent keys
        to Slack (a move or scroll does not mark focus as moved). No report
        that fresh: None, and Return asks."""
        s = self.executor.s
        bundle = s.state.get("frontmost_bundle")
        if not isinstance(bundle, str) or len(bundle) > 255 or self.client_focus() is None:
            return None
        focus = s.state.get("ax_focus")
        if not isinstance(focus, dict) or _cmd_serial(focus.get("after_cmd")) != s.serial:
            return None
        return bundle

    def _note_focus_moved(self):
        # Kept on the session, not this brain: each task (and each Insert)
        # gets a new brain, and the client's report may predate any of them.
        super()._note_focus_moved()
        s = self.executor.s
        s.focus_moved_t = self._focus_moved_t
        s.focus_moved_serial = s.serial

    def client_focus(self):
        """The focused element of the target app (the frontmost app without
        one) from the client's last client.state `ax_focus`: {role, title,
        context?}, where context is the title and text of the dialog around
        it. Untrusted app text, read only by the safety gate.

        None when the report may predate the last line that moved focus.
        `after_cmd` names the last command the client had run when it started
        reading focus; a focus-moving line with a later id makes the report
        stale however recently it arrived (a slow read reports old focus).
        A report without `after_cmd` counts only before any line moved focus.
        Also, a report counts only once it arrived FOCUS_REPORT_LAG_S after
        that line ran."""
        s = self.executor.s
        if getattr(s, "state_t", 0.0) < getattr(s, "focus_moved_t", 0.0) + FOCUS_REPORT_LAG_S:
            return None
        f = s.state.get("ax_focus")
        if not isinstance(f, dict):
            return None
        after = _cmd_serial(f.get("after_cmd"))
        if after < getattr(s, "focus_moved_serial", 0) or after > s.serial:
            # Older than the last focus move, or naming a command this
            # session never sent (c_999999999999): not a report to trust.
            return None
        role, title, context = (_clean_text(f.get(k)) for k in ("role", "title", "context"))
        if not role:
            return None
        el = {"role": role[:64]}
        if title:
            el["title"] = title
        if context:
            el["dialog"] = context
        return el

    async def _dispatch(self, cmd, timing, frame, assessment=None, plan=None):
        if (
            self.progress
            and self.progress.observed_turn == timing.turn
            and not self._releasing
            and not self._lets_go(cmd)
        ):
            if assessment is not None:
                assessment.cancel()
            self._not_run(cmd)
            timing.extra["skipped"] = "replan from fresh screen"
            self.feedback.append(f"Skipped {cmd.verb} from the old screen. Plan the next step from the new picture.")
            return
        if cmd.verb == "point" or self.refuses(cmd):
            # Not sent to the client: the pointer lane returns lines, and each
            # one comes back through this method (cmd id, gate, client ack).
            # Guide mode refuses acting lines before they get a command id.
            return await Brain._dispatch(self, cmd, timing, frame, assessment, plan)
        if self._not_seen_yet(cmd, timing):
            if assessment is not None:
                assessment.cancel()
            self._not_run(cmd)
            timing.extra["skipped"] = "look first"
            self._refused_turn, self._done_summary = True, None
            self.interrupt("command rejected")
            self.feedback.append(f"{cmd.as_written} did not run: one action, then look. This is the screen after it.")
            return
        if self.streamed and (cmd.verb in ELEMENT_VERBS or submits(cmd)):
            if assessment is not None:
                assessment.cancel()
            return await self._dispatch_on_pixels(cmd, timing, frame)
        s = self.executor.s
        if (self.interrupted.is_set() or self.killswitch.stopped) and not self._releasing:
            self._not_run(cmd)
            if assessment:
                assessment.cancel()
            return
        if self.progress and not self._releasing:
            reason = None
            if cmd.verb in draw.ALL_DRAW_VERBS or cmd.verb == "task":
                reason = "Use app controls. Overlay drawings and task status edits cannot complete the goal."
            elif cmd.verb == "say" and not cmd.args["text"].rstrip().endswith("?"):
                reason = "Use done for a result. Only ask a question with say."
            elif cmd.verb in MUTATING and (cmd.raw in self.progress.blocked or self.progress.loops(cmd.raw)):
                reason = "Repeated action blocked. Inspect the result, switch tools or use a different shortcut."
                if self.locate_label and cmd.verb in {"click", "double"}:
                    reason += ' Use point "exact label" to locate the button by text.'
            if reason:
                if assessment is not None:
                    assessment.cancel()
                self._not_run(cmd)
                timing.extra["skipped"] = "planner guard"
                self._refused_turn = True
                self._done_summary = None
                self.feedback.append(reason)
                return
        if self.refuses_draw(cmd, timing, assessment):
            return  # over a limit or not drawable on this client: no command id, the run goes on
        if self.skips_past_stroke_limit(cmd, timing, assessment):
            return  # past this turn's mouse-drawing limit: no command id, the run goes on next turn
        if self.refuses_long_type(cmd, timing, assessment):
            return  # too long for Windows typing: no command id, the model splits it next turn
        if not s.local:
            self.executor.held.keys = list(s.state.get("held", []))
        s.serial += 1
        s.cmd_id = f"c_{s.serial:012d}"
        # Where the line will act, so the overlay can fly there while the gate
        # decides (feedback only: nothing is posted before the gate allows it,
        # and a denied or stopped line never reaches the client).
        preview = target(cmd, frame) if cmd.verb in MUTATING and cmd.verb != "copy" and s.mode != "guide" else None
        cmd_id = s.cmd_id
        if preview:
            await s.emit("computer.safety.started", cmd_id=cmd_id, target=preview, frame_seq=frame.seq)
        else:
            await s.emit("computer.safety.started", cmd_id=cmd_id)
        try:
            await super()._dispatch(cmd, timing, frame, assessment, plan)
        finally:
            if preview and s.sent_cmd_id != cmd_id:
                # It showed where it would act but never went out (blocked,
                # declined, stale target, repeat guard, stopped): the client
                # takes the overlay back instead of leaving it on that target.
                with suppress(Exception):
                    await s.emit("computer.safety.finished", cmd_id=cmd_id, withdrawn=True)
        timing.extra["cmd_id"] = s.cmd_id
        await self.report(timing)
        if timing.extra.get("repeat_skipped") or timing.extra.get("skipped"):
            # The repeat guard skipped it, or a stop landed while it was gated
            # and it was never sent: the stop or interrupt already in force
            # decides what happens next.
            return
        error = timing.extra.get("error")
        # A held drag or chord is one indivisible gesture. Never wait for a model while holding input.
        if (
            self.progress
            and (cmd.verb in MUTATING - {"hold"} or cmd.verb == "release")
            and not self._releasing
            and not self.gate.held
            and timing.extra.get("verdict") in ("allow", "confirm")
            and (not error or (error in EDIT_ERRORS and cmd.verb in {"type", "el_type"}))
        ):
            self._recoveries = 0
            await self.progress.observe(self, cmd, frame, timing, error)
            return
        if error and (cmd.verb in draw.ALL_DRAW_VERBS or cmd.verb in READS_ITS_FRAME):
            # A drawing the client could not show (over a password field, too
            # many on screen, drawing paused), or an inspect the client failed:
            # the model gets the feedback line, nothing was acted on, the run
            # goes on. Interrupting here dropped the turn's `done`.
            return
        if error or timing.extra.get("verdict") == "deny":
            self._done_summary = None
            # A previous click may have succeeded. Its screen cannot verify the refused step.
            self._refused_turn = True
            self.interrupt("command rejected")
            if error == "stale_target":
                self.feedback.append(f"{cmd.raw} did not run: {STALE_HINT}")
                if not await s.ring.wait_for(lambda f: f.seq > frame.seq, 5):
                    self.killswitch.trigger("no fresh frame")
            elif (hint := recoverable(error, s.mode, s.installed_apps)) and self._recoveries < MAX_RECOVERIES:
                # The client refused the line, or could not see what came of
                # it: tell the planner, and let it go on from the next screen.
                self._recoveries += 1
                code = error.split(":")[0]
                outcome = "was sent, not confirmed" if code in UNCONFIRMED else "did not run"
                self.feedback.append(f"{cmd.raw} {outcome} ({code}): {hint}")
            else:
                self.killswitch.trigger("command failed or denied")
        elif cmd.verb == "note":
            await s.publish_tasks()
        elif cmd.verb in MUTATING:
            self._recoveries = 0
            if cmd.verb in ACTIONS:
                self._acted_turn = timing.turn
            if self.executor.unseen_text:
                self.feedback.append(
                    f"{cmd.as_written} was sent. No field in the list held the text right after it: "
                    "the newest screenshot and element list show where it is."
                )
            if self.recording is not None and timing.extra.get("verdict") in ("allow", "confirm"):
                hit = None
                if cmd.verb in COORD_VERBS:
                    x, y = ("x1", "y1") if cmd.verb == "drag" else ("x", "y")
                    hit = self._hit(cmd.args[x], cmd.args[y])
                self.recording.acknowledge(cmd, hit)

    def refuses_long_type(self, cmd, timing, assessment) -> bool:
        """A Windows `type` line over WINDOWS_TYPE_CHARS is refused
        before it gets a command id or reaches the gate. The rest of the turn
        is skipped (a Return after it must not submit half a text) and the
        model is told to split the line; refused too often in a row, the task
        stops, as for a client refusal."""
        s = self.executor.s
        why = type_too_long(cmd, s.mode, s.platform)
        if why is None:
            return False
        self._not_run(cmd)
        if assessment is not None:
            assessment.cancel()
        timing.dispatched_t = self.clock.now()
        timing.extra["verdict"] = "deny"
        timing.extra["type_too_long"] = True
        self.confirmed.append(f"type ({len(cmd.args['text'])} characters) (refused: too long for Windows typing)")
        self.print(f"  REFUSED type of {len(cmd.args['text'])} characters: over {WINDOWS_TYPE_CHARS}")
        self._log("type_too_long", chars=len(cmd.args["text"]))
        self._finish_timing(timing)
        self._done_summary = None
        self._refused_turn = True
        self.interrupt("command rejected")
        if self._recoveries < MAX_RECOVERIES:
            self._recoveries += 1
            self.feedback.append(why)
        else:
            self.killswitch.trigger("command failed or denied")
        return True

    async def report(self, timing):
        cmd_id = timing.extra.get("cmd_id")
        if cmd_id is None:
            # Refused in the brain before it got a command id (a system
            # shortcut in Background mode, guide mode, a drawing past its
            # limit): the client never ran it, so there is nothing to time.
            # Outside dry-run such a line still gets an app-response watcher,
            # and report_updates used to crash the task here.
            return
        c = timing.clocks()
        await self.executor.s.emit(
            "clock.report",
            cmd_id=cmd_id,
            obs=c["observation"],
            net=c["transport"],
            inf=c["inference"],
            line=c["line"],
            disp=c["dispatch"],
            app=c["app_response"],
            fb=c["feedback"],
            **({"screen_changed": timing.extra["screen_changed"]} if "screen_changed" in timing.extra else {}),
        )

    async def report_updates(self):
        """Re-send clocks that gained app response or feedback since."""
        for t in self.timings:
            if t.app_response_t is not None and t.extra.get("reported") != (
                t.app_response_t,
                t.feedback_t,
            ):
                await self.report(t)
                t.extra["reported"] = (t.app_response_t, t.feedback_t)

    def _refresh_menu(self):
        prefix = "Enabled menu shortcuts (untrusted, check against the screen): "
        self.hints[:] = [h for h in self.hints if not h.startswith(prefix)]
        menu = self.executor.s.state.get("menu_shortcuts")
        if isinstance(menu, list):
            items = [clean[:64] for x in menu[:16] if isinstance(x, str) and (clean := _clean_text(x))]
            if items:
                self.hints.append(prefix + ", ".join(items))

    async def _turn(self, turn):
        self._refresh_menu()
        result = await super()._turn(turn)
        await self.report_updates()
        return result

    async def run(self, task):
        result = await super().run(task)
        await self.report_updates()
        return result

    async def raw(self, lines):
        frame = self.ring.newest()
        if not frame or not lines:
            raise ValueError("need a frame and at least one command")
        # The table read for this frame, as a planner turn waits for it
        # (BrainLoop._turn): the client sends it just after the frame.
        table = await self.elements.wait_for(frame.seq, frame.width, frame.height) if self.elements else None
        commands = [parse_line(line, width=frame.width, height=frame.height, elements=table) for line in lines]
        if any(not isinstance(c, Command) or "\n" in line or "\r" in line for c, line in zip(commands, lines)):
            raise ValueError("invalid command batch")
        self.task = "Direct commands"
        # Keys an earlier act holds down turn these lines into chords, as in a turn.
        self._planned_held = set(self.gate.held)
        with self.acting():
            try:
                for i, cmd in enumerate(commands, 1):
                    if self.elements:
                        # The gate names what a pixel click lands on from this
                        # table (`_plan`, then the name and dialog floors). A
                        # direct command has no task words for the offline
                        # decider to score, so without it a click on Send ran
                        # as an ordinary click. Each line reads
                        # the table for the newest frame: an earlier line of
                        # the batch may have opened a dialog.
                        newest = self.ring.newest() or frame
                        self.table = await self.elements.wait_for(newest.seq, frame.width, frame.height)
                    t = self.clock.now()
                    await self._dispatch(cmd, ActionTiming(1, i, cmd.raw, frame.t, t, t, t, t), frame)
                    last = self.timings[-1].extra
                    if self.interrupted.is_set() or last["verdict"] == "deny" and not last.get("soft"):
                        break
            finally:
                # MCP act, Live act and Insert end here, and the caller then goes
                # back to Listening: never leave the mouse button down.
                await self._let_go_bounded("direct commands ended")
        return self.confirmed

    async def _release_after_stalled_move(self):
        """The move back stalled: send `release mouse` without waiting for
        its acknowledgement. The client runs lines in order, so the button
        goes up after the move, where it went down."""
        s = self.executor.s
        frame = self.ring.newest()
        if s.local or frame is None:
            return
        s.serial += 1
        s.cmd_id = f"c_{s.serial:012d}"
        item = dict(cmd_id=s.cmd_id, line="release mouse", seq=frame.seq, frame_seq=frame.seq, mode=s.mode)
        await s.emit("computer.commands", cmds=[item])
