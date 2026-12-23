"""Whether the place a command points at still looks the same on a newer frame.

A planner answers seconds after it saw the screen. The client then refuses a
click when anything near the target changed, and it knows a change only as one
box around all of it: a clock and a caret in two corners cover the whole
window. Here the pixels around the target decide."""

from io import BytesIO

from PIL import Image, ImageChops

NEAR_PX = 8
AROUND_PX = 48  # what the client treats as the neighbourhood of a target
PIXEL_DELTA = 24  # less is JPEG noise
NEAR_FRACTION = 0.05
AROUND_FRACTION = 0.02  # a blinking caret is less


def _changed(a: Image.Image, b: Image.Image, x: int, y: int, radius: int) -> float:
    box = (max(0, x - radius), max(0, y - radius), min(a.width, x + radius + 1), min(a.height, y + radius + 1))
    diff = ImageChops.difference(a.crop(box), b.crop(box))
    bands = [band.point(lambda v: 255 if v > PIXEL_DELTA else 0) for band in diff.split()]
    moved = bands[0]
    for band in bands[1:]:
        moved = ImageChops.lighter(moved, band)
    return moved.histogram()[255] / max(1, moved.width * moved.height)


def same_geometry(a, b) -> bool:
    return (a.width, a.height, a.meta.get("display"), a.meta.get("region")) == (
        b.width,
        b.height,
        b.meta.get("display"),
        b.meta.get("region"),
    )


def same_place(a, b, points) -> bool:
    """True when every point has the same surroundings on frames `a` and `b`."""
    if not same_geometry(a, b):
        return False
    if a.jpeg == b.jpeg:
        return True
    try:
        with Image.open(BytesIO(a.jpeg)) as first, Image.open(BytesIO(b.jpeg)) as second:
            old, new = first.convert("RGB"), second.convert("RGB")
    except OSError:
        return False  # not a picture: nothing proves it is the same
    if old.size != new.size:
        return False
    return all(
        _changed(old, new, x, y, NEAR_PX) <= NEAR_FRACTION and _changed(old, new, x, y, AROUND_PX) <= AROUND_FRACTION
        for x, y in points
    )
