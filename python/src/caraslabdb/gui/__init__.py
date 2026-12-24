"""A browser of the lab database for the windows of Python programs.

A program describes a browser (`BrowserSpec`: where the rows come from, the
columns, what can be done with the rows chosen) and shows it; the package
knows no program. It reads through the client's own methods, changes
nothing but tags (through the client's `add_tag`, `remove_tag`, `set_tag`),
and holds no SQL.

    from caraslabdb.gui import Action, Browser, BrowserSpec, Column

    spec = BrowserSpec(
        app="session_browser", title="Sessions",
        source=lambda db: db.get_sessions(),
        columns=[Column("subject_id", "Subject"), Column("label", "Session")],
        actions=[Action("choose", "Choose", default=True)],
        row_key="session_id")
    chosen = Browser(spec, connect=my_connect).run()     # [] when it was closed

It needs the optional extra (`pip install "caraslabdb[gui]"`, which brings
`qtpy`) and a Qt binding of the program's own choice (PyQt5, PyQt6, PySide2
or PySide6). `import caraslabdb` never imports Qt, and neither does this
package until a window is asked for: `model`, `state`, `help` and `tagmodel`
need no toolkit.
"""

from .model import (
    NOT_ASKED,
    PENDING,
    Action,
    BrowserSpec,
    Column,
    Filter,
    Problem,
    SpecError,
    TagEditing,
)

__all__ = [
    "NOT_ASKED",
    "PENDING",
    "Action",
    "Browser",
    "BrowserSpec",
    "BrowserWidget",
    "Column",
    "Filter",
    "Problem",
    "SpecError",
    "TagDialog",
    "TagEditing",
]

_WINDOWS = {"Browser": "browser", "BrowserWidget": "browser", "TagDialog": "tags"}


def __getattr__(name):
    # The windows are imported when they are asked for: they need qtpy.
    if name in _WINDOWS:
        import importlib

        return getattr(importlib.import_module("." + _WINDOWS[name], __name__), name)
    raise AttributeError(f"module {__name__!r} has no attribute {name!r}")
