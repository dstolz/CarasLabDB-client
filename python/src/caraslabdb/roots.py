"""Where the lab database's storage roots are on this computer, for Python programs.

The database stores a file as (storage root, path below it), for example
("nas-main", "SUBJ-ID-0123/s1/s1_extract.mat"); which folder a root is on
each computer is said here, in one file of this computer's own:

    from caraslabdb.roots import Roots

    roots = Roots.load()
    roots.set("nas-main", "/mnt/nas-main")      # refused when the folder is another root's
    roots.save()
    path = roots.resolve("nas-main", "SUBJ-ID-0123/s1/s1_extract.mat")   # None: not mapped here
    name, relative_path = roots.locate(path)

The file is `python/roots.json` in the client folder of this computer
(`client_folder()`: CARASLABDB_CLIENT_DIR when it is set, else the place the
MATLAB package uses, `folder_for`), format `caraslabdb-python-roots/1`:

    {"format": "caraslabdb-python-roots/1",
     "roots": [{"name": "nas-main", "path": "/mnt/nas-main"}]}

A marker file, `.caraslabdb-root.json` holding `{"name": "<root>"}`, sits at
the top of a root (the server's design_docs/nas-import.md, section 3.1). A
folder whose marker names another root is never used as this one, so a share
mounted at another place cannot file data under the wrong root.

Nothing here talks to the database, and a path of this computer is written
to this one file only. Standard library only.
"""

from __future__ import annotations

import json
import os
import pathlib
import sys
import tempfile
from typing import Any, Mapping

from ._errors import CarasLabDBError

FORMAT = "caraslabdb-python-roots/1"
MARKER_FILE = ".caraslabdb-root.json"
ENV_VAR = "CARASLABDB_CLIENT_DIR"
PLATFORMS = ("windows", "mac", "linux")


# ---------------------------------------------------------------------------
# This computer's client folder
# ---------------------------------------------------------------------------

def platform_name() -> str:
    """This computer's platform, as the rules below name it: windows, mac or linux."""
    if sys.platform.startswith(("win32", "cygwin")):
        return "windows"
    if sys.platform == "darwin":
        return "mac"
    return "linux"


def _check_platform(platform: str) -> str:
    if platform not in PLATFORMS:
        raise CarasLabDBError(
            "invalidValue", f"platform must be one of: {', '.join(PLATFORMS)} (got {platform!r}).")
    return platform


def folder_for(platform: str, env: Mapping[str, Any]) -> str:
    """The client folder of PLATFORM for the environment ENV, "" when ENV gives none.

    Pure: it reads nothing of this computer, so every platform's rule can be
    checked on any. The rule is the MATLAB package's (labclient.DB.folderFor):

        windows  <LOCALAPPDATA>\\caraslabdb\\client
        mac      <HOME>/Library/Application Support/caraslabdb/client
        linux    <XDG_DATA_HOME>/caraslabdb/client when it is an absolute
                 path, else <HOME>/.local/share/caraslabdb/client

    A variable that is missing, None or "" is not set.
    """
    _check_platform(platform)

    def value(name: str) -> str:
        found = env.get(name)
        return found if isinstance(found, str) else ""

    if platform == "windows":
        base = value("LOCALAPPDATA")
        return base + "\\caraslabdb\\client" if base else ""
    if platform == "mac":
        home = value("HOME")
        return home + "/Library/Application Support/caraslabdb/client" if home else ""
    base = value("XDG_DATA_HOME")
    if base.startswith("/"):
        return base + "/caraslabdb/client"
    home = value("HOME")
    return home + "/.local/share/caraslabdb/client" if home else ""


def client_folder(*, create: bool = True) -> pathlib.Path:
    """This computer's client folder (created when missing, unless create=False).

    CARASLABDB_CLIENT_DIR when it is set, else folder_for(this platform, this
    environment), else caraslabdb/client in the temporary folder.
    """
    given = os.environ.get(ENV_VAR, "")
    if not given:
        given = folder_for(platform_name(), os.environ)
    folder = pathlib.Path(given) if given else pathlib.Path(tempfile.gettempdir(), "caraslabdb",
                                                            "client")
    if create:
        folder.mkdir(parents=True, exist_ok=True)
    return folder


def case_blind(platform: str | None = None) -> bool:
    """Whether paths ignore letter case: true on Windows and macOS, false on Linux.

    As labclient.caseBlind decides it; a macOS volume formatted
    case-sensitive is taken as ignoring case all the same.
    """
    return _check_platform(platform or platform_name()) in ("windows", "mac")


def write_json_atomically(file: pathlib.Path, value: Any) -> None:
    """VALUE as JSON in FILE, whole or not at all: what was there stays until the new file is.

    Written to a temporary file in the same folder, synced, then put in
    FILE's place by one rename.
    """
    file = pathlib.Path(file)
    file.parent.mkdir(parents=True, exist_ok=True)
    text = json.dumps(value, indent=1, sort_keys=True, ensure_ascii=True) + "\n"
    handle, temporary = tempfile.mkstemp(dir=str(file.parent), prefix=file.name + ".",
                                         suffix=".partial")
    try:
        with os.fdopen(handle, "w", encoding="utf-8", newline="\n") as stream:
            stream.write(text)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, file)
    except BaseException:
        try:
            os.unlink(temporary)
        except OSError:
            pass
        raise


# ---------------------------------------------------------------------------
# Paths as text: the same rules on every platform (labclient.Roots)
# ---------------------------------------------------------------------------

def _slashed(path: Any) -> str:
    """PATH with forward slashes and no trailing slash, in the case it was given."""
    text = os.fspath(path) if not isinstance(path, str) else path
    text = text.strip().replace("\\", "/")
    stripped = text.rstrip("/")
    # "/" itself, and a drive's top ("C:/"), stay folders
    if not stripped and text:
        return "/"
    return stripped


def _under(file: str, folder: str) -> bool:
    """FILE is FOLDER or below it."""
    return file == folder or file.startswith(folder.rstrip("/") + "/")


class Roots:
    """The storage roots mapped on this computer: name -> folder.

    `Roots.load()` reads this computer's file; `Roots()` is an empty mapping
    that `save()` writes there (or to `file=`). `platform=` says whose path
    rules apply ("windows", "mac", "linux"; default this computer's): tests
    use it to check every platform's rule on any.
    """

    def __init__(self, roots: Mapping[str, Any] | None = None, *,
                 file: str | os.PathLike | None = None, platform: str | None = None) -> None:
        self.platform = _check_platform(platform or platform_name())
        self.file = pathlib.Path(file) if file is not None else None
        self._roots: dict[str, str] = {}
        for name, path in (roots or {}).items():
            self._roots[_root_name(name)] = _root_path(path)

    # -- the file -----------------------------------------------------------

    @staticmethod
    def default_file() -> pathlib.Path:
        """`python/roots.json` in this computer's client folder (the folder is not made)."""
        return client_folder(create=False) / "python" / "roots.json"

    @classmethod
    def load(cls, file: str | os.PathLike | None = None, *,
             platform: str | None = None) -> "Roots":
        """The mapping kept in FILE (default: this computer's file).

        No file is no roots. A file that is not a caraslabdb-python-roots/1
        mapping is CarasLabDBError "rootsFileDamaged", never read as empty: a
        save would then write over what a person mapped.
        """
        path = pathlib.Path(file) if file is not None else cls.default_file()
        made = cls(file=path, platform=platform)
        try:
            text = path.read_text(encoding="utf-8")
        except FileNotFoundError:
            return made
        except (OSError, UnicodeDecodeError) as exc:
            raise CarasLabDBError(
                "rootsFileDamaged", f"The storage roots file {path} cannot be read: {exc}") from None
        try:
            value = json.loads(text)
            if not isinstance(value, dict) or value.get("format") != FORMAT:
                raise ValueError(f"it is not a {FORMAT} file")
            listed = value.get("roots")
            if not isinstance(listed, list):
                raise ValueError("it has no list of roots")
            for entry in listed:
                if not isinstance(entry, dict):
                    raise ValueError("a root is not a name and a path")
                name, where = _root_name(entry.get("name")), _root_path(entry.get("path"))
                if name in made._roots:
                    raise ValueError(f"it names the root {name} twice")
                made._roots[name] = where
        except (ValueError, CarasLabDBError) as exc:
            reason = str(exc.args[0]) if isinstance(exc, CarasLabDBError) else str(exc)
            raise CarasLabDBError(
                "rootsFileDamaged",
                f"The storage roots file {path} cannot be used: {reason}. Nothing was changed; "
                "correct the file or move it away.") from None
        return made

    def save(self, file: str | os.PathLike | None = None) -> pathlib.Path:
        """Write the mapping, whole and atomically; returns the file written.

        To FILE, else to the file it was loaded from, else to this
        computer's file.
        """
        path = pathlib.Path(file) if file is not None else (self.file or self.default_file())
        write_json_atomically(path, {
            "format": FORMAT,
            "roots": [{"name": name, "path": where} for name, where in sorted(self._roots.items())]})
        self.file = path
        return path

    # -- the mapping --------------------------------------------------------

    def names(self) -> list[str]:
        """The mapped roots' names, sorted."""
        return sorted(self._roots)

    def path_of(self, name: str) -> str | None:
        """The folder NAME is mapped to, as it was given; None when it is not mapped."""
        return self._roots.get(name)

    def as_dict(self) -> dict[str, str]:
        return dict(self._roots)

    def set(self, name: str, path: str | os.PathLike, *, check: bool = True) -> str:
        """Map root NAME to the folder PATH; returns what is to be said about its marker ("" nothing).

        With check=True (the default) a folder whose marker names another
        root, or whose marker cannot be read, is refused (CarasLabDBError
        "rootMarkerMismatch") and the mapping stays as it was. A folder with
        no marker is taken, and the returned text says that nothing confirms
        it. Nothing is written until save().
        """
        name, where = _root_name(name), _root_path(path)
        if check:
            ok, why = _marker_state(name, where)
            if not ok:
                raise CarasLabDBError("rootMarkerMismatch", why[0].upper() + why[1:] + ".")
        else:
            why = ""
        self._roots[name] = where
        return why

    def remove(self, name: str) -> bool:
        """Take NAME out of the mapping; False when it was not in it."""
        return self._roots.pop(name, None) is not None

    def resolve(self, name: str, relative_path: str = "") -> pathlib.Path | None:
        """The path on this computer of (NAME, RELATIVE_PATH); None when NAME is not mapped here.

        RELATIVE_PATH is a path below the root with forward slashes, as the
        database holds it ("" gives the root's folder). It is joined as it
        is: nothing says the file is there.
        """
        where = self._roots.get(name)
        if where is None:
            return None
        parts = [p for p in _slashed(relative_path or "").split("/") if p]
        if any(p == ".." for p in parts):
            raise CarasLabDBError(
                "invalidValue", f"relative_path {relative_path!r} leaves its storage root.")
        return pathlib.Path(where, *parts)

    def locate(self, path: str | os.PathLike) -> tuple[str, str] | None:
        """(root, path below it) of PATH, or None when no mapped root can take it.

        See locate_why, which also says why not.
        """
        name, relative_path, _ = self.locate_why(path)
        return (name, relative_path) if name else None

    def locate_why(self, path: str | os.PathLike) -> tuple[str, str, str]:
        """(root, path below it, "") of PATH, or ("", "", why) when no root can take it.

        The longest matching root wins (roots may nest). Where paths ignore
        case (Windows, macOS) the match ignores it, and each part of the
        path below the root is spelled as it is on disk when the file is
        there: the database compares paths exactly, so a path typed in
        another case must not become a second file. The path below the root
        has forward slashes. A root whose folder's marker names another root
        takes nothing, and the root's folder itself is no file of it.
        """
        if not self._roots:
            return "", "", "no storage roots are mapped on this computer"
        blind = case_blind(self.platform)
        given = _slashed(path)
        key = given.lower() if blind else given
        best, root = -1, ""
        for name, where in self._roots.items():
            folder = _slashed(where)
            folder_key = folder.lower() if blind else folder
            if folder and _under(key, folder_key) and len(folder) > best:
                best, root = len(folder), name
        if not root:
            return "", "", "it is under none of the mapped storage roots"
        relative_path = given[best:].lstrip("/")
        if not relative_path:
            return "", "", "it is the root folder itself"
        ok, why = self.check_marker(root)
        if not ok:
            return "", "", why
        if blind:
            relative_path = _disk_spelling(self._roots[root], relative_path)
        return root, relative_path, ""

    def check_marker(self, name: str) -> tuple[bool, str]:
        """(ok, why) for root NAME's folder: its marker names it, or it has none.

        ok is False when NAME is not mapped here, when the folder's marker
        names another root, and when the marker cannot be read. A folder
        with no marker is ok, and why then says that nothing confirms it;
        why is "" only when the marker names NAME.
        """
        where = self._roots.get(name)
        if where is None:
            return False, f"storage root {name} is not mapped on this computer"
        return _marker_state(name, where)


def read_marker(folder: str | os.PathLike) -> str | None:
    """The root's name in FOLDER's marker file; None when the folder has none.

    A marker that cannot be read, or that names nothing, is CarasLabDBError
    "rootMarkerUnreadable".
    """
    file = pathlib.Path(folder, MARKER_FILE)
    try:
        text = file.read_text(encoding="utf-8")
    except FileNotFoundError:
        return None
    except (OSError, UnicodeDecodeError) as exc:
        if not file.exists():       # the folder is not there: no marker either
            return None
        raise CarasLabDBError(
            "rootMarkerUnreadable", f"the marker {file} cannot be read ({exc})") from None
    try:
        name = json.loads(text)["name"]
        if not isinstance(name, str) or not name:
            raise ValueError("it names no root")
    except (ValueError, KeyError, TypeError) as exc:
        raise CarasLabDBError(
            "rootMarkerUnreadable", f"the marker {file} cannot be read ({exc})") from None
    return name


def _marker_state(name: str, where: str) -> tuple[bool, str]:
    try:
        said = read_marker(where)
    except CarasLabDBError as exc:
        return False, str(exc.args[0])
    if said is None:
        return True, (f"the folder {where} has no {MARKER_FILE}: nothing confirms that it is "
                      f"storage root {name}")
    if said != name:
        return False, (f"the folder {where} is storage root {said}, not {name} (its "
                       f"{MARKER_FILE} says so): check the mapping")
    return True, ""


def _disk_spelling(folder: str, relative_path: str) -> str:
    """RELATIVE_PATH with each part spelled as on disk (a part that is not there, as given)."""
    parts = relative_path.split("/")
    here = pathlib.Path(folder)
    for index, part in enumerate(parts):
        try:
            hits = [entry for entry in os.listdir(here) if entry.lower() == part.lower()]
        except OSError:
            break
        if len(hits) == 1:
            parts[index] = hits[0]
        here = here / parts[index]
    return "/".join(parts)


def _root_name(name: Any) -> str:
    if not isinstance(name, str) or not name or name != name.strip():
        raise CarasLabDBError(
            "invalidValue", f"A storage root's name is text without a space at either end "
                            f"(got {name!r}).")
    return name


def _root_path(path: Any) -> str:
    try:
        text = os.fspath(path)
    except TypeError:
        text = None
    if not isinstance(text, str) or not text.strip():
        raise CarasLabDBError("invalidValue", f"A storage root's folder is a path (got {path!r}).")
    return text
