"""The browser window: rows of the database, filtered, sorted and chosen.

    from caraslabdb.gui import Browser
    chosen = Browser(spec, connect=my_connect).run()

`Browser` is a dialog; `BrowserWidget` is its content, for a program that
puts the browser into a window of its own. What the window shows is decided
by `caraslabdb.gui.model`; this module draws it and keeps the window's
thread free:

* The rows (the spec's `source`), the connection (`connect`) and the lazy
  cells are worked out in worker threads and come back as signals. Nothing
  waits for the database in the window's thread.
* A window that was closed takes no late answer.
* An error of a function the program gave (source, connect, a column, an
  action) is said in the status line; none reaches the program's event loop.

Written against `qtpy`: PyQt5, PyQt6, PySide2 and PySide6.
"""

from __future__ import annotations

import concurrent.futures
import datetime
import threading
from typing import Any, Callable

from qtpy import QtCore, QtGui, QtWidgets
from qtpy.QtCore import Qt, Signal

from . import help as _help
from . import model, state

DEBOUNCE_MS = 200           # typing in the filter line
LAZY_DELAY_MS = 30          # after the view moved, before lazy cells are asked for
LAZY_ROWS = 400             # rows in view whose lazy cells are asked for at once
HELP_TOPIC = "python_browser"

# A column that has no width from the program or the person is as wide as what
# it shows: its heading and the cells of the first WIDTH_SAMPLE rows of the
# view, never more than MAX_AUTO_WIDTH (a longer cell has its text as its tip).
WIDTH_SAMPLE = 200
MIN_AUTO_WIDTH = 60
MAX_AUTO_WIDTH = 420
LAZY_MIN_WIDTH = 90         # a lazy column before any of its values is known
CELL_PADDING = 18           # around a cell's text
HEADER_PADDING = 30         # around a heading, with room for the sort arrow
MEASURED_CHARACTERS = 200   # of one cell: more would pass MAX_AUTO_WIDTH anyway
GROW_DELAY_MS = 120         # after a lazy value came, before its column is fitted
DIALOG_SIZE = (960, 600)    # a browser before its rows are read
MIN_DIALOG_WIDTH = 640
SCREEN_SHARE = 0.95         # of the screen a window sizes itself to at most

# The keys of the window, as its list of shortcuts shows them.
SHORTCUTS = [
    ("Ctrl+F", "Filter the rows"),
    ("Ctrl+Shift+F", "Filter the column of the cell chosen"),
    ("Enter", "Do the first action with the rows chosen"),
    ("F5", "Read the rows again"),
    ("Ctrl+T", "Change the tags of the rows chosen"),
    ("Ctrl+Shift+C", "Choose the columns"),
    ("Ctrl+?", "Show this list"),
    ("F1", "Help"),
    ("Esc", "Close"),
]


def enum(owner: Any, scope: str, name: str) -> Any:
    """An enum's member under any binding: owner.scope.name, else owner.name."""
    try:
        return getattr(getattr(owner, scope), name)
    except AttributeError:
        return getattr(owner, name)


def run_dialog(dialog: Any) -> Any:
    """Run a dialog's own event loop (exec, or exec_ where that is its name)."""
    return (getattr(dialog, "exec", None) or dialog.exec_)()


def key_text(sequence: str) -> str:
    """A key sequence as this platform writes it ("Cmd" for "Ctrl" on macOS)."""
    import sys

    return sequence.replace("Ctrl", "Cmd") if sys.platform == "darwin" else sequence


def shortcuts_text(extra: list[tuple[str, str]] | None = None,
                   listed: list[tuple[str, str]] | None = None) -> str:
    """The list of shortcuts a window shows, one per line."""
    rows = list(SHORTCUTS if listed is None else listed) + list(extra or [])
    width = max(len(key_text(k)) for k, _ in rows)
    return "\n".join(f"{key_text(k).ljust(width)}   {what}" for k, what in rows)


def available_size(widget: Any = None) -> tuple[int, int]:
    """(width, height) a window can have on WIDGET's screen (the first screen without one)."""
    screen = None
    try:
        screen = widget.screen() if widget is not None else None
    except (AttributeError, RuntimeError):
        screen = None
    if screen is None:
        screen = QtGui.QGuiApplication.primaryScreen()
    if screen is None:
        return 1280, 800
    area = screen.availableGeometry()
    return int(area.width()), int(area.height())


def text_width(metrics: Any, text: str) -> int:
    """How wide TEXT is drawn (its longest line; of a very long text, its beginning)."""
    widest = 0
    for line in str(text).splitlines() or [""]:
        widest = max(widest, int(metrics.horizontalAdvance(line[:MEASURED_CHARACTERS])))
    return widest


def padded(button: Any) -> Any:
    """BUTTON, never narrower than its text with room around it."""
    button.setMinimumWidth(button.sizeHint().width() + 12)
    return button


def shortcuts_dialog(parent: Any, rows: list[tuple[str, str]],
                     title: str = "Keyboard shortcuts") -> Any:
    """A window's list of shortcuts: the keys, and what each does, in two columns.

    It is as wide as its longest line, so nothing wraps. `rows` of the
    dialog made are the lines as shown; `text()` gives them as one text.
    """
    dialog = QtWidgets.QDialog(parent)
    dialog.setWindowTitle(title)
    layout = QtWidgets.QVBoxLayout(dialog)
    grid = QtWidgets.QGridLayout()
    grid.setHorizontalSpacing(28)
    grid.setVerticalSpacing(6)
    shown = [(key_text(keys), what) for keys, what in rows]
    selectable = enum(Qt, "TextInteractionFlag", "TextSelectableByMouse")
    plain = enum(Qt, "TextFormat", "PlainText")
    for at, line in enumerate(shown):
        for column, text in enumerate(line):
            label = QtWidgets.QLabel(text, dialog)
            label.setTextFormat(plain)
            label.setTextInteractionFlags(selectable)
            grid.addWidget(label, at, column)
    grid.setColumnStretch(1, 1)
    layout.addLayout(grid)
    layout.addStretch(1)
    bottom = QtWidgets.QHBoxLayout()
    bottom.addStretch(1)
    close = padded(QtWidgets.QPushButton("Close", dialog))
    close.setDefault(True)
    close.clicked.connect(lambda *_: dialog.reject())       # Esc does the same
    bottom.addWidget(close)
    layout.addLayout(bottom)
    dialog.rows = shown
    dialog.close_button = close
    dialog.text = lambda: "\n".join(f"{keys}   {what}" for keys, what in shown)
    return dialog


def open_help(parent: Any, topic: str) -> bool:
    """Open the help of TOPIC; True when the web browser was opened, else a message over PARENT."""
    ok, message = _help.open(topic)
    if not ok:
        box = QtWidgets.QMessageBox(parent)
        box.setWindowTitle("Help")
        box.setText(message)
        box.setTextInteractionFlags(enum(Qt, "TextInteractionFlag", "TextSelectableByMouse"))
        box.setModal(True)
        parent._help_box = box          # kept, so that it is not collected while it is shown
        box.open()
    return ok


def help_button(dialog: Any, topic: str) -> Any:
    """A Help button for DIALOG that opens TOPIC, with F1 doing the same."""
    button = padded(QtWidgets.QPushButton("Help", dialog))
    button.setAutoDefault(False)
    button.setToolTip("F1")
    button.clicked.connect(lambda *_: open_help(dialog, topic))
    made = QtGui.QShortcut(QtGui.QKeySequence("F1"), dialog)
    made.activated.connect(lambda *_: open_help(dialog, topic))
    return button


class _ConnectFailed(Exception):
    """The program's connect function raised: the database is not reachable."""


class Jobs(QtCore.QObject):
    """Work done off the window's thread, its answers brought back by a signal.

    `submit(fn, on_done, on_error)` runs fn() in a worker thread; on_done or
    on_error is then called in the thread this object lives in, unless
    `forget` or `close` was called since. Nothing a job raises leaves it.
    """

    _done = Signal(int, bool, object)

    def __init__(self, parent: Any = None, threads: int = 1, name: str = "caraslabdb-browser"):
        super().__init__(parent)
        self._pool = concurrent.futures.ThreadPoolExecutor(max_workers=threads,
                                                           thread_name_prefix=name)
        self._callbacks: dict[int, tuple[Callable | None, Callable | None]] = {}
        self._futures: dict[int, Any] = {}
        self._next = 0
        self._closed = False
        self._lock = threading.Lock()
        self._done.connect(self._deliver)

    def submit(self, fn: Callable[[], Any], on_done: Callable[[Any], None] | None = None,
               on_error: Callable[[BaseException], None] | None = None) -> int:
        if self._closed:
            return -1
        with self._lock:
            self._next += 1
            token = self._next
            self._callbacks[token] = (on_done, on_error)
        try:
            future = self._pool.submit(self._run, token, fn)
        except RuntimeError:            # the pool was shut down meanwhile
            self._callbacks.pop(token, None)
            return -1
        with self._lock:
            if token in self._callbacks:
                self._futures[token] = future
        return token

    def answer(self, token: int, on_done: Callable[[Any], None] | None,
               on_error: Callable[[BaseException], None] | None) -> None:
        """Say what is called with job TOKEN's answer (for callbacks that need the token).

        The answer is delivered by a queued signal, in this object's thread,
        so it cannot come before the caller, in that thread, has said this.
        """
        with self._lock:
            if token in self._callbacks:
                self._callbacks[token] = (on_done, on_error)

    def cancel(self, token: int) -> bool:
        """Do not start job TOKEN; True when it had not begun (its answer then never comes)."""
        with self._lock:
            future = self._futures.get(token)
        if future is None or not future.cancel():
            return False
        with self._lock:
            self._futures.pop(token, None)
            self._callbacks.pop(token, None)
        return True

    def _run(self, token: int, fn: Callable[[], Any]) -> None:
        try:
            ok, payload = True, fn()
        except BaseException as exc:    # the job's own failure: carried back, never raised here
            ok, payload = False, exc
        try:
            self._done.emit(token, ok, payload)
        except RuntimeError:            # the window is gone
            pass

    def _deliver(self, token: int, ok: bool, payload: Any) -> None:
        with self._lock:
            callbacks = self._callbacks.pop(token, None)
            self._futures.pop(token, None)
        if callbacks is None or self._closed:
            return
        callback = callbacks[0] if ok else callbacks[1]
        if callback is not None:
            callback(payload)

    def pending(self) -> int:
        with self._lock:
            return len(self._callbacks)

    def forget(self) -> None:
        """Take no answer of the jobs submitted so far."""
        with self._lock:
            self._callbacks.clear()
            self._futures.clear()

    def close(self) -> None:
        """Take no answer any more, and start no job that has not begun."""
        self._closed = True
        self.forget()
        self._pool.shutdown(wait=False, cancel_futures=True)


def reason_of(exc: BaseException) -> str:
    """Why something failed, in one line: the database's own words where it has them."""
    primary = getattr(getattr(exc, "diag", None), "message_primary", None)
    text = " ".join(str(primary or exc).split())
    return text or type(exc).__name__


class RowsModel(QtCore.QAbstractTableModel):
    """The cells of a `model.Table`, for a table view. It holds no row itself."""

    def __init__(self, table: model.Table, parent: Any = None) -> None:
        super().__init__(parent)
        self.table = table
        self._columns = table.columns()
        self._display = enum(Qt, "ItemDataRole", "DisplayRole")
        self._tooltip = enum(Qt, "ItemDataRole", "ToolTipRole")
        self._alignment = enum(Qt, "ItemDataRole", "TextAlignmentRole")
        self._foreground = enum(Qt, "ItemDataRole", "ForegroundRole")
        self._horizontal = enum(Qt, "Orientation", "Horizontal")
        vcenter = enum(Qt, "AlignmentFlag", "AlignVCenter")
        self._align = {"left": enum(Qt, "AlignmentFlag", "AlignLeft") | vcenter,
                       "right": enum(Qt, "AlignmentFlag", "AlignRight") | vcenter,
                       "center": enum(Qt, "AlignmentFlag", "AlignHCenter") | vcenter}
        self._muted = QtGui.QBrush(QtGui.QColor(128, 128, 128))

    def reset(self) -> None:
        """The view or the columns changed: say so to the table view."""
        self.beginResetModel()
        self._columns = self.table.columns()
        self.endResetModel()

    def columns(self) -> list[model.Column]:
        return list(self._columns)

    def rowCount(self, parent: Any = QtCore.QModelIndex()) -> int:      # noqa: N802
        return 0 if parent.isValid() else len(self.table.view)

    def columnCount(self, parent: Any = QtCore.QModelIndex()) -> int:   # noqa: N802
        return 0 if parent.isValid() else len(self._columns)

    def data(self, index: Any, role: Any = None) -> Any:
        if role is None:
            role = self._display
        if not index.isValid():
            return None
        row, col = index.row(), index.column()
        if not (0 <= row < len(self.table.view) and 0 <= col < len(self._columns)):
            return None
        column = self._columns[col]
        at = self.table.view[row]
        if role == self._display:
            return self.table.cell(at, column)
        if role == self._alignment:
            return self._align[column.align]
        if role == self._tooltip or role == self._foreground:
            value = self.table.value(at, column)
            if isinstance(value, model.Problem):
                return self._muted if role == self._foreground else \
                    "This value could not be found out: " + value.reason
            if value is model.PENDING or value is model.NOT_ASKED:
                return self._muted if role == self._foreground else "Being found out"
            if role == self._tooltip:
                # the whole text: a cell narrower than its text shows only its beginning
                return self.table.cell(at, column) or None
        return None

    def headerData(self, section: int, orientation: Any, role: Any = None) -> Any:   # noqa: N802
        if role is None:
            role = self._display
        if orientation == self._horizontal and role in (self._display, self._tooltip) \
                and 0 <= section < len(self._columns):
            return self._columns[section].label
        return None

    def cell_changed(self, at: int, key: str) -> None:
        """Row AT (an index into the rows) has a new value in column KEY: redraw that cell."""
        try:
            row = self.table.view.index(at) if len(self.table.view) < 2000 else None
        except ValueError:
            return
        col = next((i for i, c in enumerate(self._columns) if c.key == key), None)
        if col is None:
            return
        if row is None:                 # a long view: redraw the column rather than search it
            top = self.index(0, col)
            bottom = self.index(max(0, len(self.table.view) - 1), col)
            self.dataChanged.emit(top, bottom)
            return
        cell = self.index(row, col)
        self.dataChanged.emit(cell, cell)


class BrowserWidget(QtWidgets.QWidget):
    """A browser, as a widget. See `caraslabdb.gui.model.BrowserSpec` for what it shows.

    DB is the client the source reads through (None: the source is called
    with None, or with what CONNECT gives). CONNECT is a function that gives
    the client; it is called off the window's thread, and its failure is
    shown as "database not reachable" with a Retry. FOLDER is where the
    layout is kept (default: this computer's client folder).

    `chosen` is emitted with the rows when the default action was done.
    Call `shutdown()` when the widget is done with (a `Browser` does).
    """

    chosen = Signal(object)
    loaded = Signal()                   # the rows were read (or could not be)
    fitted = Signal()                   # a lazy column was fitted to the values that came

    def __init__(self, spec: model.BrowserSpec, db: Any = None,
                 connect: Callable[[], Any] | None = None, parent: Any = None, *,
                 folder: Any = None) -> None:
        super().__init__(parent)
        if not isinstance(spec, model.BrowserSpec):
            raise model.SpecError("A browser is described by a BrowserSpec.")
        self.spec = spec
        self.table = model.Table(spec)
        self._db = db
        self._connect = connect
        self._folder = folder
        self._jobs = Jobs(self, 1)
        self._lazy_jobs = self._jobs if spec.lazy_workers == 1 else \
            Jobs(self, spec.lazy_workers, "caraslabdb-browser-lazy")
        self._generation = 0            # of the rows: a lazy answer for older rows is dropped
        self._load = 0                  # of the reads: only the newest read's answer is taken
        self._closed = False
        self._as_of: datetime.datetime | None = None
        self._problem = ""              # why the rows could not be read
        self._note = ""                 # the latest thing to say (a failed action)
        self._layout_note = ""
        self._widths: dict[str, int] = {}   # the widths a person chose (dragged, or kept before)
        self._auto: dict[str, int] = {}     # the widths taken from what the columns show
        self._grown: set[str] = set()       # lazy columns fitted to their first values
        self._sizing = False                # the widths are being set here, not by a person
        self._dialog: Any = None        # the one dialog open over the browser
        self._asked: dict[int, tuple[int, str]] = {}    # lazy jobs not answered: token -> cell
        self._build()
        layout, why = state.load(spec.app, folder)
        if layout is not None:
            self.table.set_columns(layout.order, layout.hidden)
            self.table.set_sort(layout.sort)
            self.table.filters = [f for f in layout.filters if spec.column(f.column) is not None]
            self._widths = dict(layout.widths)
        self._layout_note = why         # why the kept layout was not used, or could not be kept
        self._reset_model()
        self._apply_widths()
        self._show_sort()
        self._update_status()
        self._update_actions()
        QtCore.QTimer.singleShot(0, self.refresh)

    # -- the window -----------------------------------------------------------

    def _button(self, text: str, slot: Callable[[], None], tip: str = "") -> Any:
        button = padded(QtWidgets.QPushButton(text, self))
        button.setAutoDefault(False)
        button.setDefault(False)
        if tip:
            button.setToolTip(tip)
        button.clicked.connect(lambda *_: slot())
        return button

    def _shortcut(self, keys: str, slot: Callable[[], None]) -> Any:
        made = QtGui.QShortcut(QtGui.QKeySequence(keys), self)
        made.setContext(enum(Qt, "ShortcutContext", "WidgetWithChildrenShortcut"))
        made.activated.connect(lambda *_: slot())
        return made

    def _build(self) -> None:
        outer = QtWidgets.QVBoxLayout(self)

        self.filter_line = QtWidgets.QLineEdit(self)
        self.filter_line.setPlaceholderText("Filter: every word must be in the row")
        self.filter_line.setClearButtonEnabled(True)
        self._typing = QtCore.QTimer(self)
        self._typing.setSingleShot(True)
        self._typing.setInterval(DEBOUNCE_MS)
        self._typing.timeout.connect(self._apply_text)
        self.filter_line.textChanged.connect(lambda *_: self._typing.start())
        self.filter_line.returnPressed.connect(self._apply_text)
        outer.addWidget(self.filter_line)

        self._rows_model = RowsModel(self.table, self)
        self.view = QtWidgets.QTableView(self)
        self.view.setModel(self._rows_model)
        self.view.setSelectionBehavior(enum(QtWidgets.QAbstractItemView, "SelectionBehavior",
                                            "SelectRows"))
        self.view.setSelectionMode(enum(QtWidgets.QAbstractItemView, "SelectionMode",
                                        "ExtendedSelection"))
        self.view.setEditTriggers(enum(QtWidgets.QAbstractItemView, "EditTrigger",
                                       "NoEditTriggers"))
        self.view.setAlternatingRowColors(True)
        self.view.setWordWrap(False)
        self.view.verticalHeader().hide()
        self.view.verticalHeader().setSectionResizeMode(
            enum(QtWidgets.QHeaderView, "ResizeMode", "Fixed"))
        header = self.view.horizontalHeader()
        header.setStretchLastSection(True)
        header.setSectionsClickable(True)
        header.setSortIndicatorShown(True)
        header.sectionClicked.connect(self._header_clicked)
        header.sectionResized.connect(self._section_resized)
        header.setMinimumSectionSize(24)
        header.setContextMenuPolicy(enum(Qt, "ContextMenuPolicy", "CustomContextMenu"))
        header.customContextMenuRequested.connect(self._header_menu)
        self.view.doubleClicked.connect(lambda *_: self.run_default())
        self.view.installEventFilter(self)
        self.view.selectionModel().selectionChanged.connect(lambda *_: self._update_actions())
        self.view.verticalScrollBar().valueChanged.connect(lambda *_: self._lazy_soon())
        outer.addWidget(self.view, 1)
        self._lazy_timer = QtCore.QTimer(self)
        self._lazy_timer.setSingleShot(True)
        self._lazy_timer.setInterval(LAZY_DELAY_MS)
        self._lazy_timer.timeout.connect(self._ask_lazy)
        self._grow_timer = QtCore.QTimer(self)
        self._grow_timer.setSingleShot(True)
        self._grow_timer.setInterval(GROW_DELAY_MS)
        self._grow_timer.timeout.connect(self._grow_lazy)

        line = QtWidgets.QHBoxLayout()
        self.status = QtWidgets.QLabel(self)
        self.status.setWordWrap(True)
        self.status.setTextInteractionFlags(enum(Qt, "TextInteractionFlag",
                                                 "TextSelectableByMouse"))
        line.addWidget(self.status, 1)
        self.clear_button = self._button("Clear filters", self.clear_filters,
                                         "Show every row again")
        self.retry_button = self._button("Retry", self.refresh, "Read the rows again")
        line.addWidget(self.clear_button)
        line.addWidget(self.retry_button)
        outer.addLayout(line)

        buttons = QtWidgets.QHBoxLayout()
        self.action_buttons: dict[str, Any] = {}
        for action in self.spec.actions:
            button = self._button(action.label, lambda a=action: self.run_action(a.key))
            if action.shortcut:
                button.setToolTip(key_text(action.shortcut))
                self._shortcut(action.shortcut, lambda a=action: self.run_action(a.key))
            self.action_buttons[action.key] = button
            buttons.addWidget(button)
        buttons.addStretch(1)
        self.refresh_button = self._button("Refresh", self.refresh, key_text("F5"))
        buttons.addWidget(self.refresh_button)
        self.tags_button = self._button("Tags...", self.open_tags, key_text("Ctrl+T"))
        self.tags_button.setVisible(self.spec.tags is not None)
        buttons.addWidget(self.tags_button)
        self.columns_button = self._button("Columns...", self.open_columns,
                                           key_text("Ctrl+Shift+C"))
        buttons.addWidget(self.columns_button)
        self.help_button = self._button("Help", self.open_help, "F1")
        buttons.addWidget(self.help_button)
        self.close_button = self._button("Close", self._close_window, "Esc")
        buttons.addWidget(self.close_button)
        outer.addLayout(buttons)

        self._shortcut("Ctrl+F", self.focus_filter)
        self._shortcut("Ctrl+Shift+F", self.open_column_filter)
        self._shortcut("F5", self.refresh)
        self._shortcut("Ctrl+Shift+C", self.open_columns)
        self._shortcut("F1", self.open_help)
        self._shortcut("Ctrl+?", self.show_shortcuts)
        self._shortcut("Ctrl+Shift+/", self.show_shortcuts)
        if self.spec.tags is not None:
            self._shortcut("Ctrl+T", self.open_tags)

        # Typing filters at once: the filter line has the keys first, then the
        # rows, then the buttons from left to right.
        self.setFocusProxy(self.filter_line)
        chain = [self.filter_line, self.view, self.clear_button, self.retry_button,
                 *self.action_buttons.values(), self.refresh_button, self.tags_button,
                 self.columns_button, self.help_button, self.close_button]
        for before, after in zip(chain, chain[1:]):
            QtWidgets.QWidget.setTabOrder(before, after)

    def eventFilter(self, watched: Any, event: Any) -> bool:   # noqa: N802
        if watched is self.view and event.type() == enum(QtCore.QEvent, "Type", "KeyPress") \
                and event.key() in (enum(Qt, "Key", "Key_Return"), enum(Qt, "Key", "Key_Enter")):
            self.run_default()
            return True
        return super().eventFilter(watched, event)

    def resizeEvent(self, event: Any) -> None:      # noqa: N802
        super().resizeEvent(event)
        self._lazy_soon()

    def closeEvent(self, event: Any) -> None:       # noqa: N802
        self.shutdown()
        super().closeEvent(event)

    def _close_window(self) -> None:
        window = self.window()
        if window is not None and window is not self:
            window.close()
        else:
            self.close()

    def shutdown(self) -> None:
        """Keep the layout and take no late answer. Safe to call more than once."""
        if self._closed:
            return
        self._closed = True
        self._typing.stop()
        self._lazy_timer.stop()
        self._grow_timer.stop()
        self._jobs.close()
        if self._lazy_jobs is not self._jobs:
            self._lazy_jobs.close()
        self.save_layout()

    # -- reading the rows -------------------------------------------------------

    def refresh(self) -> None:
        """Read the rows again, off the window's thread; the rows chosen stay chosen."""
        if self._closed:
            return
        self._load += 1
        load = self._load
        keys = self.table.selection_keys(self._selected_indexes())
        db, connect, source = self._db, self._connect, self.spec.source

        def work() -> tuple[Any, list]:
            client = db
            if client is None and connect is not None:
                try:
                    client = connect()
                except Exception as exc:    # the program's function: the database is not reachable
                    raise _ConnectFailed(reason_of(exc)) from None
                if client is None:
                    raise _ConnectFailed("no connection was made")
            rows = list(source(client))
            for row in rows:
                if not hasattr(row, "keys") or not hasattr(row, "__getitem__"):
                    raise TypeError("the source gave a row that is not a dict")
            return client, rows

        for token, (at, key) in list(self._asked.items()):
            if self._lazy_jobs.cancel(token):       # not begun: the rows are read again anyway
                del self._asked[token]
                self.table.unask_lazy(at, key)
        self._problem = ""
        self._note = ""
        self.retry_button.setEnabled(False)
        self.refresh_button.setEnabled(False)
        self.status.setText("Reading...")
        self._jobs.submit(work, lambda found: self._loaded(load, keys, found),
                          lambda exc: self._load_failed(load, exc))

    def _loaded(self, load: int, keys: list, found: tuple[Any, list]) -> None:
        if self._closed or load != self._load:
            return
        self._db, rows = found
        self._generation += 1
        self._as_of = datetime.datetime.now().astimezone()
        self.table.set_rows(rows)
        self._reset_model()
        self._apply_widths()
        self._show_sort()
        self._select_indexes(self.table.indexes_of(keys))
        self.retry_button.setEnabled(True)
        self.refresh_button.setEnabled(True)
        self._update_status()
        self._update_actions()
        self._lazy_soon()
        self.loaded.emit()

    def _load_failed(self, load: int, exc: BaseException) -> None:
        if self._closed or load != self._load:
            return
        if isinstance(exc, _ConnectFailed):
            self._problem = "Database not reachable: " + str(exc)
        else:
            self._problem = "The rows could not be read: " + reason_of(exc)
        self.retry_button.setEnabled(True)
        self.refresh_button.setEnabled(True)
        self._update_status()
        self._update_actions()
        self.loaded.emit()

    # -- lazy cells -----------------------------------------------------------------

    def _lazy_soon(self) -> None:
        if not self._closed and any(c.lazy is not None for c in self._rows_model.columns()):
            self._lazy_timer.start()

    def _rows_in_view(self) -> list[int]:
        count = len(self.table.view)
        if count == 0:
            return []
        first = self.view.rowAt(0)
        last = self.view.rowAt(max(0, self.view.viewport().height() - 1))
        first = 0 if first < 0 else first
        last = count - 1 if last < 0 else last
        last = min(last, first + LAZY_ROWS - 1, count - 1)
        return [self.table.view[r] for r in range(first, last + 1)]

    def _ask_lazy(self) -> None:
        if self._closed:
            return
        generation = self._generation
        in_view = self._rows_in_view()
        # What was asked for rows no longer in view, and has not begun, is not
        # worked out: the rows in view come first, and are asked again when seen.
        showing = set(in_view)
        for token, (at, key) in list(self._asked.items()):
            if at not in showing and self._lazy_jobs.cancel(token):
                del self._asked[token]
                self.table.unask_lazy(at, key)
        for at, key in self.table.wanted_lazy(in_view):
            column = self.spec.column(key)
            row = self.table.rows[at]
            self.table.set_lazy(at, key, model.PENDING)
            token = self._lazy_jobs.submit(lambda c=column, r=row: model.run_lazy(c, r))
            self._asked[token] = (at, key)
            self._lazy_jobs.answer(
                token,
                lambda value, t=token, a=at, k=key: self._lazy_done(generation, t, a, k, value),
                lambda exc, t=token, a=at, k=key: self._lazy_done(
                    generation, t, a, k, model.Problem(reason_of(exc))))

    def _lazy_done(self, generation: int, token: int, at: int, key: str, value: Any) -> None:
        self._asked.pop(token, None)
        if self._closed or generation != self._generation:
            return
        self.table.set_lazy(at, key, value)
        self._rows_model.cell_changed(at, key)
        if key not in self._grown and key not in self._widths:
            self._grow_timer.start()        # fitted once the values in view have come

    def lazy_pending(self) -> bool:
        """Whether a lazy cell in view is still being found out (for a program's tests)."""
        return self._lazy_timer.isActive() or any(
            self.table.lazy_state(at, c.key) is model.PENDING
            for at in self._rows_in_view() for c in self._rows_model.columns()
            if c.lazy is not None)

    # -- the view: filter, sort, columns ---------------------------------------------

    def focus_filter(self) -> None:
        self.filter_line.setFocus()
        self.filter_line.selectAll()

    def _apply_text(self) -> None:
        self._typing.stop()
        if self._closed or self.filter_line.text() == self.table.text:
            return
        self.table.text = self.filter_line.text()
        self._view_changed()

    def _view_changed(self, columns: bool = False) -> None:
        """The filters, the sort or the columns changed: work the view out and redraw it."""
        chosen = self._selected_indexes()
        self.table.refresh()
        self._reset_model()
        if columns:
            self._apply_widths()
        self._show_sort()
        self._select_indexes(chosen)
        self._update_status()
        self._update_actions()
        self._lazy_soon()

    def set_filters(self, filters: list[model.Filter]) -> None:
        """Use these conditions on columns (in place of the ones in use)."""
        self.table.filters = [f for f in filters if self.spec.column(f.column) is not None]
        self._view_changed()

    def clear_filters(self) -> None:
        """Show every row again: no text and no condition on a column."""
        self._typing.stop()
        self.filter_line.blockSignals(True)
        self.filter_line.clear()
        self.filter_line.blockSignals(False)
        self.table.text = ""
        self.table.filters = []
        self._view_changed()

    def _header_clicked(self, section: int) -> None:
        columns = self._rows_model.columns()
        if not 0 <= section < len(columns):
            return
        add = bool(QtWidgets.QApplication.keyboardModifiers()
                   & enum(Qt, "KeyboardModifier", "ShiftModifier"))
        self.sort_by(columns[section].key, add=add)

    def sort_by(self, key: str, *, add: bool = False) -> None:
        """Sort by column KEY (again: the other way; add: after the columns sorted by)."""
        if self.spec.column(key) is None:
            return
        self.table.toggle_sort(key, add=add)
        self._view_changed()

    def _show_sort(self) -> None:
        header = self.view.horizontalHeader()
        keys = [c.key for c in self._rows_model.columns()]
        if self.table.sort and self.table.sort[0][0] in keys:
            key, descending = self.table.sort[0]
            header.setSortIndicator(keys.index(key),
                                    enum(Qt, "SortOrder", "DescendingOrder") if descending
                                    else enum(Qt, "SortOrder", "AscendingOrder"))
        else:
            header.setSortIndicator(-1, enum(Qt, "SortOrder", "AscendingOrder"))

    # -- the widths of the columns ---------------------------------------------------
    #
    # A width the person chose (a heading's edge dragged, or the layout kept
    # from before) comes first, then the width the program gave the column,
    # then the width of what the column shows. Only the person's are kept.

    def _reset_model(self) -> None:
        """Redraw the table; whatever the header does to its sections meanwhile is not a person's."""
        self._sizing = True
        try:
            self._rows_model.reset()
        finally:
            self._sizing = False

    def _section_resized(self, section: int, old: int, new: int) -> None:
        """A column got another width: when a person gave it, it is that column's from now on."""
        if self._sizing or self._closed or new <= 0:
            return
        columns = self._rows_model.columns()
        if not 0 <= section < len(columns) - 1:     # the last column takes the room that is left
            return
        self._widths[columns[section].key] = int(new)

    def _content_width(self, column: model.Column, rows: list[int] | None = None) -> int:
        """The width COLUMN needs for its heading and its cells in ROWS (default: the first of the view).

        At most WIDTH_SAMPLE rows are measured, whatever the number of rows.
        A cell that is still being found out does not count, and one that
        could not be found out counts as its first words only: its reason
        is long by nature, and is the cell's tip.
        """
        heading = text_width(QtGui.QFontMetrics(self.view.horizontalHeader().font()),
                             column.label) + HEADER_PADDING
        wanted = max(heading, LAZY_MIN_WIDTH if column.lazy is not None else MIN_AUTO_WIDTH)
        metrics = QtGui.QFontMetrics(self.view.font())
        sample = self.table.view[:WIDTH_SAMPLE] if rows is None else rows[:WIDTH_SAMPLE]
        for at in sample:
            value = self.table.value(at, column)
            if value is model.PENDING or value is model.NOT_ASKED:
                continue
            text = "not known: ..." if isinstance(value, model.Problem) \
                else self.table.cell(at, column)
            wanted = max(wanted, text_width(metrics, text) + CELL_PADDING)
            if wanted >= MAX_AUTO_WIDTH:
                return MAX_AUTO_WIDTH
        return int(wanted)

    def _column_width(self, column: model.Column) -> int:
        chosen = self._widths.get(column.key) or column.width
        if chosen:
            return int(chosen)
        fitted = self._auto.get(column.key)
        if not fitted:
            fitted = self._content_width(column)
            if self.table.rows:             # before the rows are read: the heading's, for now
                self._auto[column.key] = fitted
        return int(fitted)

    def _apply_widths(self) -> None:
        self._sizing = True
        try:
            for index, column in enumerate(self._rows_model.columns()):
                self.view.setColumnWidth(index, self._column_width(column))
        finally:
            self._sizing = False

    def _grow_lazy(self) -> None:
        """Fit the lazy columns to the values that came, once: until the rows in view have theirs."""
        if self._closed:
            return
        in_view = self._rows_in_view()[:WIDTH_SAMPLE]
        wider = False
        self._sizing = True
        try:
            for index, column in enumerate(self._rows_model.columns()):
                key = column.key
                if column.lazy is None or key in self._grown or key in self._widths or column.width:
                    continue
                states = [self.table.lazy_state(at, key) for at in in_view]
                waiting = [s for s in states if s is model.PENDING or s is model.NOT_ASKED]
                if len(waiting) == len(states):
                    continue
                wanted = self._content_width(column, in_view)
                if wanted > self._auto.get(key, 0):
                    self._auto[key] = wanted
                    self.view.setColumnWidth(index, wanted)
                    wider = True
                if not waiting:
                    self._grown.add(key)
        finally:
            self._sizing = False
        if wider:
            self.fitted.emit()

    def wanted_width(self) -> int:
        """The width at which every column shown has its width and none is scrolled to."""
        columns = sum(self._column_width(c) for c in self._rows_model.columns())
        margins = self.layout().contentsMargins()
        bar = self.style().pixelMetric(enum(QtWidgets.QStyle, "PixelMetric", "PM_ScrollBarExtent"))
        return int(columns + 2 * self.view.frameWidth() + bar + margins.left() + margins.right() + 4)

    def sizeHint(self) -> Any:      # noqa: N802
        return QtCore.QSize(max(MIN_DIALOG_WIDTH, self.wanted_width()), DIALOG_SIZE[1])

    def set_columns(self, order: list[str], hidden: list[str] | None = None) -> None:
        """Show the columns ORDER, in that order, and hide HIDDEN."""
        self.table.set_columns(order, hidden or [])
        self._view_changed(columns=True)

    def layout_now(self) -> state.Layout:
        """The layout as it is: what `save_layout` keeps (of the widths, those a person chose)."""
        known = {c.key for c in self.spec.columns}
        return state.Layout(order=list(self.table.order), hidden=list(self.table.hidden),
                            widths={k: v for k, v in self._widths.items() if k in known},
                            sort=list(self.table.sort), filters=list(self.table.filters))

    def save_layout(self) -> str:
        """Keep the layout on this computer; "" when it was written, else why not."""
        why = state.save(self.spec.app, self.layout_now(), self._folder)
        self._layout_note = why
        return why

    # -- what is chosen ------------------------------------------------------------------

    def _selected_indexes(self) -> list[int]:
        selection = self.view.selectionModel()
        if selection is None:
            return []
        rows = sorted({index.row() for index in selection.selectedRows()})
        return [self.table.view[r] for r in rows if 0 <= r < len(self.table.view)]

    def _select_indexes(self, indexes: list[int]) -> None:
        selection = self.view.selectionModel()
        if selection is None:
            return
        selection.clearSelection()
        wanted = set(indexes)
        if not wanted:
            return
        picked = QtCore.QItemSelection()
        last = max(0, self._rows_model.columnCount() - 1)
        first_row = None
        for row, at in enumerate(self.table.view):
            if at in wanted:
                picked.select(self._rows_model.index(row, 0), self._rows_model.index(row, last))
                if first_row is None:
                    first_row = row
        flags = enum(QtCore.QItemSelectionModel, "SelectionFlag", "Select") \
            | enum(QtCore.QItemSelectionModel, "SelectionFlag", "Rows")
        selection.select(picked, flags)
        if first_row is not None:
            selection.setCurrentIndex(self._rows_model.index(first_row, 0),
                                      enum(QtCore.QItemSelectionModel, "SelectionFlag", "NoUpdate"))

    def selected_rows(self) -> list:
        """The rows chosen, as the source gave them, in the order shown."""
        return [self.table.rows[at] for at in self._selected_indexes()]

    def select_rows(self, positions: list[int]) -> None:
        """Choose the rows at these places of the view (0 is the first row shown)."""
        self._select_indexes([self.table.view[p] for p in positions
                              if 0 <= p < len(self.table.view)])
        self._update_actions()

    # -- status, actions ---------------------------------------------------------------------

    def _update_status(self) -> None:
        parts = []
        if self._problem:
            parts.append(self._problem)
            if self._as_of is not None:
                parts.append("Shown: " + self.table.describe() + " as read "
                             + self._as_of.isoformat(sep=" ", timespec="seconds"))
        elif self._as_of is None:
            parts.append("Reading...")
        else:
            parts.append(self.table.describe() + ", read "
                         + self._as_of.isoformat(sep=" ", timespec="seconds"))
        labels = {c.key: c.label for c in self.spec.columns}
        if self.table.filters:
            parts.append("Only: " + "; ".join(f.describe(labels.get(f.column))
                                               for f in self.table.filters))
        if self._note:
            parts.append(self._note)
        if self._layout_note:
            parts.append(self._layout_note[0].upper() + self._layout_note[1:])
        self.status.setText(". ".join(p.rstrip(".") for p in parts) + ".")
        self.retry_button.setVisible(bool(self._problem))
        self.clear_button.setVisible(bool(self.table.filters or self.table.text))

    def status_text(self) -> str:
        return self.status.text()

    def say(self, text: str) -> None:
        """Say TEXT in the status line (until the rows are read again)."""
        self._note = " ".join(str(text).split())
        self._update_status()

    def _update_actions(self) -> None:
        rows = self.selected_rows()
        for action in self.spec.actions:
            self.action_buttons[action.key].setEnabled(action.is_enabled(rows))
        if self.spec.tags is not None:
            self.tags_button.setEnabled(bool(rows))

    def run_action(self, key: str) -> bool:
        """Do action KEY with the rows chosen; True when it was done."""
        action = next((a for a in self.spec.actions if a.key == key), None)
        if action is None or self._closed:
            return False
        rows = self.selected_rows()
        if not action.is_enabled(rows):
            return False
        if action.run is not None:
            try:
                action.run(rows)
            except Exception as exc:        # the program's function: said, never raised
                self.say(f"{action.label} could not be done: {reason_of(exc)}")
                return False
        if action.default:
            self.chosen.emit(rows)
        return True

    def run_default(self) -> bool:
        """Do the default action with the rows chosen (Enter, a double click)."""
        action = self.spec.default_action()
        return self.run_action(action.key) if action is not None else False

    # -- dialogs over the browser -----------------------------------------------------------

    def _open(self, dialog: Any) -> None:
        """Show DIALOG over the browser without waiting for it."""
        self._dialog = dialog
        dialog.setModal(True)
        dialog.open()

    def show_message(self, title: str, text: str) -> Any:
        box = QtWidgets.QMessageBox(self)
        box.setWindowTitle(title)
        box.setText(text)
        box.setTextInteractionFlags(enum(Qt, "TextInteractionFlag", "TextSelectableByMouse"))
        self._open(box)
        return box

    def show_shortcuts(self) -> Any:
        """Show the window's shortcuts (Ctrl+?)."""
        extra = [(a.shortcut, a.label) for a in self.spec.actions if a.shortcut]
        listed = [s for s in SHORTCUTS if s[0] != "Ctrl+T" or self.spec.tags is not None]
        if self.spec.default_action() is None:
            listed = [s for s in listed if s[0] != "Enter"]
        dialog = shortcuts_dialog(self, listed + extra)
        self._open(dialog)
        return dialog

    def open_help(self) -> bool:
        """Open the help of this browser (F1); True when the web browser was opened."""
        return open_help(self, self.spec.help_topic or HELP_TOPIC)

    def open_columns(self) -> Any:
        """Choose which columns are shown, and in which order."""
        dialog = ColumnsDialog(self.spec, self.table.order, self.table.hidden, self)
        dialog.accepted.connect(lambda: self.set_columns(*dialog.result_columns()))
        self._open(dialog)
        return dialog

    def _header_menu(self, position: Any) -> None:
        section = self.view.horizontalHeader().logicalIndexAt(position)
        columns = self._rows_model.columns()
        if not 0 <= section < len(columns):
            return
        column = columns[section]
        menu = QtWidgets.QMenu(self)
        menu.addAction("Filter this column...").triggered.connect(
            lambda *_: self.open_column_filter(column.key))
        if any(f.column == column.key for f in self.table.filters):
            menu.addAction("Remove this column's filter").triggered.connect(
                lambda *_: self.set_filters([f for f in self.table.filters
                                             if f.column != column.key]))
        if len(columns) > 1:
            menu.addAction("Hide this column").triggered.connect(
                lambda *_: self.set_columns([k for k in self.table.order if k != column.key],
                                            self.table.hidden + [column.key]))
        menu.popup(self.view.horizontalHeader().mapToGlobal(position))

    def open_column_filter(self, key: str | None = None) -> Any:
        """Put a condition on column KEY (default: the column of the cell chosen)."""
        columns = self._rows_model.columns()
        if not columns:
            return None
        if key is None:
            current = self.view.currentIndex()
            key = columns[current.column()].key if current.isValid() else columns[0].key
        column = self.spec.column(key)
        if column is None:
            return None
        now = next((f for f in self.table.filters if f.column == key), None)
        dialog = FilterDialog(column, now, self)

        def apply() -> None:
            made = dialog.result_filter()
            self.set_filters([f for f in self.table.filters if f.column != key]
                             + ([made] if made is not None else []))
        dialog.accepted.connect(apply)
        self._open(dialog)
        return dialog

    def open_tags(self) -> Any:
        """Change the tags of the rows chosen (only with the spec's `tags`)."""
        tags = self.spec.tags
        if tags is None or self._closed:
            return None
        rows = self.selected_rows()
        if not rows:
            self.say("Choose the rows whose tags are to be changed.")
            return None
        if self._db is None:
            self.say("Tags cannot be changed: there is no connection to the database.")
            return None
        from . import tagmodel
        from .tags import TagDialog

        try:
            ids = [row[tags.id_key] for row in rows]
            work = tagmodel.TagWork(self._db, tags.kind, ids)
        except (KeyError, ValueError) as exc:
            if isinstance(exc, KeyError):
                self.say(f"Tags cannot be changed: a chosen row has no {tags.id_key}.")
            else:
                self.say("Tags cannot be changed: " + reason_of(exc))
            return None
        dialog = TagDialog(work, self._jobs, self)
        dialog.finished.connect(lambda *_: self.refresh() if dialog.changed else None)
        self._open(dialog)
        return dialog


class ColumnsDialog(QtWidgets.QDialog):
    """Which columns are shown, and in which order."""

    ROWS_SHOWN = 16             # columns listed without scrolling, where the screen allows

    def __init__(self, spec: model.BrowserSpec, order: list[str], hidden: list[str],
                 parent: Any = None) -> None:
        super().__init__(parent)
        self.setWindowTitle("Columns")
        self._checked = enum(Qt, "CheckState", "Checked")
        self._unchecked = enum(Qt, "CheckState", "Unchecked")
        self._role = enum(Qt, "ItemDataRole", "UserRole")
        layout = QtWidgets.QVBoxLayout(self)
        layout.addWidget(QtWidgets.QLabel("Tick the columns to show. Move a column up to show it "
                                          "further left.", self))
        self.list = QtWidgets.QListWidget(self)
        labels = {c.key: c.label for c in spec.columns}
        for key in list(order) + [k for k in hidden if k not in order]:
            if key not in labels:
                continue
            item = QtWidgets.QListWidgetItem(labels[key], self.list)
            item.setData(self._role, key)
            item.setFlags(item.flags() | enum(Qt, "ItemFlag", "ItemIsUserCheckable"))
            item.setCheckState(self._checked if key in order else self._unchecked)
        if self.list.count():
            self.list.setCurrentRow(0)
        layout.addWidget(self.list, 1)
        row = QtWidgets.QHBoxLayout()
        self.up_button = padded(QtWidgets.QPushButton("Move up", self))
        self.down_button = padded(QtWidgets.QPushButton("Move down", self))
        self.up_button.clicked.connect(lambda *_: self.move(-1))
        self.down_button.clicked.connect(lambda *_: self.move(1))
        row.addWidget(self.up_button)
        row.addWidget(self.down_button)
        row.addStretch(1)
        self.help_button = help_button(self, HELP_TOPIC)
        self.ok_button = padded(QtWidgets.QPushButton("OK", self))
        self.cancel_button = padded(QtWidgets.QPushButton("Cancel", self))
        self.ok_button.setDefault(True)
        self.ok_button.clicked.connect(lambda *_: self.accept())
        self.cancel_button.clicked.connect(lambda *_: self.reject())
        row.addWidget(self.help_button)
        row.addWidget(self.ok_button)
        row.addWidget(self.cancel_button)
        layout.addLayout(row)
        for keys, step in (("Ctrl+Up", -1), ("Ctrl+Down", 1)):
            made = QtGui.QShortcut(QtGui.QKeySequence(keys), self)
            made.activated.connect(lambda s=step: self.move(s))
        # Tall enough for its columns, up to ROWS_SHOWN of them, and the screen;
        # a person can make it any size.
        line = self.list.sizeHintForRow(0) if self.list.count() else 0
        if line <= 0:
            line = self.list.fontMetrics().height() + 6
        frame = 2 * self.list.frameWidth()
        self.list.setMinimumHeight(4 * line + frame)
        shown = min(max(self.list.count(), 6), self.ROWS_SHOWN)
        hint = self.sizeHint()
        around = max(0, hint.height() - self.list.sizeHint().height())
        _, tallest = available_size(parent if parent is not None else self)
        self.resize(max(hint.width(), 380),
                    min(around + shown * line + frame, int(tallest * SCREEN_SHARE)))
        self.setSizeGripEnabled(True)

    def move(self, step: int) -> None:
        """Move the column chosen one place up (-1) or down (1)."""
        at = self.list.currentRow()
        to = at + step
        if at < 0 or not 0 <= to < self.list.count():
            return
        item = self.list.takeItem(at)
        self.list.insertItem(to, item)
        self.list.setCurrentRow(to)

    def set_shown(self, key: str, shown: bool) -> None:
        for i in range(self.list.count()):
            item = self.list.item(i)
            if item.data(self._role) == key:
                item.setCheckState(self._checked if shown else self._unchecked)

    def result_columns(self) -> tuple[list[str], list[str]]:
        """(the columns to show, in order; the columns to hide)."""
        shown, hidden = [], []
        for i in range(self.list.count()):
            item = self.list.item(i)
            (shown if item.checkState() == self._checked else hidden).append(item.data(self._role))
        return shown, hidden


class FilterDialog(QtWidgets.QDialog):
    """A condition on one column: it holds some text, is a value, or lies between two."""

    OPS = [("contains", "contains"), ("equals", "is"), ("between", "is from ... to ...")]

    def __init__(self, column: model.Column, now: model.Filter | None = None,
                 parent: Any = None) -> None:
        super().__init__(parent)
        self.column = column
        self.setWindowTitle("Filter: " + column.label)
        layout = QtWidgets.QVBoxLayout(self)
        form = QtWidgets.QFormLayout()
        self.op_box = QtWidgets.QComboBox(self)
        for _, label in self.OPS:
            self.op_box.addItem(label)
        self.value_line = QtWidgets.QLineEdit(self)
        self.low_line = QtWidgets.QLineEdit(self)
        self.high_line = QtWidgets.QLineEdit(self)
        self.low_line.setPlaceholderText("a number, 2026-07-02, or 2026-07-02 14:30")
        self.high_line.setPlaceholderText("leave empty for no upper bound")
        form.addRow(column.label, self.op_box)
        form.addRow("Value", self.value_line)
        form.addRow("From", self.low_line)
        form.addRow("To", self.high_line)
        layout.addLayout(form)
        self.note = QtWidgets.QLabel("", self)
        self.note.setWordWrap(True)
        layout.addWidget(self.note)
        row = QtWidgets.QHBoxLayout()
        self.help_button = help_button(self, HELP_TOPIC)
        row.addWidget(self.help_button)
        row.addStretch(1)
        self.ok_button = padded(QtWidgets.QPushButton("OK", self))
        self.remove_button = padded(QtWidgets.QPushButton("No filter", self))
        self.cancel_button = padded(QtWidgets.QPushButton("Cancel", self))
        self.ok_button.setDefault(True)
        self.ok_button.clicked.connect(lambda *_: self._try_accept())
        self.remove_button.clicked.connect(lambda *_: self._remove())
        self.cancel_button.clicked.connect(lambda *_: self.reject())
        for button in (self.ok_button, self.remove_button, self.cancel_button):
            row.addWidget(button)
        layout.addLayout(row)
        self.op_box.currentIndexChanged.connect(lambda *_: self._op_changed())
        self._made: model.Filter | None = None
        if now is not None:
            self.op_box.setCurrentIndex([op for op, _ in self.OPS].index(now.op))
            if now.op == "between":
                self.low_line.setText("" if now.low is None else model.cell_text(now.low))
                self.high_line.setText("" if now.high is None else model.cell_text(now.high))
            else:
                self.value_line.setText(model.cell_text(now.value))
        self._op_changed()

    def op(self) -> str:
        return self.OPS[self.op_box.currentIndex()][0]

    def set_op(self, op: str) -> None:
        self.op_box.setCurrentIndex([o for o, _ in self.OPS].index(op))

    def _op_changed(self) -> None:
        between = self.op() == "between"
        self.value_line.setEnabled(not between)
        self.low_line.setEnabled(between)
        self.high_line.setEnabled(between)

    def _remove(self) -> None:
        self._made = None
        self.accept()

    def _try_accept(self) -> None:
        try:
            op = self.op()
            if op == "between":
                low = model.parse_value(self.low_line.text())
                high = model.parse_value(self.high_line.text())
                self._made = model.Filter(self.column.key, "between", low=low, high=high)
            elif op == "contains":
                text = self.value_line.text().strip()
                self._made = model.Filter(self.column.key, "contains", value=text) if text else None
            else:
                value = model.parse_value(self.value_line.text())
                self._made = model.Filter(self.column.key, "equals", value=value) \
                    if value is not None else None
        except model.SpecError as exc:
            self.note.setText(str(exc))
            return
        self.accept()

    def result_filter(self) -> model.Filter | None:
        """The condition made, or None for no condition on the column."""
        return self._made


class Browser(QtWidgets.QDialog):
    """A browser, as a dialog.

        chosen = Browser(spec, db=db).run()             # a client that is open
        chosen = Browser(spec, connect=connect).run()   # connected off the window's thread

    `run()` shows it and waits; it returns the rows the default action was
    done with, or [] when the window was closed. `widget` is the
    `BrowserWidget` inside.
    """

    def __init__(self, spec: model.BrowserSpec, db: Any = None,
                 connect: Callable[[], Any] | None = None, parent: Any = None, *,
                 folder: Any = None) -> None:
        super().__init__(parent)
        self.setWindowTitle(spec.title)
        widest, tallest = available_size(parent if parent is not None else self)
        self._fit = True                # until the program or a person gives it a size
        self._fitted = False            # it was fitted to the columns of the rows first read
        self._shown_size: Any = None
        QtWidgets.QDialog.resize(self, min(DIALOG_SIZE[0], int(widest * SCREEN_SHARE)),
                                 min(DIALOG_SIZE[1], int(tallest * SCREEN_SHARE)))
        self.setSizeGripEnabled(True)
        self._rows: list = []
        layout = QtWidgets.QVBoxLayout(self)
        layout.setContentsMargins(0, 0, 0, 0)
        self.widget = BrowserWidget(spec, db, connect, self, folder=folder)
        layout.addWidget(self.widget)
        self.widget.chosen.connect(self._chosen)
        self.widget.loaded.connect(self._fit_to_rows)
        self.widget.fitted.connect(self._fit_to_columns)
        self.widget.filter_line.setFocus()

    # -- its size ---------------------------------------------------------------
    #
    # Once its rows are read, the window is as wide as its columns, where the
    # screen allows, so that no column is scrolled to; and once more when a
    # lazy column was fitted to its first values. A size the program or a
    # person gave it is left alone.

    def resize(self, *args: Any) -> None:
        self._fit = False
        super().resize(*args)

    def setGeometry(self, *args: Any) -> None:      # noqa: N802
        self._fit = False
        super().setGeometry(*args)

    def showEvent(self, event: Any) -> None:        # noqa: N802
        super().showEvent(event)
        if self._shown_size is None:
            self._shown_size = self.size()

    def resizeEvent(self, event: Any) -> None:      # noqa: N802
        super().resizeEvent(event)
        if self._shown_size is not None and event.spontaneous() \
                and event.size() != self._shown_size:
            self._fit = False           # a person, or the window manager, gave it this size

    def _fit_to_rows(self) -> None:
        """The rows were read: fit the window to their columns, the first time there are rows."""
        if self._fit and not self._fitted and self.widget.table.rows:
            self._fitted = True
            self._fit_to_columns()

    def _fit_to_columns(self) -> None:
        if not self._fit or not self._fitted or self.isMaximized() or self.isFullScreen():
            return
        widest, tallest = available_size(self)
        width = min(max(self.widget.wanted_width(), MIN_DIALOG_WIDTH), int(widest * SCREEN_SHARE))
        height = min(self.height(), int(tallest * SCREEN_SHARE))
        QtWidgets.QDialog.resize(self, width, height)
        self._shown_size = self.size() if self._shown_size is not None else None

    def _chosen(self, rows: Any) -> None:
        self._rows = list(rows)
        self.accept()

    def done(self, result: int) -> None:
        self.widget.shutdown()
        super().done(result)

    def closeEvent(self, event: Any) -> None:       # noqa: N802
        self.widget.shutdown()
        super().closeEvent(event)

    def selected_rows(self) -> list:
        """The rows chosen now."""
        return self.widget.selected_rows()

    def chosen_rows(self) -> list:
        """The rows the default action was done with ([] when it was not done)."""
        return list(self._rows)

    def run(self) -> list:
        """Show the browser and wait; the rows the default action was done with, or []."""
        run_dialog(self)
        return self.chosen_rows()
