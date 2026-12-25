"""The layout a person leaves a browser in, kept on this computer.

One file per browser, `python/gui/<app>.json` in the client folder
(`caraslabdb.roots.client_folder`), format `caraslabdb-python-browser/1`:

    {"format": "caraslabdb-python-browser/1",
     "order": ["subject_id", "label"], "hidden": ["notes"],
     "widths": {"label": 240}, "sort": [["label", false]],
     "filters": [{"column": "label", "op": "contains", "value": {"t": "text", "v": "s1"},
                  "low": null, "high": null}]}

A layout is a convenience: reading and writing it never raise. A file that
cannot be read, or that says something else than a layout, is left alone and
the browser starts as the program described it; `load` gives the reason, for
the window's status line. It holds no row, no path and nothing of the
database.
"""

from __future__ import annotations

import dataclasses
import json
import os
import pathlib
from typing import Any

from .. import roots as _roots
from . import model

FORMAT = "caraslabdb-python-browser/1"


@dataclasses.dataclass
class Layout:
    """Which columns are shown in which order and width, the sort and the filters."""

    order: list[str] = dataclasses.field(default_factory=list)
    hidden: list[str] = dataclasses.field(default_factory=list)
    widths: dict[str, int] = dataclasses.field(default_factory=dict)
    sort: list[tuple[str, bool]] = dataclasses.field(default_factory=list)
    filters: list[model.Filter] = dataclasses.field(default_factory=list)

    def to_json(self) -> dict:
        return {"format": FORMAT, "order": list(self.order), "hidden": list(self.hidden),
                "widths": {k: int(v) for k, v in sorted(self.widths.items())},
                "sort": [[key, bool(descending)] for key, descending in self.sort],
                "filters": [f.to_json() for f in self.filters]}

    @classmethod
    def from_json(cls, value: Any) -> "Layout":
        """The layout VALUE holds; ValueError (with the reason) when it holds none."""
        if not isinstance(value, dict) or value.get("format") != FORMAT:
            raise ValueError(f"it is not a {FORMAT} file")

        def names(member: str) -> list[str]:
            given = value.get(member, [])
            if not isinstance(given, list) or not all(isinstance(k, str) for k in given):
                raise ValueError(f"its {member} is not a list of columns")
            return list(given)

        widths = value.get("widths", {})
        if not isinstance(widths, dict) or not all(
                isinstance(k, str) and isinstance(v, int) and not isinstance(v, bool)
                and 1 <= v <= 100000 for k, v in widths.items()):
            raise ValueError("its widths are not pixels per column")
        sort = value.get("sort", [])
        if not isinstance(sort, list) or not all(
                isinstance(pair, list) and len(pair) == 2 and isinstance(pair[0], str)
                and isinstance(pair[1], bool) for pair in sort):
            raise ValueError("its sort is not a list of column and direction")
        filters = value.get("filters", [])
        if not isinstance(filters, list):
            raise ValueError("its filters are not a list")
        try:
            kept = [model.Filter.from_json(f) for f in filters]
        except model.SpecError as exc:
            raise ValueError(f"a filter in it cannot be read ({exc})") from None
        return cls(order=names("order"), hidden=names("hidden"), widths=dict(widths),
                   sort=[(pair[0], pair[1]) for pair in sort], filters=kept)


def layout_file(app: str, folder: str | os.PathLike | None = None) -> pathlib.Path:
    """The file of browser APP's layout, in FOLDER (default: this computer's client folder)."""
    if not isinstance(app, str) or not model.APP_PATTERN.fullmatch(app):
        raise model.SpecError(f"app is a lower-case letter followed by a-z, 0-9 and _ (got {app!r}).")
    base = pathlib.Path(folder) if folder is not None else _roots.client_folder(create=False)
    return base / "python" / "gui" / (app + ".json")


def load(app: str, folder: str | os.PathLike | None = None) -> tuple[Layout | None, str]:
    """(the layout kept for APP, "") -- or (None, why) when there is none to use.

    No file is (None, ""). A file that cannot be read or is no layout is
    (None, the reason): it is not touched.
    """
    try:
        file = layout_file(app, folder)
        try:
            text = file.read_text(encoding="utf-8")
        except FileNotFoundError:
            return None, ""
        return Layout.from_json(json.loads(text)), ""
    except Exception as exc:            # a convenience: never an error into the program
        return None, f"the saved layout was not used: {' '.join(str(exc).split())}"


def save(app: str, layout: Layout, folder: str | os.PathLike | None = None) -> str:
    """Keep LAYOUT for APP; "" when it was written, else why not. Whole or not at all."""
    try:
        _roots.write_json_atomically(layout_file(app, folder), layout.to_json())
        return ""
    except Exception as exc:            # a convenience: never an error into the program
        return f"the layout was not saved: {' '.join(str(exc).split())}"
