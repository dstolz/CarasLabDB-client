"""What the tests of caraslabdb.gui's windows share: one application, and a way to wait.

The windows are tested without a display: QT_QPA_PLATFORM is "offscreen"
unless the environment says otherwise. Nothing here uses pytest-qt. A test
that waits does so with `pump`, which runs the application's events until a
condition holds or a timeout passes, so no test hangs on a window.
"""

import os
import threading
import time

import pytest

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

pytest.importorskip("qtpy")

from qtpy import QtCore, QtGui, QtWidgets  # noqa: E402
from qtpy.QtCore import Qt  # noqa: E402

from caraslabdb.gui.browser import enum  # noqa: E402

_APP = None


def app():
    """The one application of the test run."""
    global _APP
    if _APP is None:
        _APP = QtWidgets.QApplication.instance() or QtWidgets.QApplication(["caraslabdb-tests"])
    return _APP


def pump(condition=None, timeout=5.0):
    """Run the application's events until CONDITION() holds; False when TIMEOUT s passed first.

    Without a condition: run what is waiting, once.
    """
    application = app()
    if condition is None:
        application.processEvents()
        return True
    end = time.monotonic() + timeout
    while True:
        application.processEvents()
        if condition():
            return True
        if time.monotonic() >= end:
            return False
        time.sleep(0.002)


def idle(seconds):
    """Run the application's events for SECONDS (for what must NOT happen)."""
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        app().processEvents()
        time.sleep(0.002)


def press(widget, key_name):
    """Send a key press (e.g. "Key_Return") to WIDGET."""
    event = QtGui.QKeyEvent(enum(QtCore.QEvent, "Type", "KeyPress"), enum(Qt, "Key", key_name),
                            enum(Qt, "KeyboardModifier", "NoModifier"))
    QtWidgets.QApplication.sendEvent(widget, event)


def cells(widget, column):
    """The text of the cells of COLUMN (its place among the columns shown), top to bottom."""
    model = widget.view.model()
    return [model.data(model.index(row, column)) for row in range(model.rowCount())]


def headers(widget):
    model = widget.view.model()
    return [model.headerData(i, enum(Qt, "Orientation", "Horizontal"))
            for i in range(model.columnCount())]


def shortcut_keys(widget):
    """The key sequences of WIDGET's shortcuts, as portable text."""
    portable = enum(QtGui.QKeySequence, "SequenceFormat", "PortableText")
    return {s.key().toString(portable) for s in widget.findChildren(QtGui.QShortcut)}


class Gate:
    """A function that waits until it is let through (for work that is slow, or late)."""

    def __init__(self, result=None):
        self.event = threading.Event()
        self.result = result
        self.calls = 0
        self.entered = threading.Event()

    def __call__(self, *args):
        self.calls += 1
        self.entered.set()
        if not self.event.wait(10):
            raise TimeoutError("the test never let the gate open")
        if isinstance(self.result, BaseException):
            raise self.result
        return self.result(*args) if callable(self.result) else self.result

    def open(self):
        self.event.set()
