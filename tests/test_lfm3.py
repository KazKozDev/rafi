"""The element finder on this computer, without the model."""

import asyncio
import json
from io import BytesIO

import pytest
from PIL import Image

from rafi.config import Config
from rafi.live import make_grounder
from rafi.providers.base import ProviderError
from rafi.providers.lfm3 import LFM3Provider, create
from rafi.types import Frame


def frame():
    out = BytesIO()
    Image.new("RGB", (1000, 500), "white").save(out, "JPEG")
    return Frame(out.getvalue(), 1000, 500, 0)


def click(x, y):
    return {"tool_calls": [{"function": {"name": "click", "arguments": json.dumps({"x": x, "y": y})}}]}


def finder(*replies):
    provider, left, asked = LFM3Provider("test", "http://127.0.0.1:1/v1"), list(replies), []

    async def ask(image, text, **options):
        asked.append("tools" in options)
        return left.pop(0)

    provider._ask = ask
    return provider, asked


def test_the_second_look_corrects_the_first():
    # Around (500, 250) the close-up is x 350..650, y 175..325.
    provider, asked = finder(click(500, 500), {"content": "Yes."}, click(100, 900))
    assert asyncio.run(provider.locate("Save", frame())) == (380, 310)
    assert asked == [True, False, True]  # a tool in the yes/no question makes it always say no


def test_a_place_at_the_edge_stays_on_the_picture():
    provider, _ = finder(click(1000, 1000), {"content": "yes"}, click(1000, 1000))
    assert asyncio.run(provider.locate("Save", frame())) == (999, 499)


@pytest.mark.parametrize("replies", [[{"content": "Done."}], [click(500, 500), {"content": "No."}], [click(5000, 1)]])
def test_unsure_is_an_error_so_that_another_model_is_asked(replies):
    provider, _ = finder(*replies)
    with pytest.raises(ProviderError):
        asyncio.run(provider.locate("Save", frame()))


def test_screens_never_go_to_another_computer():
    cfg = Config()
    cfg.base_urls = {**cfg.base_urls, "lfm3": "https://example.com/v1"}
    with pytest.raises(ProviderError):
        create("computer-use", cfg)


@pytest.mark.parametrize("local, expected", [((1, 2), (1, 2)), (None, (7, 8))])
def test_the_engines_own_finder_steps_in(monkeypatch, local, expected):
    monkeypatch.setenv("DASHSCOPE_API_KEY", "fixture")
    cfg = Config()
    cfg.grounder = "lfm3:computer-use"
    grounder = make_grounder(cfg, "qwen:qwen3.8-omni-flash-realtime")

    async def here(target, shot):
        if local is None:
            raise ProviderError("off")
        return local

    async def cloud(target, shot):
        return (7, 8)

    assert grounder.other.name.startswith("dashscope:")
    grounder.local.locate, grounder.other.locate = here, cloud
    assert asyncio.run(grounder.locate("Save", frame())) == expected
