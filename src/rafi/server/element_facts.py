"""What the app itself says about its elements, asked when it matters: is the
button still there, does a field hold the text. Pixels only hint at both."""

from collections.abc import Iterable

IDENTITY = ("role", "title", "label", "placeholder", "id", "x", "y", "w", "h")
TEXT_ROLES = frozenset({"AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"})


def _covers(el: dict, x: int, y: int) -> bool:
    left, top, width, height = (int(el.get(k) or 0) for k in "xywh")
    return left <= x < left + width and top <= y < top + height


def _under(elements: Iterable[dict], x: int, y: int) -> frozenset:
    """The elements at a point, by what they are and where. Not by value: a
    pressed button or a filled field is still the same one."""
    return frozenset(tuple(el.get(k) or None for k in IDENTITY) for el in elements if _covers(el, x, y))


def same_target(planned: Iterable[dict], now: Iterable[dict], x: int, y: int) -> bool:
    """The point still has the elements the plan was made on, and no others:
    a menu or dialog that opened over a button brings its own."""
    before = _under(planned, x, y)
    return bool(before) and before == _under(now, x, y)


def _plain(text: str) -> str:
    return " ".join(text.split())


def shows_text(elements: Iterable[dict], text: str) -> bool:
    """A text field of the app holds this text now."""
    wanted = _plain(text)
    return bool(wanted) and any(
        el.get("role") in TEXT_ROLES and wanted in _plain(str(el.get("value") or "")) for el in elements
    )
