"""A browser of the lab database in a Python program -- usage walkthrough.

It lists the sessions of the database in a window: where each session's
folder is on this computer, how many of its files the database holds as
present (found out row by row, for the rows in view), and one action that
prints the sessions chosen. It reads only; the window's tag editing is
switched on so that it can be looked at. A script for reading and adapting.

    pip install -e "python[gui]" PyQt5      # or PyQt6, PySide2, PySide6
    PGHOST=dbhost.example PGDATABASE=lab PGUSER=jdoe python examples/caraslabdb_browser_demo.py

The program describes the browser (`build_spec`); the package shows it. The
rows are read off the window's thread, so the window opens at once and says
so when the database cannot be reached.
"""

from caraslabdb.gui import Action, BrowserSpec, Column, Problem, TagEditing
from caraslabdb.roots import Roots


def read_sessions(db):
    """The rows: the database's sessions, each with the name of its storage root."""
    names = {row["root_id"]: row["name"] for row in db.get_storage_roots()}
    rows = []
    for session in db.get_sessions():
        row = dict(session)
        row["root"] = names.get(session["storage_root_id"], "")
        rows.append(row)
    return rows


def build_spec(db_for_lazy, roots, chosen):
    """The browser, as this program wants it. CHOSEN(rows) is the program's own action."""

    def folder_here(row):
        # Where the session's folder is on this computer. Not knowing is said, never guessed.
        path = roots.resolve(row["root"], row["relative_path"])
        if path is None:
            return Problem(f"storage root {row['root']} is not mapped on this computer")
        return str(path) if path.is_dir() else Problem(f"{path} is not there")

    def present_files(row):
        # One read per row in view; with lazy_workers=1 (the default) it shares the
        # thread that read the rows, so it may use the client.
        return len(db_for_lazy().get_artifacts(session_id=row["session_id"], present_only=True))

    return BrowserSpec(
        app="browser_demo",
        title="Sessions",
        source=read_sessions,
        columns=[
            Column("subject_id", "Subject"),
            Column("label", "Session"),
            Column("started_at", "Started"),
            Column("root", "Storage root"),
            Column("relative_path", "Folder", visible=False),
            Column("folder_here", "Folder on this computer", lazy=folder_here, width=320),
            Column("files", "Files present", lazy=present_files, align="right"),
        ],
        actions=[Action("print", "Print", run=chosen, default=True, shortcut="Ctrl+P")],
        tags=TagEditing("session", "session_id"),
        row_key="session_id")


def main():
    import sys

    from qtpy import QtWidgets

    from caraslabdb import CarasLabDB
    from caraslabdb.gui import Browser

    app = QtWidgets.QApplication.instance() or QtWidgets.QApplication(sys.argv)
    client = {}

    def connect():
        # Called off the window's thread: host, database and login come from the
        # PG* environment and the password file, as for any script.
        client["db"] = CarasLabDB()
        return client["db"]

    def chosen(rows):
        for row in rows:
            print(row["subject_id"], row["label"], row["session_id"])

    spec = build_spec(lambda: client["db"], Roots.load(), chosen)
    rows = Browser(spec, connect=connect).run()
    print(f"{len(rows)} session(s) chosen.")
    if "db" in client:
        client["db"].disconnect()
    del app


if __name__ == "__main__":
    main()
