"""caraslabdb.roots: where the storage roots are on this computer. No database."""

import json
import os
import pathlib

import pytest

from caraslabdb import CarasLabDBError
from caraslabdb import roots as R
from caraslabdb.roots import Roots


def raises(identifier):
    class _Check:
        def __enter__(self):
            self._ctx = pytest.raises(CarasLabDBError)
            self.info = self._ctx.__enter__()
            return self.info

        def __exit__(self, *exc):
            done = self._ctx.__exit__(*exc)
            assert self.info.value.identifier == identifier, str(self.info.value)
            return done
    return _Check()


def marker(folder, name):
    (pathlib.Path(folder) / R.MARKER_FILE).write_text(json.dumps({"name": name}), encoding="utf-8")


# ---------------------------------------------------------------------------
# The client folder: every platform's rule, on any platform
# ---------------------------------------------------------------------------

def test_folder_for_is_the_matlab_packages_rule():
    assert R.folder_for("windows", {"LOCALAPPDATA": r"C:\Users\x\AppData\Local"}) == \
        r"C:\Users\x\AppData\Local\caraslabdb\client"
    assert R.folder_for("windows", {"HOME": "/home/x"}) == ""
    assert R.folder_for("mac", {"HOME": "/Users/x", "XDG_DATA_HOME": "/elsewhere"}) == \
        "/Users/x/Library/Application Support/caraslabdb/client"
    assert R.folder_for("mac", {}) == ""
    assert R.folder_for("linux", {"HOME": "/home/x"}) == "/home/x/.local/share/caraslabdb/client"
    assert R.folder_for("linux", {"HOME": "/home/x", "XDG_DATA_HOME": "/data"}) == \
        "/data/caraslabdb/client"
    # XDG_DATA_HOME counts only as an absolute path; "" and None are not set
    assert R.folder_for("linux", {"HOME": "/home/x", "XDG_DATA_HOME": "relative"}) == \
        "/home/x/.local/share/caraslabdb/client"
    assert R.folder_for("linux", {"HOME": "", "XDG_DATA_HOME": None}) == ""
    with raises("invalidValue"):
        R.folder_for("solaris", {})


def test_client_folder_takes_the_override_then_the_platform_then_the_temporary_folder(
        tmp_path, monkeypatch):
    monkeypatch.setenv(R.ENV_VAR, str(tmp_path / "given"))
    assert R.client_folder(create=False) == tmp_path / "given"
    assert not (tmp_path / "given").exists()
    assert R.client_folder() == tmp_path / "given" and (tmp_path / "given").is_dir()
    assert Roots.default_file() == tmp_path / "given" / "python" / "roots.json"

    monkeypatch.delenv(R.ENV_VAR)
    monkeypatch.setattr(R, "platform_name", lambda: "linux")
    monkeypatch.setenv("XDG_DATA_HOME", str(tmp_path / "xdg"))
    assert R.client_folder(create=False) == tmp_path / "xdg" / "caraslabdb" / "client"
    for name in ("XDG_DATA_HOME", "HOME"):
        monkeypatch.delenv(name, raising=False)
    found = R.client_folder(create=False)
    assert found.parts[-2:] == ("caraslabdb", "client")


def test_paths_ignore_case_on_windows_and_macos_only():
    assert R.case_blind("windows") and R.case_blind("mac") and not R.case_blind("linux")
    assert R.case_blind() == (R.platform_name() != "linux")


# ---------------------------------------------------------------------------
# The file
# ---------------------------------------------------------------------------

def test_the_mapping_is_written_whole_and_read_back(tmp_path):
    file = tmp_path / "client" / "python" / "roots.json"
    assert Roots.load(file).names() == []           # no file is no roots
    nas = tmp_path / "nas"
    nas.mkdir()
    roots = Roots.load(file)
    said = roots.set("nas-main", nas)
    assert "has no .caraslabdb-root.json" in said and "nas-main" in said
    roots.set("ws-rig2-d", str(tmp_path / "not there yet"))
    assert roots.save() == file
    assert json.loads(file.read_text(encoding="utf-8")) == {
        "format": "caraslabdb-python-roots/1",
        "roots": [{"name": "nas-main", "path": str(nas)},
                  {"name": "ws-rig2-d", "path": str(tmp_path / "not there yet")}]}
    assert [p.name for p in file.parent.iterdir()] == ["roots.json"]    # no temporary file left
    again = Roots.load(file)
    assert again.as_dict() == roots.as_dict() and again.path_of("nas-main") == str(nas)
    assert again.remove("ws-rig2-d") and not again.remove("ws-rig2-d")
    again.save()
    assert Roots.load(file).names() == ["nas-main"]


@pytest.mark.parametrize("text", [
    "not json", "[]", '{"format": "something-else/1", "roots": []}',
    '{"format": "caraslabdb-python-roots/1"}',
    '{"format": "caraslabdb-python-roots/1", "roots": [{"name": "a"}]}',
    '{"format": "caraslabdb-python-roots/1", "roots": [{"name": "a", "path": "/x"}, '
    '{"name": "a", "path": "/y"}]}',
    '{"format": "caraslabdb-python-roots/1", "roots": ["a"]}'])
def test_a_damaged_file_is_an_error_and_is_never_read_as_empty(tmp_path, text):
    file = tmp_path / "roots.json"
    file.write_text(text, encoding="utf-8")
    with raises("rootsFileDamaged") as info:
        Roots.load(file)
    assert str(file) in str(info.value)
    assert file.read_text(encoding="utf-8") == text         # left as it was


def test_a_write_that_fails_leaves_what_was_there(tmp_path, monkeypatch):
    file = tmp_path / "roots.json"
    roots = Roots({"nas-main": str(tmp_path)}, file=file)
    roots.save()
    before = file.read_bytes()
    roots.set("other", str(tmp_path / "x"))

    def refuse(*args, **kwargs):
        raise OSError("the disk is full")
    monkeypatch.setattr(os, "replace", refuse)
    with pytest.raises(OSError):
        roots.save()
    assert file.read_bytes() == before
    assert [p.name for p in tmp_path.iterdir()] == ["roots.json"]


def test_names_and_folders_are_checked():
    for bad in ("", " nas", "nas ", None, 3):
        with raises("invalidValue"):
            Roots().set(bad, "/x", check=False)
    for bad in ("", "  ", None, 3):
        with raises("invalidValue"):
            Roots().set("nas", bad, check=False)


# ---------------------------------------------------------------------------
# The marker
# ---------------------------------------------------------------------------

def test_a_folder_that_is_another_root_is_refused(tmp_path):
    nas = tmp_path / "nas"
    nas.mkdir()
    marker(nas, "nas-main")
    roots = Roots()
    assert roots.set("nas-main", nas) == ""                  # its own marker: nothing to say
    assert roots.check_marker("nas-main") == (True, "")
    with raises("rootMarkerMismatch") as info:
        roots.set("nas-other", nas)
    assert "is storage root nas-main, not nas-other" in str(info.value)
    assert roots.names() == ["nas-main"]                     # the mapping stayed as it was
    # a mapping made without the check, or a share mounted elsewhere since, is found out later
    roots.set("nas-other", nas, check=False)
    ok, why = roots.check_marker("nas-other")
    assert not ok and "check the mapping" in why
    assert roots.locate(nas / "nas-other-only.dat") == ("nas-main", "nas-other-only.dat")


def test_a_marker_that_cannot_be_read_is_refused_and_no_marker_is_said(tmp_path):
    for text in ("not json", "{}", '{"name": 3}', '{"name": ""}', "[1]"):
        (tmp_path / R.MARKER_FILE).write_text(text, encoding="utf-8")
        with raises("rootMarkerMismatch") as info:
            Roots().set("nas-main", tmp_path)
        assert "cannot be read" in str(info.value)
    (tmp_path / R.MARKER_FILE).unlink()
    roots = Roots({"nas-main": str(tmp_path)})
    ok, why = roots.check_marker("nas-main")
    assert ok and "nothing confirms" in why
    assert roots.check_marker("unmapped") == (
        False, "storage root unmapped is not mapped on this computer")
    assert R.read_marker(tmp_path / "no such folder") is None


# ---------------------------------------------------------------------------
# resolve and locate
# ---------------------------------------------------------------------------

def test_resolve_joins_the_path_below_the_root(tmp_path):
    roots = Roots({"nas-main": str(tmp_path)})
    assert roots.resolve("nas-main", "SUBJ-ID-0123/s1/a.mat") == \
        tmp_path / "SUBJ-ID-0123" / "s1" / "a.mat"
    assert roots.resolve("nas-main", "SUBJ-ID-0123\\s1/") == tmp_path / "SUBJ-ID-0123" / "s1"
    assert roots.resolve("nas-main") == tmp_path
    assert roots.resolve("unmapped", "a.mat") is None
    with raises("invalidValue"):
        roots.resolve("nas-main", "../elsewhere/a.mat")


def test_locate_gives_the_longest_root_and_forward_slashes(tmp_path):
    outer, inner = tmp_path / "nas", tmp_path / "nas" / "rig2"
    (inner / "SUBJ-ID-0123").mkdir(parents=True)
    roots = Roots({"nas-main": str(outer), "nas-rig2": str(inner) + os.sep}, platform="linux")
    assert roots.locate(inner / "SUBJ-ID-0123" / "a.mat") == ("nas-rig2", "SUBJ-ID-0123/a.mat")
    assert roots.locate(str(outer / "other" / "b.mat")) == ("nas-main", "other/b.mat")
    assert roots.locate(str(outer) + "/other\\c.mat") == ("nas-main", "other/c.mat")
    assert roots.locate(tmp_path / "elsewhere" / "a.mat") is None
    assert roots.locate_why(tmp_path / "elsewhere" / "a.mat")[2] == \
        "it is under none of the mapped storage roots"
    assert roots.locate_why(inner)[2] == "it is the root folder itself"
    assert roots.locate(str(outer) + "2/a.mat") is None      # a folder whose name only begins alike
    assert Roots(platform="linux").locate_why("/x/a.mat")[2] == \
        "no storage roots are mapped on this computer"


def test_locate_ignores_case_where_the_platform_does_and_keeps_the_disks_spelling(tmp_path):
    (tmp_path / "Nas" / "SUBJ-ID-0123").mkdir(parents=True)
    (tmp_path / "Nas" / "SUBJ-ID-0123" / "Raw.DAT").write_bytes(b"x")
    typed = str(tmp_path / "nas" / "subj-id-0123" / "raw.dat")
    for platform in ("windows", "mac"):
        roots = Roots({"nas-main": str(tmp_path / "Nas")}, platform=platform)
        # found whatever the case, and spelled as on disk: the database compares exactly
        assert roots.locate(typed) == ("nas-main", "SUBJ-ID-0123/Raw.DAT")
        # a part that is not on disk keeps the spelling it was given
        assert roots.locate(str(tmp_path / "NAS" / "subj-id-0123" / "New.dat")) == \
            ("nas-main", "SUBJ-ID-0123/New.dat")
    linux = Roots({"nas-main": str(tmp_path / "Nas")}, platform="linux")
    assert linux.locate(typed) is None
    assert linux.locate(str(tmp_path / "Nas" / "subj-id-0123" / "raw.dat")) == \
        ("nas-main", "subj-id-0123/raw.dat")


def test_windows_paths_are_matched_as_text_on_any_platform():
    roots = Roots({"nas-main": "Z:\\Lab\\", "ws-rig2-d": "D:\\data"}, platform="windows")
    assert roots.locate("z:/lab/SUBJ-ID-0123\\s1\\a.mat") == ("nas-main", "SUBJ-ID-0123/s1/a.mat")
    assert roots.locate("D:\\DATA\\x.bin") == ("ws-rig2-d", "x.bin")
    assert roots.locate("E:\\data\\x.bin") is None
