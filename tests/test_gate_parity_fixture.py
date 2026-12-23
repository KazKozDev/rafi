"""The safety gate still gives every recorded verdict.

tests/fixtures/gate/gate_cases.json holds the gate's verdicts for every
rule-layer input of the test suite and more. A case that fails here is a
changed safety verdict: update it in the fixture only when the change is
meant. The code point sweeps depend on
the Unicode tables, so each code point is checked when this Python reads it
the way the fixture's Python (3.13, the brain the DMG ships) did.
"""

from __future__ import annotations

import json
import re
from functools import lru_cache
from pathlib import Path

from brain_host import as_brain_host

from rafi.commands import Command
from rafi.safety import gate as g

FIXTURE = Path(__file__).resolve().parent / "fixtures/gate/gate_cases.json"
CHANGED = "update the fixture only if the new verdicts are meant"


@lru_cache(maxsize=1)
def fixture() -> dict:
    return json.loads(FIXTURE.read_text(encoding="utf-8"))


def _gate(platform: str, gate_held: list[str], mode: str) -> g.SafetyGate:
    gate = g.SafetyGate(platform=platform, mode=mode)
    gate.held = set(gate_held)
    return gate


def _command(c: dict) -> Command:
    return Command(c["verb"], {k: v for k, v in c.items() if k != "verb"}, raw="")


def test_every_text_gets_the_same_deny_verdicts():
    bad = []
    for case in fixture()["texts"]:
        text, flags = case[0], case[1]
        n = g.normalize_for_deny(text)
        want_n = case[2] if len(case) > 2 else text
        got = int(bool(g.DENY_TEXT.search(n))) | int(g.windows_deny(text)) << 1 | int(g.windows_asks(text)) << 2
        if n != want_n or got != flags:
            bad.append((text, flags, got))
    assert not bad, f"{len(bad)} texts changed verdict; {CHANGED}: {bad[:5]}"
    assert len(fixture()["texts"]) > 5_000


def test_the_windows_prefilters_never_skip_a_match():
    """windows_deny runs WINDOWS_DENY_COMMAND and WINDOWS_DENY_LAUNCH only on
    a reading with a command word or an encoded-command switch
    (WIN_COMMAND_WORD), and WINDOWS_DENY_LAUNCH only on one with a shell word
    too (WIN_SHELL_WORD). On every fixture text
    and reading, a pattern that matches must have its words, or the check
    would skip a deny."""
    skipped = []
    for case in fixture()["texts"]:
        for t in g.windows_deny_texts(case[0]):
            if g.WINDOWS_DENY_COMMAND.search(t) and not g.WIN_COMMAND_WORD.search(t):
                skipped.append(("command", t))
            if g.WINDOWS_DENY_LAUNCH.search(t) and not (g.WIN_SHELL_WORD.search(t) and g.WIN_COMMAND_WORD.search(t)):
                skipped.append(("launch", t))
    assert not skipped, skipped[:5]


def test_every_rule_case_gets_the_same_verdict(monkeypatch):
    # The rule layer reads parsed commands only, so the brain's own OS does
    # not change a verdict; each gate is still built under a matching host.
    bad = []
    for c in sorted(fixture()["cases"], key=lambda c: c["p"]):
        p, gh, cmd, h = c["p"], c.get("g", []), c["c"], c.get("h", [])
        as_brain_host(monkeypatch, p)
        v = _gate(p, gh, "mutating").rule_check(_command(cmd), list(h))
        got = None if v is None else [v.action, v.reason]
        r = int(_gate(p, gh, "mutating").needs_risk_check(_command(cmd), list(h)))
        o = int(_gate(p, gh, "off").needs_risk_check(_command(cmd), list(h)))
        x = _close_reason(p, gh, cmd, h)
        if [got, r, o, x] != [c["v"], c["r"], c["o"], c.get("x")]:
            bad.append((c, got, r, o, x))
    assert not bad, f"{len(bad)} cases changed; {CHANGED}: {bad[:5]}"
    assert sum("x" in c for c in fixture()["cases"]) > 300, "the quit and close cases are missing"


OFF_REASON = "risk 0.90 >= 0.5"  # the generator's confirm verdict


def _close_reason(p: str, gate_held: list[str], cmd: dict, held: list[str]) -> str | None:
    """Fixture x classifies close shortcuts independently of the switch."""
    gate = g.SafetyGate(platform=p, confirmations=False)
    gate.held = set(gate_held) | set(held)
    v = gate.ordered_verdict(_command(cmd), g.Verdict("confirm", OFF_REASON))
    assert v.action == "allow" and v.reason == OFF_REASON + " (confirmations off)", (cmd, v)
    return gate.closes(_command(cmd))


def test_reported_held_names_are_unchanged(monkeypatch):
    """server/dispatch.py's `_reported_name` (the generator runs it from its
    source) on the Mac and on Windows. The code point sweeps are compared in
    full only on the fixture's Unicode version; elsewhere below U+0530."""
    import unicodedata

    from rafi.act import keys
    from rafi.server.dispatch import _reported_name

    def name(n: str, windows: bool) -> str:
        monkeypatch.setattr(keys, "sys", type("S", (), {"platform": "win32" if windows else "darwin"}))
        return _reported_name(n)

    f = fixture()
    rep = f["reported"]
    assert len(rep["names"]) > 500
    for n in rep["names"]:
        want_win = n[2] if len(n) > 2 else n[1]
        assert (name(n[0], False), name(n[0], True)) == (n[1], want_win), n
    changed = {cp: s for cp, s in rep["chars"]}
    same_unicode = unicodedata.unidata_version == f["unidata"]
    if same_unicode:
        lowered = _members(f["classes"]["lowered"])
        assert lowered == {cp for cp in range(0x110000) if chr(cp).lower() != chr(cp)}
    cps = [cp for a, b in f["domain"] for cp in range(a, b + 1)]
    for i, cp in enumerate(cps):
        if not same_unicode and cp >= 0x530:
            continue
        ch = chr(cp)
        assert name(ch, False) == changed.get(cp, ch), hex(cp)
        pad = bool(int(rep["pad"][i // 4], 16) >> (i % 4) & 1)
        assert (name(f"{ch}ctrl{ch}", False) == "control") == pad, hex(cp)


def _members(ranges) -> set[int]:
    return {cp for a, b in ranges for cp in range(a, b + 1)}


def test_code_point_sweeps_are_unchanged():
    """Every sweep, on any Python: a code point is compared only when this
    Python reads it the way the fixture's Python did (word and space
    characters, the case folding of every letter), since the Unicode tables differ between
    Python versions."""
    f = fixture()
    assert len(f["sweeps"]) >= 39 and len(f["fold"]) >= 27
    word, space = _members(f["classes"]["word"]), _members(f["classes"]["space"])
    folds = {pat: (re.compile(pat, re.I), _members(r)) for pat, r in f["fold"].items()}

    def same_tables(cp: int) -> bool:
        ch = chr(cp)
        if bool(re.fullmatch(r"\w", ch)) != (cp in word) or bool(re.fullmatch(r"\s", ch)) != (cp in space):
            return False
        return all(bool(rx.fullmatch(ch)) == (cp in members) for rx, members in folds.values())

    cps = [cp for a, b in f["domain"] for cp in range(a, b + 1)]
    checked = [(i, cp) for i, cp in enumerate(cps) if same_tables(cp)]
    assert len(checked) > 0.95 * len(cps), "this Python reads too many code points differently"
    for s in f["sweeps"]:
        want = s["deny"]
        for i, cp in checked:
            t = s["template"].replace("{}", chr(cp))
            hit = g.windows_deny(t) if s["windows"] else g.DENY_TEXT.search(g.normalize_for_deny(t))
            assert bool(hit) == bool(int(want[i // 4], 16) >> (i % 4) & 1), (s["template"], hex(cp))


def test_probes_and_fuzz_get_the_same_verdicts():
    f = fixture()
    assert len(f["probes"]) >= 30 and len(f["fuzz"]["cases"]) >= 5_000
    for case in f["probes"] + f["fuzz"]["cases"]:
        text, flags = case[0], case[1]
        n = g.normalize_for_deny(text)
        got = int(bool(g.DENY_TEXT.search(n))) | int(g.windows_deny(text)) << 1 | int(g.windows_asks(text)) << 2
        assert (n, got) == (case[2] if len(case) > 2 else text, flags), text
