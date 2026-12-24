"""Changing tags from a browser: the rules without a window, the window with a made-up
client that refuses as the database does, and once against a real database.
"""

import os

import pytest

from caraslabdb import CarasLabDBError
from caraslabdb.gui import tagmodel as T

TEST_DB = os.environ.get("CARASLABDB_TEST_DB")


class Refused(Exception):
    """An error as the driver raises it: the database's words are in diag.message_primary."""

    def __init__(self, message):
        super().__init__("ERROR:  " + message + "\nCONTEXT:  PL/pgSQL function lab.fn_tag")
        self.diag = type("Diag", (), {"message_primary": message})()


class FakeClient:
    """A stand-in for the client's tag methods that keeps the database's rules for a tag."""

    def __init__(self, person="p1"):
        self.current_person_id = person
        self.namespaces = [
            {"namespace": "tag", "mutability": "mutable", "cardinality": "multi",
             "open_vocabulary": True, "applies_to": "event,artifact,subject,session,project"},
            {"namespace": "qc", "mutability": "mutable", "cardinality": "single",
             "open_vocabulary": False, "applies_to": "artifact,event,session"},
            {"namespace": "cohort", "mutability": "immutable", "cardinality": "single",
             "open_vocabulary": True, "applies_to": "subject,session"},
            {"namespace": "stage", "mutability": "mutable", "cardinality": "single",
             "open_vocabulary": False, "applies_to": "artifact"},
        ]
        self.tags = {"qc:pass": None, "qc:fail": None, "qc:old": "2026-01-01", "stage:raw": None,
                     "tag:pilot": None, "tag:auditory_cortex": None, "cohort:a": None}
        self.carried = {}
        self.calls = []

    def get_tag_namespaces(self):
        return [dict(n) for n in self.namespaces]

    def get_tags(self, *, namespace=None, include_retired=False):
        return [{"tag": tag, "namespace": tag.split(":")[0], "value": tag.split(":")[1],
                 "retired_at": retired}
                for tag, retired in sorted(self.tags.items()) if include_retired or retired is None]

    def get_entity_tags(self, kind, entity_id):
        return [{"tag": tag} for tag in sorted(self.carried.get(entity_id, []))]

    def _policy(self, kind, tag):
        namespace = next((n for n in self.namespaces if n["namespace"] == tag.split(":")[0]), None)
        if namespace is None:
            raise Refused(f"tag namespace {tag.split(':')[0]} does not exist")
        if kind not in namespace["applies_to"].split(","):
            raise Refused(f"tags of namespace {namespace['namespace']} cannot be put on a {kind}")
        return namespace

    def add_tag(self, kind, entity_id, tag):
        self.calls.append(("add_tag", entity_id, tag))
        namespace = self._policy(kind, tag)
        have = self.carried.setdefault(entity_id, [])
        if entity_id == "locked":
            raise Refused("the project is locked, nothing in it can be changed: by J. Doe")
        if tag in have:
            raise Refused(f"{kind} {entity_id} already carries {tag}")
        if self.tags.get(tag, "new") not in (None, "new"):
            raise Refused(f"tag {tag} is retired")
        if tag not in self.tags:
            if not namespace["open_vocabulary"]:
                raise Refused(f"tag {tag} is not registered and namespace "
                              f"{namespace['namespace']} is closed")
            self.tags[tag] = None
        have.append(tag)
        return [1]

    def set_tag(self, kind, entity_id, tag):
        self.calls.append(("set_tag", entity_id, tag))
        namespace = self._policy(kind, tag)
        if namespace["cardinality"] != "single":
            raise CarasLabDBError("notSingleValued", "set_tag replaces the one current value")
        have = self.carried.setdefault(entity_id, [])
        if entity_id == "locked":
            raise Refused("the project is locked, nothing in it can be changed: by J. Doe")
        same = [t for t in have if t.split(":")[0] == namespace["namespace"]]
        if same and namespace["mutability"] == "immutable":
            raise Refused(f"namespace {namespace['namespace']} is immutable: {same[0]} is permanent")
        if tag not in self.tags:
            if not namespace["open_vocabulary"]:
                raise Refused(f"tag {tag} is not registered")
            self.tags[tag] = None
        for old in same:
            have.remove(old)
        have.append(tag)
        return {"assignment_id": 1, "changed": True}

    def remove_tag(self, kind, entity_id, tag):
        self.calls.append(("remove_tag", entity_id, tag))
        namespace = self._policy(kind, tag)
        if namespace["mutability"] == "immutable":
            raise Refused(f"namespace {namespace['namespace']} is immutable: {tag} is permanent")
        if tag not in self.carried.get(entity_id, []):
            raise Refused(f"{kind} {entity_id} does not carry {tag}")
        self.carried[entity_id].remove(tag)
        return [1]


def work(client=None, ids=("s1", "s2", "s3"), kind="session"):
    client = client or FakeClient()
    made = T.TagWork(client, kind, list(ids))
    made.read()
    return made, client


# ---------------------------------------------------------------------------
# The rules, without a window
# ---------------------------------------------------------------------------

def test_what_the_rows_chosen_carry():
    client = FakeClient()
    client.carried = {"s1": ["qc:pass", "tag:pilot"], "s2": ["qc:pass"], "s3": []}
    w, _ = work(client)
    assert [(ln.display, ln.where(), ln.on_all) for ln in w.lines()] == [
        ("qc:pass", "2 of 3", False), ("pilot", "1 of 3", False)]
    client.carried["s3"] = ["qc:pass"]
    w.reread(["s3"])
    assert [(ln.display, ln.where()) for ln in w.lines()][0] == ("qc:pass", "all 3")
    # the policy is the database's, in words; it is shown and not enforced here
    assert w.lines()[0].policy == "one value per row; can be removed; registered values only"
    assert w.policy("cohort") == "one value per row; cannot be removed; new values allowed"
    assert w.policy("no_such") == ""


def test_what_is_offered_fits_the_kind_of_row_and_is_not_retired():
    w, _ = work()
    assert w.offered() == ["cohort:a", "qc:fail", "qc:pass", "auditory_cortex", "pilot"]
    artifact, _ = work(kind="artifact")
    assert "stage:raw" in artifact.offered() and "cohort:a" not in artifact.offered()


def test_a_typed_tag_is_judged_against_the_vocabulary_read():
    w, client = work()
    assert w.judge(" QC:Pass ") == T.Judged("known", tag="qc:pass")
    assert w.judge("Pilot") == T.Judged("known", tag="tag:pilot")
    new = w.judge("topic_new")
    assert (new.state, new.tag) == ("new", "tag:topic_new") and "registers it" in new.why
    closed = w.judge("qc:maybe")
    assert closed.state == "refused" and "registered values only" in closed.why
    assert "No tag is made here" in closed.why
    assert w.judge("qc:old").why == "qc:old is retired: it takes no new rows."
    assert w.judge("stage:raw").why == "Tags of stage are not for a session."
    assert w.judge("nowhere:x").why == "There is no tag namespace nowhere."
    assert w.judge("   ").state == "refused" and w.judge(None).state == "refused"
    assert client.calls == []                                # judging changes nothing


def test_a_spelling_that_would_fit_is_offered_and_never_applied():
    w, client = work()
    spaced = w.judge("auditory cortex")
    assert spaced.state == "refused" and spaced.tag == "" and spaced.offer == "auditory_cortex"
    bare = w.judge("fail")                                   # a value typed without its namespace
    assert (bare.state, bare.tag, bare.offer) == ("new", "tag:fail", "qc:fail")
    accented = w.judge("caf\u00e9")
    assert accented.state == "refused" and accented.offer == ""     # no letter is replaced
    assert "ASCII" in accented.why
    assert w.judge("QC Pass").offer == ""                    # qc_pass is no tag: nothing to offer
    assert client.calls == []


def test_a_change_goes_row_by_row_and_a_refusal_keeps_the_databases_words():
    client = FakeClient()
    client.carried = {"s1": ["tag:pilot"], "locked": [], "s3": []}
    w, _ = work(client, ids=("s1", "locked", "s3"))
    done = w.add("tag:pilot")
    assert [(o.entity_id, o.ok) for o in done] == [("locked", False), ("s3", True)]
    assert done[0].message == "the project is locked, nothing in it can be changed: by J. Doe"
    assert client.calls == [("add_tag", "locked", "tag:pilot"), ("add_tag", "s3", "tag:pilot")]
    assert client.carried == {"s1": ["tag:pilot"], "locked": [], "s3": ["tag:pilot"]}
    assert T.summarize(done, "added", "tag:pilot") == (
        "pilot: added on 1 row. Refused on 1: the project is locked, nothing in it can be "
        "changed: by J. Doe (1 row)")
    assert [ln.where() for ln in w.lines()] == ["2 of 3"]    # read again after the change
    assert w.add("tag:pilot", ids=["s1"]) == []              # it carries it: nothing asked
    assert T.summarize([], "added", "tag:pilot") == "pilot: nothing to do, no chosen row needed it."


def test_one_value_per_row_is_set_and_the_database_replaces_it():
    client = FakeClient()
    client.carried = {"s1": ["qc:fail"], "s2": []}
    w, _ = work(client, ids=("s1", "s2"))
    done = w.add("qc:pass")
    assert all(o.ok for o in done) and {c[0] for c in client.calls} == {"set_tag"}
    assert client.carried == {"s1": ["qc:pass"], "s2": ["qc:pass"]}
    assert [(ln.tag, ln.where()) for ln in w.lines()] == [("qc:pass", "all 2")]


def test_a_removal_the_database_refuses_changes_nothing():
    client = FakeClient()
    client.carried = {"s1": ["cohort:a", "qc:pass"], "s2": ["qc:pass"]}
    w, _ = work(client, ids=("s1", "s2"))
    refused = w.remove("cohort:a")
    assert [(o.ok, o.message) for o in refused] == [
        (False, "namespace cohort is immutable: cohort:a is permanent")]
    assert client.carried["s1"] == ["cohort:a", "qc:pass"]
    assert all(o.ok for o in w.remove("qc:pass")) and client.carried == {"s1": ["cohort:a"], "s2": []}
    assert T.summarize(w.remove("qc:pass"), "removed", "qc:pass").endswith("nothing to do, "
                                                                           "no chosen row needed it.")


def test_too_many_rows_no_rows_and_rows_without_an_id_are_refused_with_the_reason():
    client = FakeClient()
    with pytest.raises(T.TooManyRows) as info:
        T.TagWork(client, "session", [f"s{i}" for i in range(T.MAX_ROWS + 1)])
    assert "at most 200 rows at once" in str(info.value)
    assert len(T.TagWork(client, "session", [f"s{i}" for i in range(T.MAX_ROWS)]).ids) == 200
    for bad in ([], ["s1", None], ["s1", ""]):
        with pytest.raises(ValueError):
            T.TagWork(client, "session", bad)
    with pytest.raises(ValueError):
        T.TagWork(client, "recording", ["s1"])
    assert T.TagWork(client, "session", ["s1", "s1", 7]).ids == ["s1", "7"]
    assert client.calls == []


def test_a_connection_without_a_person_is_known():
    assert work(FakeClient())[0].has_person()
    assert not work(FakeClient(person=None))[0].has_person()


def test_the_reason_of_an_error_is_the_databases_own_sentence():
    assert T.database_message(Refused("tag qc:x is not registered")) == "tag qc:x is not registered"
    assert T.database_message(CarasLabDBError("invalidTag", "Invalid tag 'a b'")) == "Invalid tag 'a b'"
    assert T.database_message(ValueError()) == "ValueError"


# ---------------------------------------------------------------------------
# The window
# ---------------------------------------------------------------------------

gui = pytest.importorskip("gui_helpers")
from caraslabdb.gui import BrowserSpec, BrowserWidget, Column, TagEditing  # noqa: E402
from caraslabdb.gui import help as H  # noqa: E402
from caraslabdb.gui.tags import SHORTCUTS, TagDialog  # noqa: E402


@pytest.fixture()
def opened():
    """open(work) -> a TagDialog whose tags were read; all are closed afterwards."""
    gui.app()
    dialogs = []

    def open_(made, wait=True):
        dialog = TagDialog(made)
        dialogs.append(dialog)
        dialog.show()
        if wait:
            assert gui.pump(lambda: made.is_read and dialog.add_button.isEnabled()), \
                dialog.message.text()
        return dialog

    yield open_
    for dialog in dialogs:
        dialog.reject()
        dialog.deleteLater()
    gui.pump()


def settled(dialog):
    assert gui.pump(lambda: dialog.add_button.isEnabled()), dialog.message.text()


def test_the_window_shows_the_tags_and_changes_them(opened):
    client = FakeClient()
    client.carried = {"s1": ["qc:pass", "tag:pilot"], "s2": ["qc:pass"], "s3": []}
    made = T.TagWork(client, "session", ["s1", "s2", "s3"])
    dialog = opened(made)
    assert dialog.windowTitle() == "Tags of 3 sessions"
    assert dialog.lines_text() == [("qc:pass", "2 of 3"), ("pilot", "1 of 3")]
    assert not dialog.person_note.isVisible()
    assert [dialog.tag_box.itemText(i) for i in range(dialog.tag_box.count())] == made.offered()
    assert not dialog.remove_button.isEnabled() and not dialog.add_all_button.isEnabled()

    assert dialog.choose_tag("qc:pass")
    assert dialog.add_all_button.isEnabled() and dialog.remove_button.isEnabled()
    dialog.add_all_button.click()
    settled(dialog)
    assert dialog.lines_text()[0] == ("qc:pass", "all 3") and dialog.changed
    assert dialog.message.text() == "qc:pass: added on 1 row."
    assert not dialog.add_all_button.isEnabled()             # on all of them now

    dialog.tag_box.setEditText("Auditory_Cortex")
    dialog.tag_box.lineEdit().returnPressed.emit()           # Enter adds
    settled(dialog)
    assert ("auditory_cortex", "all 3") in dialog.lines_text()
    assert dialog.tag_box.currentText() == ""

    assert dialog.choose_tag("tag:pilot")
    dialog.remove_button.click()
    settled(dialog)
    assert [t for t, _ in dialog.lines_text()] == ["qc:pass", "auditory_cortex"]
    assert dialog.message.text() == "pilot: removed on 1 row."


def test_a_refusal_is_shown_with_the_databases_words_and_the_rest_is_done(opened):
    client = FakeClient()
    client.carried = {"s1": ["cohort:a"], "locked": []}
    dialog = opened(T.TagWork(client, "session", ["s1", "locked"]))
    assert dialog.choose_tag("cohort:a")
    dialog.remove_button.click()
    settled(dialog)
    assert dialog.message.text() == ("cohort:a: removed on 0 rows. Refused on 1: namespace cohort "
                                     "is immutable: cohort:a is permanent (1 row)")
    assert dialog.lines_text() == [("cohort:a", "1 of 2")] and not dialog.changed
    dialog.tag_box.setEditText("pilot")
    dialog.add_button.click()
    settled(dialog)
    assert "pilot: added on 1 row. Refused on 1: the project is locked" in dialog.message.text()
    assert ("pilot", "1 of 2") in dialog.lines_text() and dialog.changed


def test_a_tag_that_is_none_is_not_sent_and_a_fitting_one_is_offered_not_applied(opened):
    client = FakeClient()
    dialog = opened(T.TagWork(client, "session", ["s1"]))
    dialog.tag_box.setEditText("auditory cortex")
    dialog.add_button.click()
    assert "Did you mean auditory_cortex?" in dialog.message.text()
    assert dialog.offer_button.isVisible() and client.calls == []
    assert dialog.tag_box.currentText() == "auditory cortex"         # as it was typed
    dialog.offer_button.click()
    assert dialog.tag_box.currentText() == "auditory_cortex" and client.calls == []
    assert not dialog.offer_button.isVisible()
    dialog.add_button.click()                                # the person presses Add
    settled(dialog)
    assert client.carried["s1"] == ["tag:auditory_cortex"]

    dialog.tag_box.setEditText("qc:maybe")
    dialog.add_button.click()
    assert "registered values only" in dialog.message.text()
    dialog.tag_box.setEditText("stage:raw")
    dialog.add_button.click()
    assert dialog.message.text() == "Tags of stage are not for a session."
    assert len(client.calls) == 1


def test_a_new_tag_is_asked_about_before_it_is_made(opened):
    client = FakeClient()
    dialog = opened(T.TagWork(client, "session", ["s1"]))
    dialog.tag_box.setEditText("brand_new")
    dialog.add_button.click()
    box = dialog._box
    assert box is not None and "is not a registered tag" in box.text() and client.calls == []
    box.button(gui.enum(gui.QtWidgets.QMessageBox, "StandardButton", "No")).click()
    gui.idle(0.1)
    assert client.calls == [] and "tag:brand_new" not in client.tags
    dialog.add_button.click()
    dialog._box.button(gui.enum(gui.QtWidgets.QMessageBox, "StandardButton", "Yes")).click()
    assert gui.pump(lambda: client.carried.get("s1") == ["tag:brand_new"])
    settled(dialog)
    assert dialog.lines_text() == [("brand_new", "all 1")]
    assert "brand_new" in [dialog.tag_box.itemText(i) for i in range(dialog.tag_box.count())]


def test_no_person_is_warned_of_and_tags_that_cannot_be_read_are_said(opened):
    dialog = opened(T.TagWork(FakeClient(person=None), "session", ["s1"]))
    assert dialog.person_note.isVisible() and "no person" in dialog.person_note.text()

    class Down(FakeClient):
        def get_tag_namespaces(self):
            raise ConnectionError("server closed the connection unexpectedly")
    broken = opened(T.TagWork(Down(), "session", ["s1"]), wait=False)
    assert gui.pump(lambda: "could not be read" in broken.message.text())
    assert broken.message.text() == ("The tags could not be read: server closed the connection "
                                     "unexpectedly")
    assert not broken.add_button.isEnabled() and not broken.remove_button.isEnabled()
    broken.add_typed()                                       # nothing was read: nothing is sent


def test_the_rule_of_a_namespace_is_readable_whole(opened, monkeypatch):
    from caraslabdb.gui import browser as B
    from caraslabdb.gui import tags as tags_window

    client = FakeClient()
    client.carried = {"s1": ["qc:pass", "tag:auditory_cortex"], "s2": ["cohort:a"]}
    monkeypatch.setattr(tags_window, "available_size", lambda widget=None: (1920, 1080))
    dialog = opened(T.TagWork(client, "session", ["s1", "s2"]))
    rules = [line.policy for line in dialog.work.lines()]
    longest = max(B.text_width(dialog.tree.fontMetrics(), rule) for rule in rules)
    gui.pump()
    # wide enough for the longest rule, which has the room the other columns leave
    assert dialog.tree.columnWidth(2) >= longest
    assert dialog.width() <= tags_window.MAX_WIDTH
    assert dialog.tree.header().stretchLastSection() and dialog.isSizeGripEnabled()
    # and on a narrow screen, where it cannot be, the row's tip says all of it
    for i, rule in enumerate(rules):
        item = dialog.tree.topLevelItem(i)
        assert all(item.toolTip(column).endswith(rule) for column in range(3))
    monkeypatch.setattr(tags_window, "available_size", lambda widget=None: (500, 400))
    narrow = opened(T.TagWork(client, "session", ["s1", "s2"]))
    assert narrow.width() <= 500 and narrow.height() <= 400


def test_the_tag_window_has_help_f1_and_its_shortcuts(opened, tmp_path, monkeypatch):
    monkeypatch.setenv("CARASLABDB_CLIENT_DIR", str(tmp_path))
    seen = []
    before = H.use_opener(seen.append)
    try:
        dialog = opened(T.TagWork(FakeClient(), "session", ["s1"]))
        assert dialog.help_button.text() == "Help"
        assert {"F1", "Ctrl+?", "Del"} <= gui.shortcut_keys(dialog)
        dialog.help_button.click()
        assert seen == ["https://github.com/dstolz/CarasLabDB-client/wiki/"
                        "Python-Browser#changing-tags"]
        listed = dialog.show_shortcuts()
        text = listed.text()
        assert "F1" in text and "Help" in text and "Esc" in text
        assert [what for _, what in listed.rows] == [what for _, what in SHORTCUTS]
        dialog._box.close()
    finally:
        H.use_opener(before)


def test_tags_from_the_browser_and_the_rows_are_read_again_after_a_change(tmp_path):
    gui.app()
    client = FakeClient()
    client.carried = {"a1": ["qc:pass"], "b2": []}
    reads = []

    def source(db):
        reads.append(1)
        return [{"session_id": k, "tags": ", ".join(sorted(db.carried.get(k, [])))}
                for k in ("a1", "b2")]
    spec = BrowserSpec(app="tag_browser", title="Sessions", source=source,
                       columns=[Column("session_id", "Session"), Column("tags", "Tags")],
                       tags=TagEditing("session", "session_id"), row_key="session_id")
    widget = BrowserWidget(spec, db=client, folder=tmp_path)
    widget.show()
    try:
        assert gui.pump(lambda: len(widget.table.rows) == 2)
        widget.select_rows([0, 1])
        dialog = widget.tags_button.click() or widget._dialog
        assert isinstance(dialog, TagDialog) and gui.pump(lambda: dialog.work.is_read)
        settled(dialog)
        assert dialog.lines_text() == [("qc:pass", "1 of 2")]
        dialog.choose_tag("qc:pass")
        dialog.add_all_button.click()
        settled(dialog)
        dialog.close_button.click()
        assert gui.pump(lambda: len(reads) == 2)             # the rows were read again
        assert gui.pump(lambda: gui.cells(widget, 1) == ["qc:pass", "qc:pass"])
        assert len(widget.selected_rows()) == 2              # and are still chosen
        # closed without a change: nothing is read again
        widget.open_tags().close_button.click()
        gui.idle(0.2)
        assert len(reads) == 2
        # more rows than tags are changed for at once: said, with the reason
        many = BrowserSpec(app="tag_browser", title="Sessions",
                           source=lambda db: [{"session_id": str(i)} for i in range(300)],
                           columns=[Column("session_id", "Session")],
                           tags=TagEditing("session", "session_id"))
        big = BrowserWidget(many, db=client, folder=tmp_path)
        assert gui.pump(lambda: len(big.table.rows) == 300)
        big.view.selectAll()
        assert big.open_tags() is None and "at most 200 rows at once" in big.status_text()
        big.shutdown()
    finally:
        widget.shutdown()
        widget.deleteLater()
        gui.pump()


# ---------------------------------------------------------------------------
# Against a real database: the client's own methods, the database's own rules
# ---------------------------------------------------------------------------

@pytest.mark.skipif(not TEST_DB, reason="CARASLABDB_TEST_DB not set")
def test_tags_are_changed_through_the_client_and_the_database_decides(world, opened):
    db = world.db
    other = db.add_session(subject_id=world.subject, label="s2", storage_root_id=world.root,
                           relative_path=f"{world.subject}/s2")
    made = T.TagWork(db, "session", [world.session, other])
    dialog = opened(made)
    assert made.has_person() and "qc:pass" in made.offered() and "stage:raw" not in made.offered()
    assert dialog.lines_text() == []

    dialog.tag_box.setEditText("QC:Pass")
    dialog.add_button.click()
    settled(dialog)
    assert dialog.lines_text() == [("qc:pass", "all 2")]
    assert db.get_entity_tags("session", other).column("tag") == ["qc:pass"]
    assert db.get_entity_tags("session", other)[0]["applied_by"] == world.person

    # one value per row: the database replaces it
    assert all(o.ok for o in made.add("qc:fail", ids=[other]))
    assert db.get_entity_tags("session", other).column("tag") == ["qc:fail"]
    assert db.get_entity_tags("session", world.session).column("tag") == ["qc:pass"]

    # a namespace whose tags stay: the removal is the database's to refuse, in its words
    cohort = "cohort:" + world.subject.lower().replace("-", "_")
    assert made.judge(cohort).state == "new"
    assert all(o.ok for o in made.add(cohort, ids=[world.session]))
    refused = made.remove(cohort)
    assert [o.ok for o in refused] == [False] and refused[0].message
    assert "CONTEXT" not in refused[0].message and "\n" not in refused[0].message
    assert cohort in db.get_entity_tags("session", world.session).column("tag")

    # a closed vocabulary takes no new value from here, and the database agrees
    assert made.judge("qc:" + world.subject.lower().replace("-", "_")).state == "refused"
    assert all(o.ok for o in made.remove("qc:fail"))
    assert db.get_entity_tags("session", other).column("tag") == []
    history = db.get_entity_tags("session", other, history=True)
    assert [(r["tag"], r["op"]) for r in history][-1] == ("qc:fail", "remove")
