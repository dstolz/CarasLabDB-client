"""The window that changes the tags of the rows chosen in a browser.

It shows what `caraslabdb.gui.tagmodel` read and passes each change to it;
the database decides what a tag may do. Reading and writing go through the
browser's worker thread (`Jobs`), so the window never waits for the
database, and a refusal is shown beside the tag with the database's own
words while the other rows are still done.
"""

from __future__ import annotations

from typing import Any

from qtpy import QtGui, QtWidgets
from qtpy.QtCore import Qt

from . import tagmodel
from .browser import (
    SCREEN_SHARE,
    Jobs,
    available_size,
    enum,
    open_help,
    padded,
    reason_of,
    shortcuts_dialog,
    text_width,
)

HELP_TOPIC = "python_browser_tags"
DIALOG_SIZE = (720, 460)    # before the tags are read
MAX_WIDTH = 980             # however long a namespace's rule is (the row's tip has all of it)

SHORTCUTS = [
    ("Enter", "Add the tag typed to the rows"),
    ("Del", "Remove the tag chosen from the rows"),
    ("Ctrl+?", "Show this list"),
    ("F1", "Help"),
    ("Esc", "Close"),
]


class TagDialog(QtWidgets.QDialog):
    """Change the tags of the rows a `tagmodel.TagWork` names.

    JOBS runs what talks to the database (a `caraslabdb.gui.browser.Jobs`;
    one of its own is made when none is given). `changed` says whether any
    tag was changed, so that whoever opened the window reads its rows again.
    """

    def __init__(self, work: tagmodel.TagWork, jobs: Jobs | None = None,
                 parent: Any = None) -> None:
        super().__init__(parent)
        self.work = work
        self._own_jobs = jobs is None
        self._jobs = jobs if jobs is not None else Jobs(self, 1, "caraslabdb-tags")
        self.changed = False
        self._busy = False
        self._closed = False
        self._box: Any = None
        count = len(work.ids)
        noun = work.kind if count == 1 else work.kind + "s"
        self.setWindowTitle(f"Tags of {count} {noun}")
        widest, tallest = available_size(parent if parent is not None else self)
        self._fit = True                # until a person gives the window a size
        self._shown_size: Any = None
        QtWidgets.QDialog.resize(self, min(DIALOG_SIZE[0], int(widest * SCREEN_SHARE)),
                                 min(DIALOG_SIZE[1], int(tallest * SCREEN_SHARE)))
        self.setSizeGripEnabled(True)
        self._build()
        self._set_busy(True, "Reading the tags...")
        self._jobs.submit(self.work.read, lambda _: self._read_done(), self._read_failed)

    # -- the window -----------------------------------------------------------

    def _button(self, text: str, slot: Any, tip: str = "") -> Any:
        button = padded(QtWidgets.QPushButton(text, self))
        button.setAutoDefault(False)
        button.setDefault(False)
        if tip:
            button.setToolTip(tip)
        button.clicked.connect(lambda *_: slot())
        return button

    def _build(self) -> None:
        layout = QtWidgets.QVBoxLayout(self)
        self.person_note = QtWidgets.QLabel(
            "This connection names no person: a change made here is recorded with the login "
            "only, and no person.", self)
        self.person_note.setWordWrap(True)
        self.person_note.setVisible(False)
        layout.addWidget(self.person_note)

        self.tree = QtWidgets.QTreeWidget(self)
        self.tree.setRootIsDecorated(False)
        self.tree.setHeaderLabels(["Tag", "On", "Rule of its namespace"])
        self.tree.setAlternatingRowColors(True)
        self.tree.header().setStretchLastSection(True)      # the rule has the room that is left
        self.tree.itemSelectionChanged.connect(self._update_buttons)
        layout.addWidget(self.tree, 1)

        row = QtWidgets.QHBoxLayout()
        self.add_all_button = self._button("Add to all", self.add_chosen_to_all,
                                           "Put the tag chosen on the rows that lack it")
        self.remove_button = self._button("Remove", self.remove_chosen,
                                          "Take the tag chosen off the rows that carry it")
        row.addWidget(self.add_all_button)
        row.addWidget(self.remove_button)
        row.addStretch(1)
        layout.addLayout(row)

        entry = QtWidgets.QHBoxLayout()
        entry.addWidget(QtWidgets.QLabel("Tag", self))
        self.tag_box = QtWidgets.QComboBox(self)
        self.tag_box.setEditable(True)
        self.tag_box.setInsertPolicy(enum(QtWidgets.QComboBox, "InsertPolicy", "NoInsert"))
        self.tag_box.lineEdit().returnPressed.connect(self.add_typed)
        entry.addWidget(self.tag_box, 1)
        self.add_button = self._button("Add", self.add_typed, "Put the tag on the rows")
        entry.addWidget(self.add_button)
        layout.addLayout(entry)

        offer = QtWidgets.QHBoxLayout()
        self.message = QtWidgets.QLabel("", self)
        self.message.setWordWrap(True)
        self.message.setTextInteractionFlags(enum(Qt, "TextInteractionFlag",
                                                  "TextSelectableByMouse"))
        offer.addWidget(self.message, 1)
        self.offer_button = self._button("Use the tag offered", self.take_offer,
                                         "Put the tag offered into the box; nothing is changed")
        self.offer_button.setVisible(False)
        offer.addWidget(self.offer_button)
        layout.addLayout(offer)

        bottom = QtWidgets.QHBoxLayout()
        bottom.addStretch(1)
        self.help_button = self._button("Help", self.open_help, "F1")
        self.close_button = self._button("Close", self.reject, "Esc")
        bottom.addWidget(self.help_button)
        bottom.addWidget(self.close_button)
        layout.addLayout(bottom)

        for keys, slot in (("F1", self.open_help), ("Ctrl+?", self.show_shortcuts),
                           ("Ctrl+Shift+/", self.show_shortcuts), ("Del", self.remove_chosen)):
            made = QtGui.QShortcut(QtGui.QKeySequence(keys), self)
            made.activated.connect(lambda *_, s=slot: s())
        self._offer = ""

    def showEvent(self, event: Any) -> None:        # noqa: N802
        super().showEvent(event)
        if self._shown_size is None:
            self._shown_size = self.size()

    def resizeEvent(self, event: Any) -> None:      # noqa: N802
        super().resizeEvent(event)
        if self._shown_size is not None and event.spontaneous() \
                and event.size() != self._shown_size:
            self._fit = False           # a person, or the window manager, gave it this size

    def _fit_to_rules(self) -> None:
        """Make the window wide enough for the longest rule shown, where the screen allows.

        It only grows, never past MAX_WIDTH, and not once a person sized it.
        """
        if not self._fit or self.isMaximized() or self.isFullScreen():
            return
        lines = self.work.lines()
        if not lines:
            return
        metrics = self.tree.fontMetrics()
        rule = max(text_width(metrics, line.policy) for line in lines) + 28
        margins = self.layout().contentsMargins()
        bar = self.style().pixelMetric(enum(QtWidgets.QStyle, "PixelMetric", "PM_ScrollBarExtent"))
        wanted = (self.tree.columnWidth(0) + self.tree.columnWidth(1) + rule
                  + 2 * self.tree.frameWidth() + bar + margins.left() + margins.right())
        widest, _ = available_size(self)
        width = min(wanted, MAX_WIDTH, int(widest * SCREEN_SHARE))
        if width > self.width():
            QtWidgets.QDialog.resize(self, int(width), self.height())
            if self._shown_size is not None:
                self._shown_size = self.size()

    def done(self, result: int) -> None:
        self._closed = True
        if self._own_jobs:
            self._jobs.close()
        super().done(result)

    # -- reading ------------------------------------------------------------------

    def _set_busy(self, busy: bool, text: str | None = None) -> None:
        self._busy = busy
        if text is not None:
            self.message.setText(text)
        self.tag_box.setEnabled(not busy)
        self.add_button.setEnabled(not busy)
        self._update_buttons()

    def _read_done(self) -> None:
        if self._closed:
            return
        self.person_note.setVisible(not self.work.has_person())
        self._fill()
        self._set_busy(False, "")

    def _read_failed(self, exc: BaseException) -> None:
        if self._closed:
            return
        self._busy = True               # nothing was read: nothing can be changed from here
        self.tag_box.setEnabled(False)
        self.add_button.setEnabled(False)
        self._update_buttons()
        self.message.setText("The tags could not be read: " + reason_of(exc))

    def _fill(self) -> None:
        chosen = self.chosen_tag()
        typed = self.tag_box.currentText()
        self.tree.clear()
        for line in self.work.lines():
            item = QtWidgets.QTreeWidgetItem([line.display, line.where(), line.policy])
            item.setData(0, enum(Qt, "ItemDataRole", "UserRole"), line.tag)
            for column in range(3):         # the whole rule, however narrow the window
                item.setToolTip(column, f"{line.display}: {line.policy}")
            self.tree.addTopLevelItem(item)
            if line.tag == chosen:
                self.tree.setCurrentItem(item)
        for column in range(2):
            self.tree.resizeColumnToContents(column)
            self.tree.setColumnWidth(column, self.tree.columnWidth(column) + 12)
        self._fit_to_rules()
        self.tag_box.blockSignals(True)
        self.tag_box.clear()
        self.tag_box.addItems(self.work.offered())
        self.tag_box.setEditText(typed)
        self.tag_box.blockSignals(False)
        self._update_buttons()

    def chosen_tag(self) -> str:
        """The tag of the line chosen ("" none)."""
        item = self.tree.currentItem()
        return item.data(0, enum(Qt, "ItemDataRole", "UserRole")) if item is not None else ""

    def choose_tag(self, tag: str) -> bool:
        for i in range(self.tree.topLevelItemCount()):
            item = self.tree.topLevelItem(i)
            if item.data(0, enum(Qt, "ItemDataRole", "UserRole")) == tag:
                self.tree.setCurrentItem(item)
                return True
        return False

    def lines_text(self) -> list[tuple[str, str]]:
        """(tag as shown, on how many rows) of each line, for a program's tests."""
        return [(self.tree.topLevelItem(i).text(0), self.tree.topLevelItem(i).text(1))
                for i in range(self.tree.topLevelItemCount())]

    def _update_buttons(self) -> None:
        tag = self.chosen_tag()
        line = next((ln for ln in self.work.lines() if ln.tag == tag), None) \
            if self.work.is_read else None
        self.remove_button.setEnabled(not self._busy and line is not None)
        self.add_all_button.setEnabled(not self._busy and line is not None and not line.on_all)

    # -- changing --------------------------------------------------------------------

    def _say(self, text: str, offer: str = "") -> None:
        self.message.setText(text + (f" Did you mean {offer}?" if offer else ""))
        self._offer = offer
        self.offer_button.setVisible(bool(offer))

    def take_offer(self) -> None:
        """Put the tag offered into the box. Nothing is changed until Add is pressed."""
        if self._offer:
            self.tag_box.setEditText(self._offer)
            self._say("")

    def add_typed(self) -> None:
        """Put the tag in the box on the chosen rows, when the vocabulary read allows it."""
        if self._busy or self._closed:
            return
        judged = self.work.judge(self.tag_box.currentText())
        if judged.state == "refused":
            self._say(judged.why, judged.offer)
            return
        if judged.state == "new":
            self._say(judged.why, judged.offer)
            self._confirm(f"{tagmodel.display_tag(judged.tag)} is not a registered tag.\n\n"
                          "Add it to the rows? The database registers it as a new tag.",
                          lambda: self._change("add", judged.tag))
            return
        self._change("add", judged.tag)

    def add_chosen_to_all(self) -> None:
        tag = self.chosen_tag()
        if tag and not self._busy:
            self._change("add", tag)

    def remove_chosen(self) -> None:
        tag = self.chosen_tag()
        if tag and not self._busy:
            self._change("remove", tag)

    def _confirm(self, question: str, yes: Any) -> Any:
        box = QtWidgets.QMessageBox(self)
        box.setWindowTitle("New tag")
        box.setText(question)
        buttons = enum(QtWidgets.QMessageBox, "StandardButton", "Yes") \
            | enum(QtWidgets.QMessageBox, "StandardButton", "No")
        box.setStandardButtons(buttons)
        box.setDefaultButton(enum(QtWidgets.QMessageBox, "StandardButton", "No"))
        box.accepted.connect(lambda: yes())
        box.setModal(True)
        self._box = box
        box.open()
        return box

    def _change(self, op: str, tag: str) -> None:
        if self._busy or self._closed:
            return
        self._say("")
        self._set_busy(True, "Writing...")
        work = self.work
        self._jobs.submit((lambda: work.add(tag)) if op == "add" else (lambda: work.remove(tag)),
                          lambda outcomes: self._changed(op, tag, outcomes),
                          lambda exc: self._change_failed(exc))

    def _changed(self, op: str, tag: str, outcomes: list) -> None:
        if any(o.ok for o in outcomes):
            self.changed = True
        if self._closed:
            return
        self._fill()
        self._set_busy(False, tagmodel.summarize(outcomes, "added" if op == "add" else "removed",
                                                 tag))
        if op == "add" and all(o.ok for o in outcomes):
            self.tag_box.setEditText("")

    def _change_failed(self, exc: BaseException) -> None:
        if self._closed:
            return
        self._set_busy(False, "Nothing was changed: " + reason_of(exc))

    # -- help ---------------------------------------------------------------------------

    def show_shortcuts(self) -> Any:
        box = shortcuts_dialog(self, SHORTCUTS)
        box.setModal(True)
        self._box = box
        box.open()
        return box

    def open_help(self) -> bool:
        return open_help(self, HELP_TOPIC)
