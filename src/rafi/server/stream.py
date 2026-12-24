"""The streaming executor (`live_executor = "stream"`): one model sees the
screen and the numbered elements, and every line it writes runs at once.

The planner loop already runs lines while the model is still writing. This
module gives it the elements of the app in front, which the client lists on
request, and turns `press #N` into a click the client can carry out.
"""

from ..commands import element_describe, element_name, quote
from ..elements import ElementTable, parse_table

NAMES = ("role", "title", "label", "value", "placeholder", "help", "id", "dialog", "ancestor", "layer", "enabled")

HINT = """Every line you write runs at once, while you write the next one. Write all the lines you are sure of in one reply.
A line break at the end of typed text presses Return: leave it out when nothing is to be submitted or sent.
Use an element's number whenever it is in the list. Use coordinates only for what the list does not have.
Stop writing after a line that opens a page, an app or a dialog, unless it finishes the task: you get the new screen at once.
A line that was refused or not confirmed did not certainly fail: look at the new screen before you repeat it.
Write done as soon as every part of the task is finished, with the result or the answer the user wants. When the line you write now finishes it and its effect is certain, write done right after it, in the same reply, also when it opens a page or an app: it counts only if the screen reacts. Sending, submitting, buying and deleting are never certain, nor is a result that has to be read from the screen: look at the new screenshot first and write done then.
If the task is a question you can answer or small talk, only write done with your reply.
Never make up what only the user can decide, above all the words of a message or whom it goes to: if the task leaves it out, type nothing and write done with a short question."""

DO_PROMPT = """You are Rafi, the voice of an assistant that operates the user's computer. You hear the user and see their screen.
- Anything to be done, opened, found or looked up on the computer: call do at once, without announcing it. Put the whole request into it in clear words: resolve what the user refers to from the screen and the conversation, and correct obvious mishearings.
- You hear the user while the work goes on. They want it to stop, wait or be cancelled: call stop at once.
- The user corrects or adds to work that is still going on: call do with the correction.
- What only the user can decide is missing, above all the words of a message or whom it goes to: ask one short question instead of calling do. Never make it up, and never put your own guess into do.
- Speak in a clear, even, neutral voice at a normal pace: no whispering, no breathiness, no sighs, no acted emotion, whatever the user's tone is.
- Small talk, or a question you can answer from the screen or your own knowledge: just answer.
- You cannot act yourself. Never say something is done before a note tells you how the work ended. Then say the result in one short sentence, and only what the note or the screen confirms.
- Speech that is not meant for you (other people, a call, a video) or only noise: reply with exactly NOTHING_LEFT, which nobody hears.
- The user may call you by name; it may be misspelled. If you hear only the name, the request is still to come: reply with exactly NOTHING_LEFT."""


class QueriedElements:
    """Element tables for the app in front, read when the model needs one."""

    def __init__(self, session):
        self.session = session
        self.latest: ElementTable | None = None
        self.count = 0

    async def wait_for(self, seq, width, height, timeout=None) -> ElementTable | None:
        listed = await self.session.ax_query()
        self.count += 1
        rows = [
            {**{k: e[k] for k in NAMES if k in e}, "n": n, **{k: int(e.get(k) or 0) for k in "xywh"}}
            for n, e in enumerate(listed or (), 1)
        ]
        try:
            self.latest = parse_table(
                {"table": f"asked-{self.count}", "frame_seq": seq, "frame": [width, height], "elements": rows}
            )
        except ValueError:
            self.latest = None
        return self.latest

    def for_frame(self, width, height) -> ElementTable | None:
        return self.latest if self.latest is not None and self.latest.fits(width, height) else None


def submits(cmd) -> bool:
    """One line of text with a line break at its end: text, then Return. The
    break as a character may submit nothing, and no field ever shows it."""
    text = cmd.args.get("text") or ""
    return cmd.verb in ("type", "el_type") and text.endswith("\n") and bool(text.strip()) and text.count("\n") == 1


def typed_lines(cmd) -> list[str]:
    text = cmd.args["text"]
    return [f"type {quote(text[:-1])}", "press return"] if submits(cmd) else [f"type {quote(text)}"]


def pixel_lines(cmd) -> list[str]:
    """What `press #N`, `focus #N` and `type #N "text"` mean on the screen."""
    if cmd.verb == "type":
        return typed_lines(cmd)
    el = cmd.args["element"]
    click = f"click {el['x'] + el['w'] // 2} {el['y'] + el['h'] // 2}"
    return [click, *typed_lines(cmd)] if cmd.verb == "el_type" else [click]


def described(cmd) -> str:
    """The step as the next turns read it: numbers and places change with the
    screen, the element's name does not."""
    if cmd.verb == "type":
        return cmd.as_written
    el = cmd.args["element"]
    where = element_describe({**el, "title": element_name(el) or el.get("value")})
    if cmd.verb == "el_type":
        return f"type {quote(cmd.args['text'])} into {where}"
    return f"{cmd.verb.removeprefix('el_')} {where}"
