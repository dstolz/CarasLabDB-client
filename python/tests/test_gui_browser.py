"""caraslabdb.gui's browser window, with a made-up source and no database.

Run without a display (the offscreen platform). Each test makes its own
window, keeps its layout in a folder of its own, and shuts the window down.
"""

import datetime
import decimal
import json
import threading

import pytest

from gui_helpers import Gate, app, cells, headers, idle, press, pump, shortcut_keys

from caraslabdb.gui import Action, Browser, BrowserSpec, BrowserWidget, Column, Filter, Problem
from caraslabdb.gui import browser as B
from caraslabdb.gui import help as H
from caraslabdb.gui import state as S

D = decimal.Decimal
EST = datetime.timezone(datetime.timedelta(hours=-5))


def rows():
    return [
        {"session_id": "a1", "subject_id": "SUBJ-ID-0123", "label": "s2", "weight_g": D("71.90"),
         "started_at": datetime.datetime(2026, 7, 2, 10, 0, tzinfo=EST)},
        {"session_id": "b2", "subject_id": "SUBJ-ID-0123", "label": "s1", "weight_g": D("72"),
         "started_at": datetime.datetime(2026, 7, 1, 9, 30, tzinfo=EST)},
        {"session_id": "c3", "subject_id": "SUBJ-ID-0123", "label": "s10", "weight_g": None,
         "started_at": None},
    ]


COLUMNS = [Column("subject_id", "Subject"), Column("label", "Session"),
           Column("weight_g", "Weight (g)", align="right"), Column("started_at", "Started")]


def spec(source=None, columns=None, **more):
    args = dict(app="test_browser", title="Sessions", source=source or (lambda db: rows()),
                columns=COLUMNS if columns is None else columns, row_key="session_id")
    args.update(more)
    return BrowserSpec(**args)


@pytest.fixture()
def made(tmp_path):
    """make(spec, **kwargs) -> a BrowserWidget whose rows were read; all are shut down afterwards."""
    app()
    widgets = []

    def make(given=None, wait=True, **kwargs):
        kwargs.setdefault("folder", tmp_path)
        widget = BrowserWidget(given or spec(), **kwargs)
        widgets.append(widget)
        widget.resize(900, 500)
        widget.show()
        if wait:
            assert pump(lambda: widget.refresh_button.isEnabled() and "Reading" not in
                        widget.status_text()), widget.status_text()
        return widget

    yield make
    for widget in widgets:
        widget.shutdown()
        widget.close()
        widget.deleteLater()
    pump()


def wait_lazy(widget):
    assert pump(lambda: not widget.lazy_pending()), "the lazy cells never came"


# ---------------------------------------------------------------------------
# Rows, cells, status
# ---------------------------------------------------------------------------

def test_the_rows_appear_as_they_were_read(made):
    seen = []

    def source(db):
        seen.append((db, threading.current_thread() is threading.main_thread()))
        return rows()

    widget = made(spec(source), db="the client")
    assert seen == [("the client", False)]                   # off the window's thread
    assert headers(widget) == ["Subject", "Session", "Weight (g)", "Started"]
    assert cells(widget, 1) == ["s2", "s1", "s10"]
    assert cells(widget, 2) == ["71.90", "72", ""]           # every digit; no value is no value
    assert cells(widget, 3) == ["2026-07-02 10:00:00-05:00", "2026-07-01 09:30:00-05:00", ""]
    assert widget.status_text().startswith("3 rows, read ")
    assert not widget.retry_button.isVisible() and not widget.clear_button.isVisible()
    assert not widget.tags_button.isVisible()                # the spec names no tags


def test_a_source_that_needs_no_database_is_called_with_none(made):
    got = []
    made(spec(lambda db: got.append(db) or rows()))
    assert got == [None]


# ---------------------------------------------------------------------------
# Filter and sort
# ---------------------------------------------------------------------------

def test_typing_filters_after_a_pause_and_enter_at_once(made):
    widget = made()
    widget.filter_line.setText("s1")
    assert cells(widget, 1) == ["s2", "s1", "s10"]           # not at each key
    assert pump(lambda: cells(widget, 1) == ["s1", "s10"], timeout=3)
    assert "2 of 3 rows" in widget.status_text() and widget.clear_button.isVisible()
    widget.filter_line.setText("s10 0123")
    widget.filter_line.returnPressed.emit()
    assert cells(widget, 1) == ["s10"]                       # Enter: at once
    widget.clear_button.click()
    assert cells(widget, 1) == ["s2", "s1", "s10"] and widget.filter_line.text() == ""
    assert not widget.clear_button.isVisible()
    idle(0.3)
    assert cells(widget, 1) == ["s2", "s1", "s10"]           # no late filter of the text cleared


def test_a_click_on_a_heading_sorts_and_again_the_other_way(made):
    widget = made()
    widget._header_clicked(2)
    assert cells(widget, 2) == ["71.90", "72", ""]
    assert widget.view.horizontalHeader().sortIndicatorSection() == 2
    widget._header_clicked(2)
    assert cells(widget, 2) == ["72", "71.90", ""]           # no value last, both ways
    widget.sort_by("label")
    assert cells(widget, 1) == ["s1", "s10", "s2"]
    widget.sort_by("subject_id")
    widget.sort_by("started_at", add=True)                   # Shift+click: after the first
    assert cells(widget, 1) == ["s1", "s2", "s10"]
    widget.sort_by("no_such_column")
    assert cells(widget, 1) == ["s1", "s2", "s10"]


def test_a_condition_on_a_column_is_made_in_its_dialog(made):
    widget = made()
    dialog = widget.open_column_filter("weight_g")
    assert dialog.windowTitle() == "Filter: Weight (g)"
    dialog.set_op("between")
    dialog.low_line.setText("71.9")
    dialog.high_line.setText("yesterday")
    dialog.ok_button.click()
    assert dialog.isVisible() and "numbers, dates and times" in dialog.note.text()
    dialog.high_line.setText("71.95")
    dialog.ok_button.click()
    assert pump(lambda: cells(widget, 1) == ["s2"])
    assert "Only: Weight (g) from 71.9 to 71.95" in widget.status_text()
    again = widget.open_column_filter("weight_g")            # shows the condition in use
    assert again.op() == "between" and again.low_line.text() == "71.9"
    again.remove_button.click()
    assert pump(lambda: len(cells(widget, 1)) == 3)
    widget.set_filters([Filter("label", "contains", value="S1"),
                        Filter("gone", "contains", value="x")])
    assert cells(widget, 1) == ["s1", "s10"] and len(widget.table.filters) == 1


# ---------------------------------------------------------------------------
# Lazy cells
# ---------------------------------------------------------------------------

def test_a_lazy_cell_is_pending_then_its_value_or_its_reason(made):
    gate = Gate(lambda row: Problem("the file is not there") if row["label"] == "s1"
                else None if row["label"] == "s10" else 12)
    lazy = Column("units", "Units", lazy=gate, align="right")
    widget = made(spec(columns=COLUMNS + [lazy]))
    assert pump(gate.entered.is_set)
    assert cells(widget, 4) == ["...", "...", "..."]         # never 0, never blank
    gate.open()
    wait_lazy(widget)
    assert cells(widget, 4) == ["12", "not known: the file is not there", ""]
    model = widget.view.model()
    tip = model.data(model.index(1, 4), B.enum(B.Qt, "ItemDataRole", "ToolTipRole"))
    assert tip == "This value could not be found out: the file is not there"
    assert gate.calls == 3
    # off the window's thread, and a function that raises is a reason, not an error
    where = []

    def raising(row):
        where.append(threading.current_thread() is threading.main_thread())
        raise OSError("share not mounted")
    other = made(spec(columns=[Column("label", "Session"), Column("n", "N", lazy=raising)]))
    wait_lazy(other)
    assert cells(other, 1) == ["not known: share not mounted"] * 3 and where == [False] * 3


def test_lazy_cells_are_asked_for_the_rows_in_view_only(made):
    asked = []
    many = [{"session_id": str(i), "label": f"s{i}"} for i in range(5000)]
    widget = made(spec(lambda db: many, [Column("label", "Session"),
                                         Column("n", "N", lazy=lambda row: asked.append(1) or 1)]))
    wait_lazy(widget)
    first = len(asked)
    assert 0 < first < 200                                   # the rows on screen, not 5000
    widget.view.scrollToBottom()
    wait_lazy(widget)
    assert first < len(asked) < 400
    assert cells(widget, 1)[-1] == "1" and cells(widget, 1)[2500] == "..."
    before = len(asked)
    widget.refresh()                                         # read again: asked again
    assert pump(lambda: len(asked) > before)
    wait_lazy(widget)


def test_what_was_asked_for_rows_scrolled_away_is_not_worked_out(made):
    gate = Gate(1)
    asked = []

    def lazy(row):
        asked.append(row["label"])
        return gate()
    many = [{"session_id": str(i), "label": f"s{i}"} for i in range(5000)]
    widget = made(spec(lambda db: many, [Column("label", "Session"), Column("n", "N", lazy=lazy)]))
    assert pump(gate.entered.is_set)                         # the first cell is being found out
    assert pump(lambda: not widget._lazy_timer.isActive())
    queued = len(widget._asked)
    assert queued > 5
    widget.view.scrollToBottom()                             # the rows asked for are out of view
    assert pump(lambda: not widget._lazy_timer.isActive())
    gate.open()
    wait_lazy(widget)
    assert asked[0] == "s0" and "s1" not in asked            # only the one that had begun
    assert cells(widget, 1)[-1] == "1" and cells(widget, 1)[1] == "..."
    widget.view.scrollToTop()                                # seen again: asked again
    wait_lazy(widget)
    assert cells(widget, 1)[1] == "1" and widget._asked == {}


def test_lazy_cells_with_threads_of_their_own(made):
    names = set()

    def lazy(row):
        names.add(threading.current_thread().name.rsplit("_", 1)[0])
        return row["label"].upper()
    widget = made(spec(columns=[Column("label", "Session"), Column("up", "Upper", lazy=lazy)],
                       lazy_workers=3))
    wait_lazy(widget)
    assert cells(widget, 1) == ["S2", "S1", "S10"] and names == {"caraslabdb-browser-lazy"}


# ---------------------------------------------------------------------------
# Actions
# ---------------------------------------------------------------------------

def test_an_action_is_enabled_by_the_rows_chosen_and_run_with_them(made):
    opened, noted = [], []
    actions = [Action("open", "Open", run=opened.append, default=True, shortcut="Ctrl+O"),
               Action("note", "Note", run=noted.append, enabled=lambda chosen: len(chosen) == 2)]
    widget = made(spec(actions=actions))
    chosen = []
    widget.chosen.connect(chosen.append)
    assert not widget.action_buttons["open"].isEnabled()
    assert not widget.run_default() and opened == []         # nothing chosen: nothing done
    widget.select_rows([1])
    assert widget.action_buttons["open"].isEnabled()
    assert not widget.action_buttons["note"].isEnabled()
    assert [r["label"] for r in widget.selected_rows()] == ["s1"]
    press(widget.view, "Key_Return")                         # Enter: the default action
    assert [r["label"] for r in opened[0]] == ["s1"] and chosen == [opened[0]]
    widget.select_rows([0, 2])
    widget.action_buttons["note"].click()
    assert [r["label"] for r in noted[0]] == ["s2", "s10"] and len(chosen) == 1
    widget.view.doubleClicked.emit(widget.view.model().index(0, 0))
    assert len(opened) == 2
    assert "Ctrl+O" in shortcut_keys(widget)


def test_an_action_that_fails_is_said_and_never_raised(made):
    def broken(chosen):
        raise RuntimeError("the folder is not mounted")
    widget = made(spec(actions=[Action("open", "Open", run=broken, default=True)]))
    chosen = []
    widget.chosen.connect(chosen.append)
    widget.select_rows([0])
    assert widget.run_default() is False
    assert "Open could not be done: the folder is not mounted" in widget.status_text()
    assert chosen == []                                      # not done: nothing was chosen


def test_the_dialog_returns_the_rows_of_the_default_action_or_none(tmp_path):
    app()
    dialog = Browser(spec(actions=[Action("choose", "Choose", default=True)]), folder=tmp_path)
    assert dialog.windowTitle() == "Sessions"

    def choose():
        if not dialog.widget.refresh_button.isEnabled():
            B.QtCore.QTimer.singleShot(10, choose)
            return
        dialog.widget.select_rows([2])
        dialog.widget.run_default()
    B.QtCore.QTimer.singleShot(10, choose)
    assert [r["label"] for r in dialog.run()] == ["s10"]
    assert not dialog.isVisible()

    closed = Browser(spec(actions=[Action("choose", "Choose", default=True)]), folder=tmp_path)
    B.QtCore.QTimer.singleShot(50, closed.reject)
    assert closed.run() == [] and closed.chosen_rows() == []
    closed.deleteLater()
    dialog.deleteLater()
    pump()


# ---------------------------------------------------------------------------
# Columns and the layout
# ---------------------------------------------------------------------------

def test_columns_are_chosen_and_ordered_in_their_dialog(made):
    widget = made()
    dialog = widget.open_columns()
    assert [dialog.list.item(i).text() for i in range(dialog.list.count())] == \
        ["Subject", "Session", "Weight (g)", "Started"]
    dialog.set_shown("weight_g", False)
    dialog.list.setCurrentRow(3)
    dialog.move(-1)
    dialog.move(-1)
    dialog.move(-1)
    dialog.move(-1)                                          # already first: stays
    dialog.ok_button.click()
    assert pump(lambda: headers(widget) == ["Started", "Subject", "Session"])
    assert widget.table.hidden == ["weight_g"]
    cancelled = widget.open_columns()
    cancelled.set_shown("label", False)
    cancelled.cancel_button.click()
    pump()
    assert headers(widget) == ["Started", "Subject", "Session"]


def test_the_layout_a_person_leaves_is_there_the_next_time(made, tmp_path):
    widget = made()
    widget.set_columns(["label", "weight_g", "subject_id"], ["started_at"])
    widget.view.setColumnWidth(0, 233)
    widget.sort_by("weight_g")
    widget.sort_by("weight_g")
    widget.set_filters([Filter("subject_id", "contains", value="0123")])
    widget.filter_line.setText("typed text is not kept")
    widget.shutdown()
    kept = json.loads((tmp_path / "python" / "gui" / "test_browser.json").read_text("utf-8"))
    assert kept["order"] == ["label", "weight_g", "subject_id"] and kept["hidden"] == ["started_at"]
    assert kept["widths"]["label"] == 233 and kept["sort"] == [["weight_g", True]]

    again = made()
    assert headers(again) == ["Session", "Weight (g)", "Subject"]
    assert again.view.columnWidth(0) == 233
    assert cells(again, 1) == ["72", "71.90", ""]
    assert "Only: Subject contains 0123" in again.status_text()
    assert again.filter_line.text() == ""
    # a program that added a column since shows it; one it dropped is forgotten
    newer = made(spec(columns=[Column("label", "Session"), Column("rig", "Rig")]))
    assert headers(newer) == ["Session", "Rig"] and newer.table.filters == []


def test_a_layout_that_cannot_be_read_is_said_and_the_browser_starts_as_described(made, tmp_path):
    file = S.layout_file("test_browser", tmp_path)
    file.parent.mkdir(parents=True)
    file.write_text("{ damaged", encoding="utf-8")
    widget = made()
    assert headers(widget) == ["Subject", "Session", "Weight (g)", "Started"]
    assert cells(widget, 1) == ["s2", "s1", "s10"]
    assert "The saved layout was not used: " in widget.status_text()
    assert file.read_text(encoding="utf-8") == "{ damaged"   # left alone while the window is open
    blocked = tmp_path / "blocked"
    blocked.write_text("a file where the folder would be", encoding="utf-8")
    other = made(folder=blocked)
    assert other.save_layout().startswith("the layout was not saved: ")
    other._update_status()
    assert "The layout was not saved: " in other.status_text()


def test_the_rows_chosen_stay_chosen_when_the_rows_are_read_again(made):
    order = [rows(), list(reversed(rows()))]
    widget = made(spec(lambda db: order.pop(0)))
    widget.select_rows([0, 2])
    assert [r["label"] for r in widget.selected_rows()] == ["s2", "s10"]
    widget.refresh_button.click()
    assert pump(lambda: cells(widget, 1) == ["s10", "s1", "s2"])
    assert sorted(r["label"] for r in widget.selected_rows()) == ["s10", "s2"]
    widget.sort_by("label")                                  # and when the view is sorted
    assert sorted(r["label"] for r in widget.selected_rows()) == ["s10", "s2"]


# ---------------------------------------------------------------------------
# Nothing waits for the database, and nothing fails because of it
# ---------------------------------------------------------------------------

def test_a_source_that_fails_is_said_and_retry_reads_again(made):
    answers = [RuntimeError("relation does not answer"), None]

    def source(db):
        answer = answers.pop(0)
        if answer is not None:
            raise answer
        return rows()
    widget = made(spec(source))
    assert "The rows could not be read: relation does not answer" in widget.status_text()
    assert widget.retry_button.isVisible() and cells(widget, 1) == []
    widget.retry_button.click()
    assert pump(lambda: cells(widget, 1) == ["s2", "s1", "s10"])
    assert not widget.retry_button.isVisible() and "could not" not in widget.status_text()


def test_a_database_that_cannot_be_reached_is_said_with_retry(made):
    tries = []

    def connect():
        tries.append(threading.current_thread() is threading.main_thread())
        if len(tries) == 1:
            raise ConnectionError("connection to server at dbhost.example failed")
        return "the client"
    got = []
    widget = made(spec(lambda db: got.append(db) or rows()), connect=connect)
    assert widget.status_text().startswith(
        "Database not reachable: connection to server at dbhost.example failed")
    assert widget.retry_button.isVisible() and got == []
    widget.retry_button.click()
    assert pump(lambda: len(cells(widget, 1)) == 3)
    assert got == ["the client"] and tries == [False, False]  # never in the window's thread
    widget.refresh()
    assert pump(lambda: len(got) == 2)
    assert len(tries) == 2                                   # connected once: the client is kept


def test_rows_that_are_no_dicts_are_refused_as_a_failed_read(made):
    widget = made(spec(lambda db: [("a", "tuple")]))
    assert "The rows could not be read: the source gave a row that is not a dict" in \
        widget.status_text()


def test_the_window_stays_free_while_the_rows_are_read(made):
    gate = Gate(rows)
    widget = made(spec(lambda db: gate()), wait=False)
    assert pump(gate.entered.is_set)
    assert widget.status_text() == "Reading..." and not widget.refresh_button.isEnabled()
    widget.filter_line.setText("typed meanwhile")            # the window answers
    pump()
    gate.open()
    assert pump(lambda: widget.refresh_button.isEnabled())
    assert len(widget.table.rows) == 3


def test_an_answer_that_comes_after_the_window_closed_is_dropped(made):
    gate = Gate(rows)
    lazy_gate = Gate(7)
    widget = made(spec(lambda db: gate()), wait=False)
    assert pump(gate.entered.is_set)
    widget.shutdown()
    status = widget.status_text()
    gate.open()
    idle(0.2)
    assert widget.table.rows == [] and widget.status_text() == status

    other = made(spec(columns=[Column("label", "Session"), Column("n", "N", lazy=lazy_gate)]))
    assert pump(lazy_gate.entered.is_set)
    other.shutdown()
    lazy_gate.open()
    idle(0.2)
    assert cells(other, 1) == ["...", "...", "..."]
    other.shutdown()                                         # twice is once


def test_only_the_newest_read_is_taken(made):
    first, second = Gate(lambda: rows()[:1]), Gate(rows)
    gates = [first, second]
    widget = made(spec(lambda db: gates.pop(0)()), wait=False)
    assert pump(first.entered.is_set)
    widget.refresh()                                         # asked again before the first came
    first.open()
    assert pump(second.entered.is_set)
    assert widget.table.rows == []                           # the first answer was not taken
    second.open()
    assert pump(lambda: len(widget.table.rows) == 3)


# ---------------------------------------------------------------------------
# How wide the columns and the windows are
# ---------------------------------------------------------------------------

def widths(widget):
    return {c.key: widget.view.columnWidth(i)
            for i, c in enumerate(widget.view.model().columns())}


def needed(widget, text):
    """The width TEXT needs in a cell of WIDGET's table."""
    return B.text_width(B.QtGui.QFontMetrics(widget.view.font()), text)


def test_a_column_is_as_wide_as_what_it_shows_up_to_a_cap(made, tmp_path):
    long_text = "a remark that goes on and on " * 12
    stamp = datetime.datetime(2026, 12, 10, 14, 12, 1, 123456, tzinfo=EST)

    def source(db):
        return [{"session_id": "a1", "subject_id": "SUBJ-ID-0123", "stamp": stamp,
                 "remark": long_text, "fixed": "x" * 60, "last": "z"},
                {"session_id": "b2", "subject_id": "SUBJ-ID-0124", "stamp": None,
                 "remark": "", "fixed": "", "last": "z"}]
    columns = [Column("subject_id", "Subject"), Column("stamp", "Recorded"),
               Column("remark", "Remark"), Column("fixed", "Fixed by the program", width=77),
               Column("last", "Last")]
    widget = made(spec(source, columns))
    got = widths(widget)
    # nothing of a time is cut off, and a short column is not 150 px wide for nothing
    assert got["stamp"] >= needed(widget, "2026-12-10 14:12:01.123456-05:00")
    assert needed(widget, "SUBJ-ID-0123") <= got["subject_id"] < 150
    assert got["remark"] == B.MAX_AUTO_WIDTH                 # capped: the cell's tip has the rest
    assert got["fixed"] == 77                                # the program's width is not overridden
    # rows read again do not move the columns about
    before = dict(got)
    widget.refresh()
    assert pump(lambda: widget.refresh_button.isEnabled())
    assert widths(widget) == before
    # a width a person drags is kept, through a read and for the next time; the others are not
    widget.view.horizontalHeader().resizeSection(1, 91)
    widget.refresh()
    assert pump(lambda: widget.refresh_button.isEnabled())
    assert widths(widget)["stamp"] == 91
    widget.shutdown()
    kept = json.loads((tmp_path / "python" / "gui" / "test_browser.json").read_text("utf-8"))
    assert kept["widths"] == {"stamp": 91}
    again = made(spec(source, columns))
    assert widths(again)["stamp"] == 91 and widths(again)["remark"] == B.MAX_AUTO_WIDTH


def test_the_width_of_a_column_is_taken_from_a_bounded_number_of_rows(made):
    looked = []

    def text(value):
        looked.append(value)
        return str(value)

    def source(db):
        return [{"session_id": str(i), "n": i} for i in range(5000)]
    widget = made(spec(source, [Column("n", "N", text=text), Column("m", "M")]))
    assert len(widget.table.view) == 5000
    assert max(looked) < B.WIDTH_SAMPLE + 200                # the sample and the rows in view
    assert widths(widget)["n"] >= needed(widget, "199")


def test_a_lazy_column_starts_at_its_heading_and_is_fitted_once_to_its_first_values(made):
    gate = Gate(lambda row: Problem("the storage root nas-other is not mapped on this computer, "
                                    "and that is a long thing to say") if row["label"] == "s1"
                else "a value that is wider than its heading")
    lazy = Column("found", "Found", lazy=gate)
    widget = made(spec(columns=COLUMNS + [lazy, Column("last", "Last")]))
    assert pump(gate.entered.is_set)
    first = widths(widget)["found"]
    assert B.LAZY_MIN_WIDTH <= first < 150
    gate.open()
    wait_lazy(widget)
    assert pump(lambda: widths(widget)["found"] > first)
    fitted = widths(widget)["found"]
    assert needed(widget, "a value that is wider than its heading") <= fitted <= B.MAX_AUTO_WIDTH
    # the reason of a cell that could not be found out does not widen its column: it is the tip
    assert fitted < needed(widget, "not known: the storage root nas-other is not mapped on this "
                                   "computer, and that is a long thing to say")
    model = widget.view.model()
    tip = model.data(model.index(1, 4), B.enum(B.Qt, "ItemDataRole", "ToolTipRole"))
    assert tip.endswith("and that is a long thing to say")
    # once: values that come later, for other rows, leave the column as it is
    assert "found" in widget._grown
    widget.table.set_lazy(0, "found", "x" * 300)
    widget._grow_lazy()
    assert widths(widget)["found"] == fitted


def test_a_cell_says_all_of_its_text_as_its_tip(made):
    long_text = "the whole text of a cell, of which a narrow column shows only the beginning"

    def source(db):
        return [{"session_id": "a1", "note": long_text, "none": None}]
    widget = made(spec(source, [Column("note", "Note", width=40), Column("none", "Nothing")]))
    model = widget.view.model()
    tip = B.enum(B.Qt, "ItemDataRole", "ToolTipRole")
    assert model.data(model.index(0, 0), tip) == long_text
    assert model.data(model.index(0, 1), tip) is None        # no value: no tip
    horizontal = B.enum(B.Qt, "Orientation", "Horizontal")
    assert model.headerData(0, horizontal, tip) == "Note"


def test_the_dialog_is_as_wide_as_its_columns_where_the_screen_allows(tmp_path, monkeypatch):
    app()
    made_dialogs = []

    def opened(screen, **more):
        monkeypatch.setattr(B, "available_size", lambda widget=None: screen)
        dialog = Browser(spec(), folder=tmp_path / str(len(made_dialogs)), **more)
        made_dialogs.append(dialog)
        return dialog

    try:
        wide = opened((4000, 3000))
        assert (wide.width(), wide.height()) == B.DIALOG_SIZE
        wide.show()
        assert pump(lambda: wide.widget.refresh_button.isEnabled())
        # four short columns: no wider than they need, and never narrower than the least width
        assert wide.width() == max(B.MIN_DIALOG_WIDTH, wide.widget.wanted_width())
        assert wide.widget.view.horizontalScrollBar().maximum() == 0

        many = [Column("c%d" % i, "Column %d" % i, width=300) for i in range(12)]
        small = opened((700, 500))
        assert small.width() <= 700 and small.height() <= 500        # also before its rows
        small.close()
        cramped = Browser(spec(columns=many), folder=tmp_path / "cramped")
        made_dialogs.append(cramped)
        cramped.show()
        assert pump(lambda: cramped.widget.refresh_button.isEnabled())
        assert cramped.widget.wanted_width() > 3600
        assert cramped.width() == int(700 * B.SCREEN_SHARE) and cramped.height() <= 500

        # a size the program gave is the program's
        monkeypatch.setattr(B, "available_size", lambda widget=None: (4000, 3000))
        sized = Browser(spec(columns=many), folder=tmp_path / "sized")
        made_dialogs.append(sized)
        sized.resize(1111, 444)
        sized.show()
        assert pump(lambda: sized.widget.refresh_button.isEnabled())
        assert (sized.width(), sized.height()) == (1111, 444)
    finally:
        for dialog in made_dialogs:
            dialog.close()
            dialog.deleteLater()
        pump()


def test_the_columns_dialog_shows_its_columns_without_scrolling(made, monkeypatch):
    monkeypatch.setattr(B, "available_size", lambda widget=None: (1920, 1080))
    twelve = [Column("c%d" % i, "Column %d" % i) for i in range(12)]
    widget = made(spec(lambda db: [], twelve))
    dialog = widget.open_columns()
    pump()
    assert dialog.list.verticalScrollBar().maximum() == 0    # all twelve are in view
    assert dialog.isSizeGripEnabled()
    dialog.reject()
    forty = [Column("c%d" % i, "Column %d" % i) for i in range(40)]
    many = made(spec(lambda db: [], forty))
    dialog = many.open_columns()
    pump()
    line = dialog.list.sizeHintForRow(0)
    assert dialog.list.viewport().height() >= (dialog.ROWS_SHOWN - 1) * line
    assert dialog.list.verticalScrollBar().maximum() > 0
    dialog.reject()
    monkeypatch.setattr(B, "available_size", lambda widget=None: (640, 300))
    low = many.open_columns()
    assert low.height() <= 300                               # never taller than the screen
    low.reject()


def test_keys_go_to_the_filter_first_and_enter_there_chooses_nothing(tmp_path):
    app()
    ran = []
    dialog = Browser(spec(actions=[Action("choose", "Choose", run=ran.append, default=True)]),
                     folder=tmp_path)
    try:
        dialog.show()
        widget = dialog.widget
        assert pump(lambda: widget.refresh_button.isEnabled())
        assert dialog.focusWidget() is widget.filter_line
        # Tab goes on to the rows, then to the buttons from left to right
        chain, at = [], widget.filter_line
        for _ in range(40):
            at = at.nextInFocusChain()
            if at is widget.filter_line:
                break
            chain.append(at)
        order = [chain.index(w) for w in (widget.view, widget.action_buttons["choose"],
                                          widget.refresh_button, widget.columns_button,
                                          widget.help_button, widget.close_button)]
        assert order == sorted(order)
        # Enter in the filter line filters: it does not choose rows nobody chose
        widget.filter_line.setText("s1")
        press(widget.filter_line, "Key_Return")
        pump()
        assert cells(widget, 1) == ["s1", "s10"]
        assert ran == [] and dialog.isVisible() and dialog.chosen_rows() == []
        # ... and with a row chosen, Enter in the filter line still only filters
        widget.select_rows([0])
        press(widget.filter_line, "Key_Return")
        pump()
        assert ran == [] and dialog.isVisible()
        press(widget.view, "Key_Return")                     # Enter on the rows does
        pump()
        assert len(ran) == 1 and [r["label"] for r in dialog.chosen_rows()] == ["s1"]
    finally:
        dialog.close()
        dialog.deleteLater()
        pump()


def test_no_button_is_narrower_than_its_text(made):
    widget = made(spec(actions=[Action("a", "An action with a long name", run=lambda rows: None)]))
    buttons = [widget.refresh_button, widget.columns_button, widget.help_button,
               widget.close_button, widget.clear_button, widget.retry_button,
               widget.action_buttons["a"]]
    for button in buttons:
        metrics = B.QtGui.QFontMetrics(button.font())
        assert button.minimumWidth() >= B.text_width(metrics, button.text()) + 12, button.text()


# ---------------------------------------------------------------------------
# Help and shortcuts
# ---------------------------------------------------------------------------

def test_every_window_has_help_f1_and_its_list_of_shortcuts(made, tmp_path, monkeypatch):
    monkeypatch.setenv("CARASLABDB_CLIENT_DIR", str(tmp_path))
    opened = []
    before = H.use_opener(opened.append)
    try:
        widget = made()
        assert widget.help_button.text() == "Help"
        keys = shortcut_keys(widget)
        assert {"F1", "F5", "Ctrl+F", "Ctrl+Shift+F", "Ctrl+Shift+C", "Ctrl+?"} <= keys
        assert "Ctrl+T" not in keys                          # no tags in this browser
        assert not keys & {"Ctrl+H", "Ctrl+M", "Ctrl+Q"}     # macOS takes these first
        widget.help_button.click()
        assert opened == ["https://github.com/dstolz/CarasLabDB-client/wiki/"
                          "Python-Browser#the-browser-window"]
        box = widget.show_shortcuts()
        text = box.text()
        for key, _ in B.SHORTCUTS:
            if key not in ("Ctrl+T", "Enter"):
                assert B.key_text(key) in text
        assert "F1" in text and "Help" in text
        assert B.key_text("Ctrl+T") not in text
        # two columns, the keys and what they do, every line whole
        assert box.rows == [(B.key_text(k), what) for k, what in B.SHORTCUTS
                            if k not in ("Ctrl+T", "Enter")]
        labels = [label.text() for label in box.findChildren(B.QtWidgets.QLabel)]
        assert labels == [part for row in box.rows for part in row]
        assert all(not label.wordWrap() for label in box.findChildren(B.QtWidgets.QLabel))
        longest = max(B.text_width(box.fontMetrics(), what) for _, what in box.rows)
        assert box.sizeHint().width() > longest
        assert box.close_button.text() == "Close"
        box.close_button.click()
        pump()
        assert not box.isVisible()
        # the keys of the program's own actions and of tags are listed when they are there
        from caraslabdb.gui import TagEditing
        full = made(spec(actions=[Action("open", "Open", default=True, shortcut="Ctrl+O")],
                         tags=TagEditing("session", "session_id")))
        listed = full.show_shortcuts()
        assert [keys for keys, _ in listed.rows] == \
            [B.key_text(k) for k, _ in B.SHORTCUTS] + [B.key_text("Ctrl+O")]
        press(listed, "Key_Escape")
        pump()
        assert not listed.isVisible()

        def no_browser(url):
            raise OSError("no browser on this computer")
        H.use_opener(no_browser)
        assert widget.open_help() is False                   # said in a message, never raised
        assert "could not be opened" in widget._help_box.text()
        widget._help_box.close()
        # the two small dialogs have Help and F1 too
        H.use_opener(opened.append)
        for dialog in (widget.open_columns(), widget.open_column_filter("label")):
            assert dialog.help_button.text() == "Help" and "F1" in shortcut_keys(dialog)
            dialog.help_button.click()
            dialog.reject()
        assert len(opened) == 3 and opened[1] == opened[0] == opened[2]
    finally:
        H.use_opener(before)


def test_ctrl_is_shown_as_cmd_on_macos(monkeypatch):
    monkeypatch.setattr("sys.platform", "darwin")
    assert B.key_text("Ctrl+Shift+F") == "Cmd+Shift+F"
    assert "Cmd+F" in B.shortcuts_text() and "Ctrl" not in B.shortcuts_text()
    monkeypatch.setattr("sys.platform", "linux")
    assert B.key_text("Ctrl+F") == "Ctrl+F"


def test_tags_need_rows_and_a_connection(made):
    from caraslabdb.gui import TagEditing

    widget = made(spec(tags=TagEditing("session", "session_id")))
    assert widget.tags_button.isVisible() and not widget.tags_button.isEnabled()
    assert "Ctrl+T" in shortcut_keys(widget)
    assert widget.open_tags() is None
    assert "Choose the rows" in widget.status_text()
    widget.select_rows([0])
    assert widget.tags_button.isEnabled()
    assert widget.open_tags() is None                        # this browser has no client
    assert "there is no connection to the database" in widget.status_text()
    missing = made(spec(tags=TagEditing("session", "no_such_key")), db=object())
    missing.select_rows([0])
    assert missing.open_tags() is None and "has no no_such_key" in missing.status_text()


# ---------------------------------------------------------------------------
# The walkthrough
# ---------------------------------------------------------------------------

def test_the_walkthrough_shows_sessions_with_a_made_up_client(made, tmp_path):
    import importlib.util
    import pathlib

    from caraslabdb.roots import Roots

    file = pathlib.Path(__file__).resolve().parents[2] / "examples" / "caraslabdb_browser_demo.py"
    module_spec = importlib.util.spec_from_file_location("caraslabdb_browser_demo", file)
    demo = importlib.util.module_from_spec(module_spec)
    module_spec.loader.exec_module(demo)

    (tmp_path / "nas" / "SUBJ-ID-0123" / "s1").mkdir(parents=True)

    class Client:
        current_person_id = "p1"

        def get_storage_roots(self):
            return [{"root_id": 1, "name": "nas-main"}, {"root_id": 2, "name": "nas-other"}]

        def get_sessions(self):
            return [{"session_id": "a1", "subject_id": "SUBJ-ID-0123", "label": "s1",
                     "storage_root_id": 1, "relative_path": "SUBJ-ID-0123/s1", "started_at": None},
                    {"session_id": "b2", "subject_id": "SUBJ-ID-0123", "label": "s2",
                     "storage_root_id": 1, "relative_path": "SUBJ-ID-0123/s2", "started_at": None},
                    {"session_id": "c3", "subject_id": "SUBJ-ID-0123", "label": "s3",
                     "storage_root_id": 2, "relative_path": "SUBJ-ID-0123/s3", "started_at": None}]

        def get_artifacts(self, *, session_id, present_only):
            assert present_only
            return [1, 2] if session_id == "a1" else []

    client, printed = Client(), []
    roots = Roots({"nas-main": str(tmp_path / "nas")}, file=tmp_path / "roots.json")
    widget = made(demo.build_spec(lambda: client, roots, printed.append), db=client)
    assert headers(widget) == ["Subject", "Session", "Started", "Storage root",
                               "Folder on this computer", "Files present"]
    wait_lazy(widget)
    assert cells(widget, 4) == [
        str(tmp_path / "nas" / "SUBJ-ID-0123" / "s1"),
        "not known: " + str(tmp_path / "nas" / "SUBJ-ID-0123" / "s2") + " is not there",
        "not known: storage root nas-other is not mapped on this computer"]
    assert cells(widget, 5) == ["2", "0", "0"]
    widget.select_rows([0])
    assert widget.run_default() and printed[0][0]["session_id"] == "a1"
    assert widget.tags_button.isVisible()
