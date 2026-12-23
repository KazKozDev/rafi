"""Fast routing for common commands. The voice model delegates other action requests."""

import re

VOICE_PROMPT = """You are Rafi, a voice interface. Reply in the user's language.
For any computer action, editing, search or lookup call task with op delegate and the complete user
request immediately. Never answer a lookup from memory. The planner owns the computer.
Only use draw for explicit requests to point out a control or annotate the screen. It cannot change a file.
For general questions, conversation and questions about what is visible, answer directly.
Never claim an action happened on your own. When given a verified result read it verbatim, without tools."""

ANNOTATE = re.compile(
    r"\b(?:покажи,? где|покажи мне,? где|обведи|подсвети|укажи на|поверх экрана|"
    r"show (?:me )?where|point (?:at|out)|highlight|on the overlay)\b",
    re.I,
)
ACTION = re.compile(
    r"\b(?:открой|закрой|создай|нарисуй|выбери|напиши|введи|вбей|набери|вставь|сохрани|"
    r"поищи|найди|проверь на|посмотри на|загугли|перейди|нажми|отправь|удали|измени|"
    r"open|close|quit|create|make|draw|select|type|write|paste|save|search|find|look up|"
    r"click|press|send|delete|edit)\b",
    re.I,
)


def needs_plan(text: str) -> bool:
    # A question about commands, quotation or negation needs language understanding.
    if re.search(
        r"^\s*(?:how (?:do|can|to)|what|why|как|зачем|почему|объясни)\b|\b(?:не|don't|never|not)\b", text, re.I
    ):
        return False
    return bool(ACTION.search(text) and not ANNOTATE.search(text))
