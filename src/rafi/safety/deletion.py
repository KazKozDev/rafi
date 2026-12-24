"""Which lines delete something. A deletion always asks the user, also with
the other confirmations off, and never runs on a screen nobody has looked at."""

import re
from collections.abc import Iterable, Sequence

from ..commands import element_dialog, element_name, element_names
from ..decide.local import BACKS_OUT, normalize

COMBO_REASON = "deletes:"  # SafetyGate._combo: cmd+delete and its relatives
PRESSES = frozenset({"click", "double", "el_press"})
PRESS_KEYS = frozenset({"return", "enter", "space"})
# What a list shows is content: a note called "Delete old photos" deletes nothing.
CONTENT_ROLES = frozenset(
    {"AXCell", "AXRow", "AXStaticText", "AXImage", "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"}
)
WORDS = re.compile(
    r"\b(?:delet(?:e|es|ing|ion)|eras(?:e|es|ing)|(?:move\s+to|empty)\s+(?:the\s+)?(?:trash|bin)|uninstall|"
    r"borrar?|eliminar?|supprimer|supprimez|effacer|effacez|löschen|lösche|entfernen|apagar|excluir|"
    r"удали|удалить|удалите|удаление|стереть|очистить\s+корзину|(?:в|переместить\s+в)\s+корзину)\b"
    r"|حذف|احذف|امسح|हटा|मिटा|डिलीट|删除|刪除|清空|削除|消去|삭제|지우기",
    re.I,
)


def says_delete(text: str) -> bool:
    return bool(WORDS.search(normalize(text).replace("_", " ")))


def _deletes(el: dict) -> bool:
    if el.get("role") in CONTENT_ROLES:
        return False
    if any(says_delete(name) for name in element_names(el)):
        return True
    return says_delete(element_dialog(el) or "") and not BACKS_OUT.match(element_name(el))


def deletes(cmd, targets: Sequence[dict], reason: str = "") -> bool:
    """Whether the line deletes: by its keys (the gate's `reason`) or by the
    button or menu item it presses."""
    if reason.startswith(COMBO_REASON):
        return True
    keys: Iterable[str] = cmd.args.get("keys", ()) if cmd.verb == "press" else ()
    return (cmd.verb in PRESSES or bool(PRESS_KEYS & set(keys))) and any(_deletes(el) for el in targets)
