"""What a program says about its browser, and the browser's rules, without any GUI toolkit.

A program describes a browser with a `BrowserSpec`: where the rows come
from, which columns they have, what can be done with the rows chosen. The
window (`caraslabdb.gui.browser`) shows what this module decides: which rows
match the filters, in which order, and what each cell says.

    spec = BrowserSpec(
        app="session_browser", title="Sessions",
        source=lambda db: db.get_sessions(),
        columns=[Column("subject_id", "Subject"), Column("label", "Session"),
                 Column("started_at", "Started")],
        actions=[Action("open", "Open", run=open_them, default=True)],
        row_key="session_id")

Rules kept here:

* A value that is not known is never shown as one that is. A lazy column's
  cell is "not asked", "pending", its value, or a `Problem` with the reason;
  none of the first three reads as 0 or as an empty answer.
* Numbers are compared exactly: an int, a `decimal.Decimal` and a float are
  compared as decimals, never through a float.
* Text is matched without regard to the case of A-Z only. No other letter
  is folded.
* Rows with no value sort last, whichever way the column is sorted.
"""

from __future__ import annotations

import dataclasses
import datetime
import decimal
import json
import re
from typing import Any, Callable, Iterable, Mapping, Sequence

APP_PATTERN = re.compile(r"[a-z][a-z0-9_]*")
ENTITY_KINDS = ("event", "artifact", "subject", "session", "project")
ALIGNMENTS = ("left", "right", "center")
FILTER_OPS = ("equals", "contains", "between")

_ASCII_UPPER = str.maketrans("ABCDEFGHIJKLMNOPQRSTUVWXYZ", "abcdefghijklmnopqrstuvwxyz")


class SpecError(ValueError):
    """A browser's description is not one: the message says what."""


class _State:
    """What a lazy cell is before it has a value."""

    def __init__(self, name: str) -> None:
        self.name = name

    def __repr__(self) -> str:
        return f"<{self.name}>"


NOT_ASKED = _State("not asked")     # nobody has looked at the row yet
PENDING = _State("pending")         # asked, the answer has not come


class Problem:
    """A value that could not be found out, with the reason: shown as such, never as a value."""

    def __init__(self, reason: Any) -> None:
        text = " ".join(str(reason).split())
        self.reason = text or "no reason was given"

    def __repr__(self) -> str:
        return f"Problem({self.reason!r})"

    def __eq__(self, other: Any) -> bool:
        return isinstance(other, Problem) and other.reason == self.reason

    def __hash__(self) -> int:
        return hash(("Problem", self.reason))


def is_known(value: Any) -> bool:
    """Whether VALUE is a value at all: not None, not a lazy cell's state, not a Problem."""
    return value is not None and value is not NOT_ASKED and value is not PENDING \
        and not isinstance(value, Problem)


@dataclasses.dataclass(frozen=True)
class Column:
    """One column.

    key      names the column (in the saved layout too) and, without `value`,
             the member of a row it shows
    label    its heading
    value    callable(row) -> value, in place of row[key]
    text     callable(value) -> str, in place of the default wording (`cell_text`)
    sort     callable(value) -> a key to sort by, in place of the default order
    lazy     callable(row) -> value, worked out off the window's thread and
             only for rows in view (a file read, say). Return a `Problem` (or
             raise) when the value cannot be found out; None means there is none.
    align    "left", "right" or "center"
    width    pixels, until a person drags the column's edge (None: as wide
             as its heading and what its first rows show, within a cap)
    visible  shown unless the person hid it
    """

    key: str
    label: str
    value: Callable[[Mapping], Any] | None = None
    text: Callable[[Any], str] | None = None
    sort: Callable[[Any], Any] | None = None
    lazy: Callable[[Mapping], Any] | None = None
    align: str = "left"
    width: int | None = None
    visible: bool = True

    def __post_init__(self) -> None:
        if not isinstance(self.key, str) or not self.key:
            raise SpecError("A column's key is text.")
        if not isinstance(self.label, str) or not self.label:
            raise SpecError(f"Column {self.key}: the label is text.")
        if self.align not in ALIGNMENTS:
            raise SpecError(f"Column {self.key}: align is one of {', '.join(ALIGNMENTS)}.")
        if self.value is not None and self.lazy is not None:
            raise SpecError(f"Column {self.key}: give value or lazy, not both.")
        for name in ("value", "text", "sort", "lazy"):
            given = getattr(self, name)
            if given is not None and not callable(given):
                raise SpecError(f"Column {self.key}: {name} is a function.")
        if self.width is not None and (isinstance(self.width, bool)
                                       or not isinstance(self.width, int) or self.width < 1):
            raise SpecError(f"Column {self.key}: width is a number of pixels.")


@dataclasses.dataclass(frozen=True)
class Action:
    """Something a person does with the rows chosen.

    key       names it
    label     its button's text
    run       callable(rows), called in the window's thread with the chosen
              rows (dicts, as the source gave them); None for a button that
              only chooses (see `default`)
    enabled   callable(rows) -> bool; without it the action needs one row or more
    shortcut  a key sequence as text, e.g. "Ctrl+O"
    default   the action of Enter and of a double click. The window closes
              after it, and `Browser.run()` returns those rows.
    """

    key: str
    label: str
    run: Callable[[list], Any] | None = None
    enabled: Callable[[list], bool] | None = None
    shortcut: str | None = None
    default: bool = False

    def __post_init__(self) -> None:
        if not isinstance(self.key, str) or not self.key:
            raise SpecError("An action's key is text.")
        if not isinstance(self.label, str) or not self.label:
            raise SpecError(f"Action {self.key}: the label is text.")
        for name in ("run", "enabled"):
            given = getattr(self, name)
            if given is not None and not callable(given):
                raise SpecError(f"Action {self.key}: {name} is a function.")
        if self.run is None and not self.default:
            raise SpecError(f"Action {self.key}: an action that is not the default needs run.")

    def is_enabled(self, rows: list) -> bool:
        """Whether the action can be run on ROWS; a failing `enabled` says no."""
        if self.enabled is None:
            return bool(rows)
        try:
            return bool(self.enabled(rows))
        except Exception:               # a program's function: never into the window
            return False


@dataclasses.dataclass(frozen=True)
class TagEditing:
    """Rows whose tags can be changed: the kind of row, and the member that holds its id."""

    kind: str
    id_key: str

    def __post_init__(self) -> None:
        if self.kind not in ENTITY_KINDS:
            raise SpecError(f"TagEditing: kind is one of {', '.join(ENTITY_KINDS)}.")
        if not isinstance(self.id_key, str) or not self.id_key:
            raise SpecError("TagEditing: id_key names the member of a row that holds its id.")


@dataclasses.dataclass(frozen=True)
class Filter:
    """A condition on one column.

    op "equals"    the cell is `value` (numbers compared exactly; text as written)
       "contains"  the cell's text holds `value`, whatever the case of A-Z
       "between"   the cell is from `low` up to and including `high` (either
                   may be None: no bound); numbers, dates and times

    A cell with no value, or whose value is not known, matches none.
    """

    column: str
    op: str
    value: Any = None
    low: Any = None
    high: Any = None

    def __post_init__(self) -> None:
        if not isinstance(self.column, str) or not self.column:
            raise SpecError("A filter names its column.")
        if self.op not in FILTER_OPS:
            raise SpecError(f"A filter's op is one of {', '.join(FILTER_OPS)}.")
        if self.op == "between":
            if self.low is None and self.high is None:
                raise SpecError("A filter between needs low, high or both.")
            for bound in (self.low, self.high):
                key = None if bound is None else _order_key(bound)
                if bound is not None and (key is None or key[0] not in (1, 2, 3, 4, 5)):
                    raise SpecError("A filter between takes numbers, dates and times.")
        elif self.value is None:
            raise SpecError(f"A filter {self.op} needs a value.")
        if self.op == "contains" and not isinstance(self.value, str):
            raise SpecError("A filter contains takes text.")

    def describe(self, label: str | None = None) -> str:
        name = label or self.column
        if self.op == "equals":
            return f"{name} = {cell_text(self.value)}"
        if self.op == "contains":
            return f"{name} contains {self.value}"
        low = "" if self.low is None else cell_text(self.low)
        high = "" if self.high is None else cell_text(self.high)
        if self.low is None:
            return f"{name} up to {high}"
        if self.high is None:
            return f"{name} from {low}"
        return f"{name} from {low} to {high}"

    def to_json(self) -> dict:
        return {"column": self.column, "op": self.op, "value": _to_json(self.value),
                "low": _to_json(self.low), "high": _to_json(self.high)}

    @classmethod
    def from_json(cls, value: Any) -> "Filter":
        """The filter a layout file holds; SpecError when it holds none."""
        if not isinstance(value, dict):
            raise SpecError("A saved filter is an object.")
        return cls(column=value.get("column"), op=value.get("op"),
                   value=_from_json(value.get("value")), low=_from_json(value.get("low")),
                   high=_from_json(value.get("high")))


@dataclasses.dataclass(frozen=True)
class BrowserSpec:
    """A browser, as a program describes it.

    app        names the program's browser: ^[a-z][a-z0-9_]*$. The layout a
               person leaves (columns, widths, sort, filters) is kept under it.
    title      the window's title
    source     callable(db) -> the rows, an iterable of dicts; called off the
               window's thread, with the client the browser was given (None
               when it was given none). It reads through the client's methods.
    columns    the columns, in their first order
    actions    what can be done with the rows chosen
    filters    the conditions a new layout starts with
    tags       TagEditing, when the rows' tags can be changed in the window
    help_topic a topic of the client's wiki (caraslabdb.gui.help)
    row_key    the member of a row (or a tuple of members, or a function of
               the row) that says which row it is, so the rows chosen stay
               chosen when the rows are read again
    lazy_workers  how many lazy cells are worked out at a time. With 1 (the
               default) they share the one thread that also reads the rows,
               so a lazy function may use the client. With more they have
               threads of their own and must not use the client.
    """

    app: str
    title: str
    source: Callable[[Any], Iterable[Mapping]]
    columns: Sequence[Column]
    actions: Sequence[Action] = ()
    filters: Sequence[Filter] = ()
    tags: TagEditing | None = None
    help_topic: str | None = None
    row_key: Any = None
    lazy_workers: int = 1

    def __post_init__(self) -> None:
        if not isinstance(self.app, str) or not APP_PATTERN.fullmatch(self.app):
            raise SpecError("app is a lower-case letter followed by a-z, 0-9 and _ "
                            f"(got {self.app!r}).")
        if not isinstance(self.title, str) or not self.title:
            raise SpecError("title is text.")
        if not callable(self.source):
            raise SpecError("source is a function of the client that gives the rows.")
        object.__setattr__(self, "columns", tuple(self.columns))
        object.__setattr__(self, "actions", tuple(self.actions))
        object.__setattr__(self, "filters", tuple(self.filters))
        if not self.columns or not all(isinstance(c, Column) for c in self.columns):
            raise SpecError("columns is one Column or more.")
        keys = [c.key for c in self.columns]
        if len(set(keys)) < len(keys):
            raise SpecError("Two columns have one key.")
        if not all(isinstance(a, Action) for a in self.actions):
            raise SpecError("actions are Action.")
        action_keys = [a.key for a in self.actions]
        if len(set(action_keys)) < len(action_keys):
            raise SpecError("Two actions have one key.")
        if sum(1 for a in self.actions if a.default) > 1:
            raise SpecError("Only one action is the default.")
        for given in self.filters:
            if not isinstance(given, Filter):
                raise SpecError("filters are Filter.")
            if given.column not in keys:
                raise SpecError(f"A filter names the column {given.column}, which is none.")
        if self.tags is not None and not isinstance(self.tags, TagEditing):
            raise SpecError("tags is TagEditing.")
        if self.help_topic is not None and not isinstance(self.help_topic, str):
            raise SpecError("help_topic is text.")
        if isinstance(self.lazy_workers, bool) or not isinstance(self.lazy_workers, int) \
                or not 1 <= self.lazy_workers <= 16:
            raise SpecError("lazy_workers is 1 to 16.")

    def column(self, key: str) -> Column | None:
        for column in self.columns:
            if column.key == key:
                return column
        return None

    def default_action(self) -> Action | None:
        for action in self.actions:
            if action.default:
                return action
        return None

    def key_of(self, row: Mapping) -> Any:
        """What says which row ROW is; None when the spec has no row_key or the row no such member."""
        key = self.row_key
        if key is None:
            return None
        try:
            if callable(key):
                found = key(row)
            elif isinstance(key, (tuple, list)):
                found = tuple(row[k] for k in key)
            else:
                found = row[key]
            hash(found)
        except Exception:               # a program's function, or a row without the member
            return None
        return found


# ---------------------------------------------------------------------------
# What a cell says
# ---------------------------------------------------------------------------

def fold(text: str) -> str:
    """TEXT with A-Z in lower case and nothing else changed."""
    return text.translate(_ASCII_UPPER)


def cell_text(value: Any) -> str:
    """VALUE as a cell shows it.

    Nothing is rounded and nothing invented: a Decimal with every digit it
    has and no exponent, a float as the shortest text that reads back as
    it, a time with the offset it came with, None as "". A value that is
    not known says so.
    """
    if value is None:
        return ""
    if value is NOT_ASKED or value is PENDING:
        return "..."
    if isinstance(value, Problem):
        return "not known: " + value.reason
    if isinstance(value, str):
        return value
    if isinstance(value, bool):
        return "yes" if value else "no"
    if isinstance(value, int):
        return str(value)
    if isinstance(value, decimal.Decimal):
        return format(value, "f") if value.is_finite() else str(value)
    if isinstance(value, float):
        return repr(value)
    if isinstance(value, datetime.datetime):
        return value.isoformat(sep=" ")
    if isinstance(value, (datetime.date, datetime.time)):
        return value.isoformat()
    if isinstance(value, (list, tuple, set, frozenset)):
        parts = [cell_text(v) for v in value]
        return ", ".join(sorted(parts) if isinstance(value, (set, frozenset)) else parts)
    if isinstance(value, dict):
        try:
            return json.dumps(value, sort_keys=True, default=cell_text)
        except (TypeError, ValueError):
            return str(value)
    return str(value)


def _order_key(value: Any) -> tuple | None:
    """A key that orders VALUE among values of its kind, exactly; None for a value with no order."""
    if isinstance(value, bool):
        return (0, int(value))
    if isinstance(value, int):
        return (1, decimal.Decimal(value))
    if isinstance(value, decimal.Decimal):
        return (1, value) if value.is_finite() else None
    if isinstance(value, float):
        if value != value or value in (float("inf"), float("-inf")):
            return None
        return (1, decimal.Decimal(value))          # the double's exact value
    if isinstance(value, datetime.datetime):
        if value.tzinfo is not None and value.utcoffset() is not None:
            return (3, value.astimezone(datetime.timezone.utc).replace(tzinfo=None))
        return (2, value)
    if isinstance(value, datetime.date):
        return (4, value)
    if isinstance(value, datetime.time):
        return (5, value) if value.tzinfo is None else None
    if isinstance(value, str):
        return (6, fold(value), value)
    return None


def _sort_key(column: Column, value: Any) -> tuple | None:
    """What VALUE is sorted by in COLUMN; None when it has no place (it then goes last)."""
    if not is_known(value):
        return None
    if column.sort is not None:
        try:
            made = column.sort(value)
        except Exception:               # a program's function
            return None
        return None if made is None else (0, made)
    key = _order_key(value)
    if key is None:
        text = cell_text(value)
        return (7, fold(text), text)
    return key


def _to_json(value: Any) -> Any:
    if value is None:
        return None
    if isinstance(value, bool):
        return {"t": "bool", "v": "true" if value else "false"}
    if isinstance(value, (int, decimal.Decimal)):
        return {"t": "number", "v": cell_text(value)}
    if isinstance(value, float):
        return {"t": "number", "v": format(decimal.Decimal(value), "f")}
    if isinstance(value, datetime.datetime):
        return {"t": "datetime", "v": value.isoformat()}
    if isinstance(value, datetime.date):
        return {"t": "date", "v": value.isoformat()}
    return {"t": "text", "v": str(value)}


def _from_json(value: Any) -> Any:
    if value is None:
        return None
    try:
        kind, text = value["t"], value["v"]
        if not isinstance(text, str):
            raise ValueError
        if kind == "text":
            return text
        if kind == "bool":
            return {"true": True, "false": False}[text]
        if kind == "number":
            number = decimal.Decimal(text)
            if not number.is_finite():
                raise ValueError
            return number
        if kind == "datetime":
            return datetime.datetime.fromisoformat(text)
        if kind == "date":
            return datetime.date.fromisoformat(text)
    except (KeyError, TypeError, ValueError, decimal.InvalidOperation):
        pass
    raise SpecError("A saved filter's value is not one.")


def parse_value(text: str) -> Any:
    """What a person typed into a filter, as the value it most plainly is.

    A whole number, a decimal (kept as typed: never a float), a date
    (2026-07-02), a date and time (2026-07-02 14:30, with or without an
    offset), else the text. "" is None.
    """
    typed = text.strip()
    if not typed:
        return None
    if re.fullmatch(r"[+-]?[0-9]+", typed):
        return int(typed)
    if re.fullmatch(r"[+-]?([0-9]+[.][0-9]*|[.][0-9]+)", typed):
        return decimal.Decimal(typed)
    if re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", typed):
        try:
            return datetime.date.fromisoformat(typed)
        except ValueError:
            return typed
    if re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}(:[0-9]{2}([.][0-9]{1,6})?)?"
                    r"(Z|[+-][0-9]{2}:[0-9]{2})?", typed):
        try:
            return datetime.datetime.fromisoformat(typed.replace("Z", "+00:00"))
        except ValueError:
            return typed
    return typed


def _in_range(cell: Any, low: Any, high: Any) -> bool:
    """Whether CELL lies from LOW up to and including HIGH, compared as values of one kind."""
    key = _order_key(cell)
    if key is None:
        return False
    for bound, above in ((low, False), (high, True)):
        if bound is None:
            continue
        this, other = cell, bound
        # A day is compared with a time by the time's own day, as it is shown.
        if isinstance(this, datetime.datetime) and not isinstance(other, datetime.datetime) \
                and isinstance(other, datetime.date):
            this = this.date()
        elif isinstance(other, datetime.datetime) and not isinstance(this, datetime.datetime) \
                and isinstance(this, datetime.date):
            other = other.date()
        a, b = _order_key(this), _order_key(other)
        if a is None or b is None or a[0] != b[0]:
            return False
        if (a > b) if above else (a < b):
            return False
    return True


def _matches(given: Filter, value: Any, text: str) -> bool:
    if not is_known(value):
        return False
    if given.op == "contains":
        return fold(given.value) in fold(text)
    if given.op == "between":
        return _in_range(value, given.low, given.high)
    wanted = given.value
    a, b = _order_key(value), _order_key(wanted)
    if a is not None and b is not None and a[0] == b[0] and a[0] != 6:
        return a == b
    if isinstance(value, str) and isinstance(wanted, str):
        return value == wanted
    return text == cell_text(wanted)


# ---------------------------------------------------------------------------
# The rows, and which of them are shown in which order
# ---------------------------------------------------------------------------

class Table:
    """The rows of a browser and the view of them a person asked for.

    `rows` are the rows as the source gave them. `view` is a list of indexes
    into them: the rows that match the text and the filters, in the order of
    the sort. `order` are the keys of the columns shown, left to right.
    Nothing here knows of a window.
    """

    def __init__(self, spec: BrowserSpec) -> None:
        self.spec = spec
        self.rows: list[Mapping] = []
        self.view: list[int] = []
        self.order: list[str] = [c.key for c in spec.columns if c.visible]
        self.hidden: list[str] = [c.key for c in spec.columns if not c.visible]
        self.sort: list[tuple[str, bool]] = []          # (column, descending), first is main
        self.filters: list[Filter] = list(spec.filters)
        self.text: str = ""
        self._lazy: dict[tuple[int, str], Any] = {}
        self._folded: list[str | None] = []
        self._folded_for: tuple[str, ...] = ()

    # -- columns ------------------------------------------------------------

    def columns(self) -> list[Column]:
        """The columns shown, left to right."""
        return [c for c in (self.spec.column(k) for k in self.order) if c is not None]

    def set_columns(self, order: Sequence[str], hidden: Sequence[str] = ()) -> None:
        """Show the columns ORDER, in that order; unknown keys are dropped, missing ones hidden.

        A column the layout does not know (one the program added since) is
        shown after the others, unless the program says it is not visible.
        """
        known = [c.key for c in self.spec.columns]
        shown: list[str] = []
        for key in order:
            if key in known and key not in shown:
                shown.append(key)
        hidden = [k for k in hidden if k in known and k not in shown]
        for column in self.spec.columns:
            if column.key not in shown and column.key not in hidden:
                (shown if column.visible else hidden).append(column.key)
        if not shown:                   # a table with no column shows nothing
            shown, hidden = known[:1], [k for k in known[1:]]
        self.order, self.hidden = shown, hidden
        self._folded_for = ()

    # -- rows and cells -----------------------------------------------------

    def set_rows(self, rows: Iterable[Mapping]) -> None:
        """Take ROWS as the rows; every lazy cell is not asked again."""
        self.rows = [row for row in rows]
        self._lazy = {}
        self._folded = []
        self._folded_for = ()
        self.refresh()

    def value(self, index: int, column: Column) -> Any:
        """The value of row INDEX in COLUMN; a lazy column's state when it has none yet."""
        if column.lazy is not None:
            return self._lazy.get((index, column.key), NOT_ASKED)
        row = self.rows[index]
        try:
            if column.value is not None:
                return column.value(row)
            return row.get(column.key) if hasattr(row, "get") else row[column.key]
        except Exception as exc:        # a program's function, or a row without the member
            return Problem(_reason(exc))

    def cell(self, index: int, column: Column) -> str:
        """What the cell of row INDEX in COLUMN says."""
        value = self.value(index, column)
        if column.text is not None and is_known(value):
            try:
                return str(column.text(value))
            except Exception as exc:    # a program's function
                return "not known: " + _reason(exc)
        return cell_text(value)

    def lazy_state(self, index: int, key: str) -> Any:
        return self._lazy.get((index, key), NOT_ASKED)

    def set_lazy(self, index: int, key: str, value: Any) -> None:
        """Keep the answer of a lazy cell (PENDING while it is asked for)."""
        if 0 <= index < len(self.rows):
            self._lazy[(index, key)] = value

    def unask_lazy(self, index: int, key: str) -> None:
        """A lazy cell that was asked for and will get no answer is not asked again."""
        if self._lazy.get((index, key)) is PENDING:
            del self._lazy[(index, key)]

    def forget_lazy(self, indexes: Iterable[int] | None = None) -> None:
        """Make lazy cells not asked again: those of the rows INDEXES, or all."""
        if indexes is None:
            self._lazy = {}
            return
        wanted = set(indexes)
        self._lazy = {k: v for k, v in self._lazy.items() if k[0] not in wanted}

    def wanted_lazy(self, indexes: Iterable[int]) -> list[tuple[int, str]]:
        """The lazy cells of the rows INDEXES, in the columns shown, that nobody asked for yet."""
        lazy = [c.key for c in self.columns() if c.lazy is not None]
        return [(i, key) for i in indexes for key in lazy
                if 0 <= i < len(self.rows) and (i, key) not in self._lazy]

    # -- the view -----------------------------------------------------------

    def set_sort(self, sort: Sequence[tuple[str, bool]]) -> None:
        seen, kept = set(), []
        for key, descending in sort:
            if self.spec.column(key) is not None and key not in seen:
                seen.add(key)
                kept.append((key, bool(descending)))
        self.sort = kept

    def toggle_sort(self, key: str, *, add: bool = False) -> None:
        """Sort by column KEY; again, the other way; with add, after the columns sorted by."""
        current = dict(self.sort)
        if add:
            if key in current:
                self.sort = [(k, (not d) if k == key else d) for k, d in self.sort]
            else:
                self.sort = self.sort + [(key, False)]
        elif len(self.sort) == 1 and self.sort[0][0] == key:
            self.sort = [(key, not self.sort[0][1])]
        else:
            self.sort = [(key, False)]

    def _folded_text(self, index: int) -> str:
        """The text of row INDEX's shown cells that are not lazy, folded, for the text filter."""
        keys = tuple(self.order)
        if self._folded_for != keys or len(self._folded) != len(self.rows):
            self._folded = [None] * len(self.rows)
            self._folded_for = keys
        made = self._folded[index]
        if made is None:
            made = "\n".join(fold(self.cell(index, c)) for c in self.columns() if c.lazy is None)
            self._folded[index] = made
        return made

    def _row_matches(self, index: int, words: list[str], lazy: list[Column],
                     filters: list[tuple[Filter, Column]]) -> bool:
        for given, column in filters:
            if not _matches(given, self.value(index, column), self.cell(index, column)):
                return False
        if words:
            text = self._folded_text(index)
            for word in words:
                if word in text:
                    continue
                # a lazy cell is searched only once its value is known
                if not any(is_known(self.value(index, c)) and word in fold(self.cell(index, c))
                           for c in lazy):
                    return False
        return True

    def refresh(self) -> None:
        """Work the view out again: the rows that match, in the order of the sort."""
        words = [fold(w) for w in self.text.split()]
        lazy = [c for c in self.columns() if c.lazy is not None]
        filters = [(f, c) for f in self.filters
                   for c in [self.spec.column(f.column)] if c is not None]
        view = [i for i in range(len(self.rows)) if self._row_matches(i, words, lazy, filters)]
        for key, descending in reversed(self.sort):
            column = self.spec.column(key)
            if column is None:
                continue
            keyed = [(i, _sort_key(column, self.value(i, column))) for i in view]
            known = [(i, k) for i, k in keyed if k is not None]
            unknown = [i for i, k in keyed if k is None]
            try:
                known.sort(key=lambda pair: pair[1], reverse=descending)
            except TypeError:           # a sort function whose keys do not compare
                known.sort(key=lambda pair: (str(type(pair[1][1])), cell_text(pair[1][1])),
                           reverse=descending)
            view = [i for i, _ in known] + unknown          # no value: last, both ways
        self.view = view

    def selection_keys(self, indexes: Iterable[int]) -> list[Any]:
        """What says which rows the rows INDEXES are (rows without a key left out)."""
        keys = []
        for index in indexes:
            if 0 <= index < len(self.rows):
                key = self.spec.key_of(self.rows[index])
                if key is not None:
                    keys.append(key)
        return keys

    def indexes_of(self, keys: Iterable[Any]) -> list[int]:
        """The rows that KEYS name, as indexes into the rows."""
        wanted = set(keys)
        if not wanted:
            return []
        return [i for i, row in enumerate(self.rows) if self.spec.key_of(row) in wanted]

    def describe(self) -> str:
        """How many rows are shown of how many."""
        total, shown = len(self.rows), len(self.view)
        noun = "row" if total == 1 else "rows"
        return f"{total} {noun}" if shown == total else f"{shown} of {total} {noun}"


def _reason(exc: BaseException) -> str:
    text = " ".join(str(exc).split())
    return text or type(exc).__name__


def run_lazy(column: Column, row: Mapping) -> Any:
    """What a lazy column's function gives for ROW; a `Problem` when it raises."""
    try:
        value = column.lazy(row)        # type: ignore[misc]
    except Exception as exc:            # a program's function
        return Problem(_reason(exc))
    if value is NOT_ASKED or value is PENDING:
        return Problem("the column's function gave no answer")
    return value
