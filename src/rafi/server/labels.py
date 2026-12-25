"""Resolve a unique visible label on the planner's actual screenshot using local Apple Vision."""

import logging
from functools import lru_cache
from io import BytesIO

from PIL import Image

from ..elements import PRESSABLE

INSTRUCTION = """For a labelled button or menu item use point "<label>" replacing <label> with its EXACT visible text.
This command clicks its center using local text detection. Prefer an element ID if available.
Do not guess coordinates for labels. Use click X Y for icons and canvas positions only.
If the button was missed, use point with the label or its keyboard shortcut, never nudge the same guess."""


def unique_element(elements, text):
    """Centre of the only control the app itself names `text`."""
    want = text.strip().casefold()
    hits = {
        (int(e["x"] + e["w"] / 2), int(e["y"] + e["h"] / 2))
        for e in elements
        if e.get("role") in PRESSABLE
        and e.get("w", 0) > 0
        and e.get("h", 0) > 0
        and want in {str(e.get(k) or "").strip().casefold() for k in ("title", "label")}
    }
    return next(iter(hits)) if len(hits) == 1 else None


@lru_cache(maxsize=1)
def _vision():
    import Foundation as foundation
    import objc

    if not foundation.NSBundle.bundleWithPath_("/System/Library/Frameworks/Vision.framework").load():
        raise RuntimeError("Vision unavailable")
    objc.registerMetaDataForSelector(
        b"VNImageRequestHandler", b"performRequests:error:", {"arguments": {3: {"type_modifier": b"o"}}}
    )
    return foundation, objc.lookUpClass("VNImageRequestHandler"), objc.lookUpClass("VNRecognizeTextRequest")


def _read(frame):
    import objc

    with objc.autorelease_pool():
        f, handler, request = _vision()
        with Image.open(BytesIO(frame.jpeg)) as image:
            if image.size != (frame.width, frame.height):
                return []
            # Small UI labels can be 7 px tall in the 1280 px stream.
            if max(image.size) <= 1440:
                out = BytesIO()
                image.resize((image.width * 2, image.height * 2), Image.Resampling.BICUBIC).save(
                    out, "PNG", compress_level=1
                )
                data = out.getvalue()
            else:
                data = frame.jpeg
        reader = handler.alloc().initWithData_options_(
            f.NSData.dataWithBytes_length_(data, len(data)), f.NSDictionary.dictionary()
        )
        req = request.new()
        req.setUsesCPUOnly_(True)
        req.setRecognitionLevel_(0)
        req.setMinimumTextHeight_(0.004)
        req.setRecognitionLanguages_(f.NSArray.arrayWithArray_(["en-US", "ru-RU"]))
        ok, _ = reader.performRequests_error_(f.NSArray.arrayWithObject_(req), None)
        if not ok:
            return []
        rows = []
        for item in req.results() or []:
            candidates = item.topCandidates_(1)
            if candidates:
                word = candidates[0]
                (x, y), (w, h) = item.boundingBox()
                rows.append((str(word.string()), word.confidence(), x + w / 2, 1 - y - h / 2))
        return rows


def label_center(frame, text):
    try:
        rows = _read(frame)
    except Exception as exc:
        logging.getLogger(__name__).warning("Local label search unavailable (%s)", type(exc).__name__)
        return None
    matches = [
        (confidence, x, y) for word, confidence, x, y in rows if word.strip().casefold() == text.strip().casefold()
    ]
    if len(matches) != 1:
        return None
    confidence, x, y = matches[0]
    if confidence < 0.6 or not (0 <= x < 1 and 0 <= y < 1):
        return None
    return int(x * frame.width), int(y * frame.height)
