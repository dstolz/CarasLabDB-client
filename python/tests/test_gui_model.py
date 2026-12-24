"""caraslabdb.gui without a window: the browser's rules, its layout file and its help. No Qt, no database."""

import datetime
import decimal
import json
import sys

import pytest

from caraslabdb.gui import help as H
from caraslabdb.gui import model as M
from caraslabdb.gui import state as S
from caraslabdb.gui.model import (
    NOT_ASKED,
    PENDING,
    Action,
    BrowserSpec,
    Column,
    Filter,
    Problem,
    SpecError,
    Table,
    TagEditing,
)

D = decimal.Decimal
UTC = datetime.timezone.utc
EST = datetime.timezone(datetime.timedelta(hours=-5))


def spec(columns=None, **more):
    args = dict(app="test_browser", title="Rows", source=lambda db: [],
                columns=[Column("subject_id", "Subject"), Column("label", "Session"),
                         Column("weight_g", "Weight", align="right")]
                if columns is None else columns)
    args.update(more)
    return BrowserSpec(**args)


def table(rows, columns=None, **more):
    made = Table(spec(columns, **more))
    made.set_rows(rows)
    return made


def shown(t, key):
    column = t.spec.column(key)
    return [t.cell(i, column) for i in t.view]


ROWS = [
    {"subject_id": "SUBJ-ID-0123", "label": "s2", "weight_g": D("71.90"), "n": 3},
    {"subject_id": "SUBJ-ID-0123", "label": "S1", "weight_g": D("72"), "n": None},
    {"subject_id": "subj-id-0123", "label": "s10", "weight_g": None, "n": 10},
    {"subject_id": "SUBJ-ID-0123", "label": "s3", "weight_g": D("71.9"), "n": 2},
]


def test_importing_the_package_imports_no_qt():
    import subprocess
    code = ("import sys, caraslabdb, caraslabdb.gui, caraslabdb.gui.model, caraslabdb.gui.state, "
            "caraslabdb.gui.help, caraslabdb.gui.tagmodel, caraslabdb.roots; "
            "bad = [m for m in sys.modules if m.split('.')[0] in "
            "('qtpy', 'PyQt5', 'PyQt6', 'PySide2', 'PySide6')]; print(bad)")
    out = subprocess.run([sys.executable, "-c", code], capture_output=True, text=True, check=True)
    assert out.stdout.strip() == "[]", out.stdout


# ---------------------------------------------------------------------------
# A browser's description is checked where it is made
# ---------------------------------------------------------------------------

def test_a_spec_says_what_is_wrong_with_it():
    assert spec().default_action() is None
    for bad in ("Browser", "1st", "my-app", "", "caf\u00e9", None):
        with pytest.raises(SpecError):
            spec(app=bad)
    with pytest.raises(SpecError):
        spec(columns=[Column("a", "A"), Column("a", "Again")])
    with pytest.raises(SpecError):
        spec(columns=[])
    with pytest.raises(SpecError):
        spec(source=None)
    with pytest.raises(SpecError):
        spec(actions=[Action("a", "A", default=True), Action("b", "B", default=True)])
    with pytest.raises(SpecError):
        spec(filters=[Filter("no_such_column", "contains", value="x")])
    with pytest.raises(SpecError):
        spec(lazy_workers=0)
    with pytest.raises(SpecError):
        Column("a", "A", value=lambda r: 1, lazy=lambda r: 2)
    with pytest.raises(SpecError):
        Column("a", "A", align="middle")
    with pytest.raises(SpecError):
        Action("a", "A")                        # not the default, and nothing to run
    with pytest.raises(SpecError):
        TagEditing("recording", "event_id")
    with pytest.raises(SpecError):
        Filter("a", "between")
    with pytest.raises(SpecError):
        Filter("a", "between", low="text")
    with pytest.raises(SpecError):
        Filter("a", "contains", value=3)
    assert TagEditing("session", "session_id").kind == "session"
    assert Action("a", "A", default=True).run is None


def test_an_action_needs_rows_unless_it_says_otherwise_and_a_failing_test_says_no():
    plain = Action("a", "A", run=lambda rows: None)
    assert not plain.is_enabled([]) and plain.is_enabled([{}])
    one = Action("b", "B", run=lambda rows: None, enabled=lambda rows: len(rows) == 1)
    assert one.is_enabled([{}]) and not one.is_enabled([{}, {}])
    broken = Action("c", "C", run=lambda rows: None, enabled=lambda rows: rows[0]["x"])
    assert not broken.is_enabled([])


# ---------------------------------------------------------------------------
# What a cell says: nothing rounded, nothing invented
# ---------------------------------------------------------------------------

def test_a_cell_shows_the_value_as_it_is():
    assert M.cell_text(None) == ""
    assert M.cell_text(D("71.90")) == "71.90"
    assert M.cell_text(D("1E+3")) == "1000"
    assert M.cell_text(D("12345678901234567890.123456789")) == "12345678901234567890.123456789"
    assert M.cell_text(0.1 + 0.2) == "0.30000000000000004"
    assert M.cell_text(71.9) == "71.9"
    assert M.cell_text(2 ** 70) == "1180591620717411303424"
    assert M.cell_text(True) == "yes" and M.cell_text(False) == "no"
    at = datetime.datetime(2026, 7, 2, 10, 0, 0, 123456, tzinfo=EST)
    assert M.cell_text(at) == "2026-07-02 10:00:00.123456-05:00"        # the zone it came with
    assert M.cell_text(datetime.date(2026, 7, 2)) == "2026-07-02"
    assert M.cell_text(["stage:raw", "qc:pass"]) == "stage:raw, qc:pass"
    assert M.cell_text({"b": D("1.50"), "a": 1}) == '{"a": 1, "b": "1.50"}'


def test_a_value_that_is_not_known_never_reads_as_one_that_is():
    for state in (NOT_ASKED, PENDING, Problem("the file is not there")):
        text = M.cell_text(state)
        assert text not in ("", "0", "none", "no") and not M.is_known(state)
    assert M.cell_text(Problem("the  file\nis not there")) == "not known: the file is not there"
    assert M.cell_text(Problem("")) == "not known: no reason was given"
    assert M.is_known(0) and M.is_known("") and M.is_known(False) and not M.is_known(None)

    lazy = Column("units", "Units", lazy=lambda row: row["n"])
    t = table(ROWS, [Column("label", "Session"), lazy])
    assert [t.cell(i, lazy) for i in range(4)] == ["..."] * 4
    assert t.wanted_lazy([0, 1]) == [(0, "units"), (1, "units")]
    t.set_lazy(0, "units", PENDING)
    assert t.wanted_lazy([0, 1]) == [(1, "units")]           # asked once
    t.set_lazy(0, "units", M.run_lazy(lazy, ROWS[0]))
    t.set_lazy(1, "units", M.run_lazy(lazy, ROWS[1]))
    t.set_lazy(2, "units", M.run_lazy(Column("x", "X", lazy=lambda row: 1 / 0), ROWS[2]))
    assert [t.cell(i, lazy) for i in range(4)] == ["3", "", "not known: division by zero", "..."]
    t.set_rows(ROWS)                                         # read again: asked again
    assert t.wanted_lazy(range(4)) == [(i, "units") for i in range(4)]
    assert M.run_lazy(Column("x", "X", lazy=lambda row: PENDING), {}) == \
        Problem("the column's function gave no answer")


def test_a_columns_own_functions_and_their_failures():
    upper = Column("label", "Session", text=lambda v: v.upper())
    doubled = Column("twice", "Twice", value=lambda row: row["n"] * 2)
    t = table(ROWS, [upper, doubled, Column("missing", "Missing")])
    assert [t.cell(i, upper) for i in range(4)] == ["S2", "S1", "S10", "S3"]
    assert t.cell(0, doubled) == "6"
    assert t.cell(1, doubled).startswith("not known: ")      # None * 2: said, not raised
    assert t.cell(0, t.spec.column("missing")) == ""
    broken = Column("label", "Session", text=lambda v: v.nothing)
    assert table(ROWS, [broken]).cell(0, broken).startswith("not known: ")


# ---------------------------------------------------------------------------
# Filters
# ---------------------------------------------------------------------------

def test_every_word_of_the_text_must_be_in_the_row():
    t = table(ROWS)
    t.text = "subj s1"
    t.refresh()
    assert shown(t, "label") == ["S1", "s10"]                # A-Z are not told apart
    t.text = "0123   71.9"
    t.refresh()
    assert shown(t, "label") == ["s2", "s3"]
    t.text = "nothing"
    t.refresh()
    assert t.view == [] and t.describe() == "0 of 4 rows"
    t.text = ""
    t.refresh()
    assert t.describe() == "4 rows"
    # a column that is hidden is not searched
    t.set_columns(["subject_id", "weight_g"], ["label"])
    t.text = "s10"
    t.refresh()
    assert t.view == []


def test_text_is_folded_for_a_to_z_only():
    rows = [{"subject_id": "\u00c4rger", "label": "x"}, {"subject_id": "\u00e4rger", "label": "y"},
            {"subject_id": "K", "label": "z"}]
    t = table(rows, [Column("subject_id", "Subject"), Column("label", "L")])
    t.text = "\u00e4rger"
    t.refresh()
    assert shown(t, "label") == ["y"]                        # no letter outside A-Z is folded
    t.text = "\u212a"                                        # KELVIN SIGN is not k
    t.refresh()
    assert t.view == []
    t.text = "k"
    t.refresh()
    assert shown(t, "label") == ["z"]


def test_a_lazy_cell_is_searched_once_its_value_is_known():
    lazy = Column("units", "Units", lazy=lambda row: "good")
    t = table(ROWS, [Column("label", "Session"), lazy])
    t.text = "good"
    t.refresh()
    assert t.view == []
    t.set_lazy(2, "units", "good")
    t.set_lazy(3, "units", Problem("good grief"))            # a reason is no value
    t.refresh()
    assert t.view == [2]


def test_conditions_on_columns_compare_exactly():
    t = table(ROWS, [Column("subject_id", "Subject"), Column("label", "Session"),
                     Column("weight_g", "Weight"), Column("n", "N")])

    def only(*filters):
        t.filters = list(filters)
        t.refresh()
        return shown(t, "label")

    assert only(Filter("weight_g", "equals", value=D("71.9"))) == ["s2", "s3"]   # 71.90 is 71.9
    assert only(Filter("weight_g", "equals", value=72)) == ["S1"]
    assert only(Filter("weight_g", "between", low=D("71.9"), high=72)) == ["s2", "S1", "s3"]
    assert only(Filter("weight_g", "between", low=D("71.9000000000000001"))) == ["S1"]
    assert only(Filter("n", "between", high=3)) == ["s2", "s3"]          # no value: no match
    assert only(Filter("subject_id", "equals", value="SUBJ-ID-0123")) == ["s2", "S1", "s3"]
    assert only(Filter("subject_id", "contains", value="subj")) == ["s2", "S1", "s10", "s3"]
    assert only(Filter("label", "contains", value="S1"), Filter("n", "equals", value=10)) == ["s10"]
    assert only(Filter("n", "equals", value="10")) == ["s10"]            # text against a number
    assert only(Filter("n", "between", low=datetime.date(2026, 1, 1))) == []
    # a float that is not the decimal typed is not it
    assert only(Filter("weight_g", "equals", value=D("0.3"))) == []
    rows = [{"x": 0.1 + 0.2, "label": "a"}, {"x": D("0.3"), "label": "b"}]
    f = table(rows, [Column("x", "X"), Column("label", "L")])
    f.filters = [Filter("x", "equals", value=D("0.3"))]
    f.refresh()
    assert shown(f, "label") == ["b"]


def test_days_and_times_are_compared_as_they_are_shown():
    rows = [{"label": "a", "at": datetime.datetime(2026, 7, 1, 23, 30, tzinfo=EST)},
            {"label": "b", "at": datetime.datetime(2026, 7, 2, 4, 0, tzinfo=UTC)},
            {"label": "c", "at": datetime.date(2026, 7, 3)},
            {"label": "d", "at": None}]
    t = table(rows, [Column("label", "L"), Column("at", "At")])

    def only(**bounds):
        t.filters = [Filter("at", "between", **bounds)]
        t.refresh()
        return shown(t, "label")

    # a day against a time: the time's own day, in the zone it is shown in
    assert only(low=datetime.date(2026, 7, 2)) == ["b", "c"]
    assert only(high=datetime.date(2026, 7, 1)) == ["a"]
    # two times: the instants (23:30-05:00 is 04:30 UTC, after 04:00 UTC)
    assert only(low=datetime.datetime(2026, 7, 2, 4, 15, tzinfo=UTC)) == ["a", "c"]
    t.filters = [Filter("at", "equals", value=datetime.datetime(2026, 7, 2, 0, 0, tzinfo=EST))]
    t.refresh()
    assert shown(t, "label") == []
    t.filters = [Filter("at", "equals", value=datetime.datetime(2026, 7, 1, 23, 0, tzinfo=EST))]
    t.refresh()
    assert shown(t, "label") == ["b"]                        # the same instant in another zone


def test_what_a_person_types_into_a_filter():
    assert M.parse_value(" 72 ") == 72 and isinstance(M.parse_value("72"), int)
    assert M.parse_value("71.90") == D("71.90") and str(M.parse_value("71.90")) == "71.90"
    assert M.parse_value("2026-07-02") == datetime.date(2026, 7, 2)
    assert M.parse_value("2026-07-02 14:30") == datetime.datetime(2026, 7, 2, 14, 30)
    assert M.parse_value("2026-07-02T14:30:00-05:00") == \
        datetime.datetime(2026, 7, 2, 14, 30, tzinfo=EST)
    assert M.parse_value("2026-13-45") == "2026-13-45"       # no such day: the text
    assert M.parse_value("s1") == "s1" and M.parse_value("1e3") == "1e3"
    assert M.parse_value("   ") is None


def test_a_filter_goes_into_the_layout_and_comes_back_the_same():
    given = [Filter("a", "equals", value=D("71.90")), Filter("a", "equals", value=7),
             Filter("a", "equals", value=True), Filter("a", "contains", value="s 1"),
             Filter("a", "between", low=datetime.date(2026, 7, 2)),
             Filter("a", "between", low=D("0.1"),
                    high=datetime.datetime(2026, 7, 2, 14, 30, tzinfo=EST))]
    for f in given:
        text = json.dumps(f.to_json())
        back = Filter.from_json(json.loads(text))
        assert back == f and M.cell_text(back.value) == M.cell_text(f.value)
    assert Filter.from_json(Filter("a", "equals", value=0.1).to_json()).value == D(0.1)
    for bad in (None, {}, {"column": "a", "op": "equals", "value": {"t": "number", "v": "x"}},
                {"column": "a", "op": "sounds like", "value": {"t": "text", "v": "x"}},
                {"column": "a", "op": "equals", "value": {"t": "number", "v": "NaN"}}):
        with pytest.raises(SpecError):
            Filter.from_json(bad)
    assert Filter("a", "between", low=1, high=D("2.5")).describe("Weight") == "Weight from 1 to 2.5"
    assert Filter("a", "between", high=3).describe() == "a up to 3"
    assert Filter("a", "contains", value="s1").describe("Session") == "Session contains s1"


# ---------------------------------------------------------------------------
# Sorting
# ---------------------------------------------------------------------------

def test_rows_without_a_value_sort_last_both_ways():
    t = table(ROWS, [Column("label", "Session"), Column("weight_g", "Weight"), Column("n", "N")])
    t.toggle_sort("n")
    t.refresh()
    assert shown(t, "n") == ["2", "3", "10", ""]             # numbers as numbers, not as text
    t.toggle_sort("n")
    t.refresh()
    assert shown(t, "n") == ["10", "3", "2", ""]
    t.toggle_sort("weight_g")
    t.refresh()
    assert shown(t, "label") == ["s2", "s3", "S1", "s10"]    # 71.90 and 71.9 are equal: as they were
    t.toggle_sort("weight_g")
    t.refresh()
    assert shown(t, "label") == ["S1", "s2", "s3", "s10"]


def test_the_sort_is_stable_over_several_columns_and_exact():
    rows = [{"k": "b", "v": 2, "i": 0}, {"k": "a", "v": D("2.0"), "i": 1}, {"k": "B", "v": 1, "i": 2},
            {"k": "a", "v": 2 ** 53 + 1, "i": 3}, {"k": "a", "v": float(2 ** 53), "i": 4}]
    t = table(rows, [Column("k", "K"), Column("v", "V"), Column("i", "I")])
    t.toggle_sort("k")
    t.toggle_sort("v", add=True)
    t.refresh()
    assert shown(t, "i") == ["1", "4", "3", "2", "0"]        # a..., then B before b by A-Z folded
    t.toggle_sort("v", add=True)                             # v the other way, k as it was
    t.refresh()
    assert shown(t, "i") == ["3", "4", "1", "2", "0"]
    assert t.sort == [("k", False), ("v", True)]
    t.toggle_sort("i")                                       # without add: this column only
    assert t.sort == [("i", False)]
    t.set_sort([("nothing", True), ("k", True), ("k", False)])
    assert t.sort == [("k", True)]


def test_values_of_several_kinds_in_one_column_sort_without_an_error():
    rows = [{"v": "text"}, {"v": 3}, {"v": datetime.date(2026, 7, 2)}, {"v": None},
            {"v": float("nan")}, {"v": D("2.5")}, {"v": True}, {"v": ["a"]},
            {"v": datetime.datetime(2026, 7, 2, tzinfo=UTC)}, {"v": Problem("x")}]
    t = table(rows, [Column("v", "V")])
    t.toggle_sort("v")
    t.refresh()
    assert shown(t, "v")[:3] == ["yes", "2.5", "3"] and len(t.view) == len(rows)
    assert set(shown(t, "v")[-2:]) == {"", "not known: x"}
    by_length = Column("v", "V", sort=lambda value: len(str(value)))
    t2 = table([{"v": "ccc"}, {"v": "a"}, {"v": None}, {"v": "bb"}], [by_length])
    t2.toggle_sort("v")
    t2.refresh()
    assert shown(t2, "v") == ["a", "bb", "ccc", ""]


# ---------------------------------------------------------------------------
# Columns and the rows chosen
# ---------------------------------------------------------------------------

def test_columns_shown_hidden_and_new_since_the_layout_was_kept():
    s = spec([Column("a", "A"), Column("b", "B"), Column("c", "C", visible=False), Column("d", "D")])
    t = Table(s)
    assert t.order == ["a", "b", "d"] and t.hidden == ["c"]
    t.set_columns(["d", "gone", "a", "d"], ["b", "gone"])
    assert t.order == ["d", "a"] and t.hidden == ["b", "c"]
    t.set_columns(["b"], [])                                 # a, d: new to the layout, so shown
    assert t.order == ["b", "a", "d"] and t.hidden == ["c"]
    t.set_columns([], ["a", "b", "c", "d"])                  # never no column at all
    assert t.order == ["a"]


def test_the_rows_chosen_are_found_again_by_their_key():
    t = table(ROWS, row_key="label")
    keys = t.selection_keys([0, 2])
    assert keys == ["s2", "s10"]
    t.set_rows(list(reversed(ROWS)) + [{"subject_id": "x", "label": "new", "weight_g": 1}])
    assert t.indexes_of(keys) == [1, 3]
    both = table(ROWS, row_key=("subject_id", "label"))
    assert both.selection_keys([1]) == [("SUBJ-ID-0123", "S1")]
    fn = table(ROWS, row_key=lambda row: row["label"].upper())
    assert fn.indexes_of(["S1"]) == [1]
    none = table(ROWS)
    assert none.selection_keys([0, 1]) == [] and none.indexes_of([]) == []
    odd = table([{"label": ["unhashable"]}, {}], row_key="label")
    assert odd.selection_keys([0, 1]) == []


# ---------------------------------------------------------------------------
# The layout file
# ---------------------------------------------------------------------------

def test_a_layout_is_kept_per_app_and_read_back(tmp_path):
    assert S.load("test_browser", tmp_path) == (None, "")
    kept = S.Layout(order=["label", "subject_id"], hidden=["weight_g"], widths={"label": 240},
                    sort=[("label", True)], filters=[Filter("label", "contains", value="s1")])
    assert S.save("test_browser", kept, tmp_path) == ""
    file = tmp_path / "python" / "gui" / "test_browser.json"
    assert json.loads(file.read_text(encoding="utf-8"))["format"] == "caraslabdb-python-browser/1"
    assert [p.name for p in file.parent.iterdir()] == ["test_browser.json"]
    back, why = S.load("test_browser", tmp_path)
    assert why == "" and back == kept
    assert S.load("another_browser", tmp_path) == (None, "")


@pytest.mark.parametrize("text", [
    "not json", "[]", '{"format": "something-else/1"}',
    '{"format": "caraslabdb-python-browser/1", "order": "label"}',
    '{"format": "caraslabdb-python-browser/1", "widths": {"label": "wide"}}',
    '{"format": "caraslabdb-python-browser/1", "sort": [["label"]]}',
    '{"format": "caraslabdb-python-browser/1", "filters": [{"column": "a", "op": "is"}]}'])
def test_a_damaged_layout_is_ignored_with_its_reason_and_left_alone(tmp_path, text):
    file = S.layout_file("test_browser", tmp_path)
    file.parent.mkdir(parents=True)
    file.write_text(text, encoding="utf-8")
    layout, why = S.load("test_browser", tmp_path)
    assert layout is None and why.startswith("the saved layout was not used: ")
    assert file.read_text(encoding="utf-8") == text


def test_a_layout_that_cannot_be_written_is_said_never_raised(tmp_path):
    blocker = tmp_path / "python"
    blocker.write_text("a file where the folder would be", encoding="utf-8")
    why = S.save("test_browser", S.Layout(), tmp_path)
    assert why.startswith("the layout was not saved: ")
    assert S.load("test_browser", tmp_path)[0] is None
    with pytest.raises(SpecError):
        S.layout_file("../elsewhere", tmp_path)


# ---------------------------------------------------------------------------
# Help
# ---------------------------------------------------------------------------

def test_help_addresses_are_made_from_the_map_only(tmp_path, monkeypatch):
    monkeypatch.setenv("CARASLABDB_CLIENT_DIR", str(tmp_path))
    base = "https://github.com/dstolz/CarasLabDB-client/wiki"
    assert H.url("python_browser") == base + "/Python-Browser#the-browser-window"
    assert H.url("python_browser_tags") == base + "/Python-Browser#changing-tags"
    for unknown in ("nothing", "", None, 3, "../x", ["python_browser"]):
        assert H.url(unknown) == base + "/Home"
    assert H.url("python_browser", "https://wiki.example/lab/") == \
        "https://wiki.example/lab/Python-Browser#the-browser-window"
    for bad in ("http://wiki.example", "javascript:alert(1)", "https://wiki.example/?q=1", 3):
        assert H.url("python_browser", bad).startswith(base)


def test_help_is_opened_or_says_where_the_page_is_and_never_raises(tmp_path, monkeypatch):
    monkeypatch.setenv("CARASLABDB_CLIENT_DIR", str(tmp_path))
    opened = []
    before = H.use_opener(opened.append)
    try:
        assert H.open("python_browser") == (True, "")
        assert opened == [H.url("python_browser")]

        def broken(url):
            raise OSError("no browser here")
        ok, message = H.open("python_browser", broken)
        assert not ok and H.url("python_browser") in message and "no browser here" in message
        ok, message = H.open("python_browser", lambda url: False)
        assert not ok and "could not be opened" in message

        assert H.settings() == {"enabled": True, "base_url": ""}
        assert H.settings(enabled=False)["enabled"] is False
        ok, message = H.open("python_browser")
        assert not ok and "switched off" in message and H.url("python_browser") in message
        assert len(opened) == 1                              # nothing was opened
        H.settings(enabled=True, base_url="https://wiki.example/lab")
        assert H.url("python_browser_tags") == "https://wiki.example/lab/Python-Browser#changing-tags"
        with pytest.raises(ValueError):
            H.settings(base_url="http://wiki.example/lab")
        assert H.settings()["base_url"] == "https://wiki.example/lab"    # nothing was stored
        # settings that cannot be read are the defaults
        (tmp_path / "python" / "help.json").write_text("not json", encoding="utf-8")
        assert H.settings() == {"enabled": True, "base_url": ""}
    finally:
        H.use_opener(before)
