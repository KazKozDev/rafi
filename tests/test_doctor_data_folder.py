"""`rafi doctor` reports the data folder instead of leaving users to guess.

Each test builds a real folder with a real store in it and reads the lines a
user would see: the folder's privacy and writability, one line per store, and a
store that cannot be read named as such rather than silently skipped.
"""

from __future__ import annotations

import os
import stat

import pytest

from rafi import datadir
from rafi.app_notes import AppNotes
from rafi.clock import SessionClock
from rafi.telemetry import Telemetry


def joined(lines: list[str]) -> str:
    return "\n".join(lines)


def test_an_empty_folder_says_so(tmp_path):
    text = joined(datadir.report(tmp_path))
    assert str(tmp_path) in text
    assert "nothing stored yet" in text
    assert "private" in text and "writable" in text


def test_every_store_is_listed_with_its_size(tmp_path):
    AppNotes.in_data_dir(tmp_path).add("Mail", "sign with Best, Sam")
    Telemetry(str(tmp_path / "runs"), SessionClock())

    text = joined(datadir.report(tmp_path))

    assert "app-notes.json" in text and "per-app notes" in text
    assert "runs/" in text and "1 timing log" in text
    assert "B" in text  # a size, not just a name


def test_a_notes_file_that_cannot_be_read_is_named(tmp_path):
    (tmp_path / "app-notes.json").write_text('{"version": 1, "apps": {"Mail": [')
    text = joined(datadir.report(tmp_path))
    assert "app-notes.json" in text
    assert "rafi notes clear" in text


def test_a_task_store_that_is_not_a_database_is_named(tmp_path):
    (tmp_path / "tasks.sqlite").write_bytes(b"not a database at all\n" * 40)
    text = joined(datadir.report(tmp_path))
    assert "tasks.sqlite" in text
    assert "cannot be" in text


@pytest.mark.skipif(os.name == "nt", reason="POSIX mode bits")
def test_a_folder_other_users_can_read_is_reported_as_shared(tmp_path, monkeypatch):
    shared = tmp_path / "data"
    shared.mkdir(mode=0o700)
    original_stat = type(shared).stat

    def simulate_shared_mode(path, *args, **kwargs):
        info = original_stat(path, *args, **kwargs)
        if path == shared:
            return os.stat_result((info.st_mode | 0o055, *info[1:]))
        return info

    monkeypatch.setattr(type(shared), "stat", simulate_shared_mode)
    text = joined(datadir.report(shared))
    assert "shared" in text and "other users can read it" in text


# On Windows chmod only sets a folder's read-only attribute, which Windows
# ignores for folders: files can still be created there, so "writable" is right.
@pytest.mark.skipif(os.name == "nt", reason="POSIX mode bits")
def test_a_folder_that_cannot_be_written_is_reported(tmp_path):
    locked = tmp_path / "data"
    locked.mkdir()
    os.chmod(locked, 0o500)
    try:
        text = joined(datadir.report(locked))
    finally:
        os.chmod(locked, 0o700)
    assert "not writable" in text


def test_a_folder_where_no_file_can_be_created_is_reported(tmp_path, monkeypatch):
    # The check creates a file, so it holds wherever the refusal comes from:
    # access rules on Windows, a read-only or full disk anywhere.
    def refuse(*args, **kwargs):
        raise PermissionError(13, "Access is denied")

    monkeypatch.setattr(datadir.tempfile, "mkstemp", refuse)
    text = joined(datadir.report(tmp_path))
    assert "not writable (Access is denied)" in text


def test_reporting_writes_nothing(tmp_path):
    AppNotes.in_data_dir(tmp_path).add("Mail", "sign with Best, Sam")
    before = {p.name: p.stat().st_mtime_ns for p in tmp_path.iterdir()}
    mode = stat.S_IMODE(tmp_path.stat().st_mode)
    datadir.report(tmp_path)
    after = {p.name: p.stat().st_mtime_ns for p in tmp_path.iterdir()}
    assert before == after
    assert stat.S_IMODE(tmp_path.stat().st_mode) == mode
