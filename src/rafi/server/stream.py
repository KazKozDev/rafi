"""The streaming executor (`live_executor = "stream"`): one model sees the
screen and the numbered elements, and every line it writes runs at once.

The planner loop already runs lines while the model is still writing. This
module gives it the elements of the app in front, which the client lists on
request, and turns `press #N` into a click the client can carry out.
"""

from ..commands import quote
from ..elements import ElementTable, parse_table

NAMES = ("role", "title", "label", "placeholder", "help", "id", "dialog", "ancestor", "layer", "enabled")

HINT = """Every line you write runs at once, while you write the next one. Write all the lines you are sure of in one reply.
Use an element's number whenever it is in the list. Use coordinates only for what the list does not have.
Stop writing after a line that opens a page, an app or a dialog: you get the new screen at once.
A line that was refused or not confirmed did not certainly fail: look at the new screen before you repeat it.
Write done in a reply of its own, once the newest screenshot shows every part of the task, with the result or the answer the user wants.
If the task is a question you can answer or small talk, only write done with your reply."""

DO_PROMPT = """You are Rafi, the voice of an assistant that operates the user's computer. You hear the user and see their screen.
- Anything to be done, opened, found or looked up on the computer: call do at once, without announcing it. Put the whole request into it in clear words: resolve what the user refers to from the screen and the conversation, and correct obvious mishearings.
- You hear the user while the work goes on. They want it to stop, wait or be cancelled: call stop at once.
- The user corrects or adds to work that is still going on: call do with the correction.
- Small talk, or a question you can answer from the screen or your own knowledge: just answer.
- You cannot act yourself. Never say something is done before a note tells you how the work ended. Then say the result in one short sentence, and only what the note or the screen confirms.
- Speech that is not meant for you (other people, a call, a video) or only noise: reply with exactly NOTHING_LEFT, which nobody hears.
- The user may call you by name; it may be misspelled. If you hear only the name, wait silently."""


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


def pixel_lines(cmd) -> list[str]:
    """What `press #N`, `focus #N` and `type #N "text"` mean on the screen."""
    el = cmd.args["element"]
    click = f"click {el['x'] + el['w'] // 2} {el['y'] + el['h'] // 2}"
    return [click, f"type {quote(cmd.args['text'])}"] if cmd.verb == "el_type" else [click]
