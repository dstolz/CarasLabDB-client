"""expect= on the in-place updates, and the path-prefix searches.

Need a database (CARASLABDB_TEST_DB, see conftest.py).
"""

import dataclasses
import datetime
import threading
from typing import Any, Callable

import pytest
from conftest import TEST_DB, World, connect, raises, sha, unique, when

pytestmark = pytest.mark.skipif(not TEST_DB, reason="CARASLABDB_TEST_DB is not set")


@dataclasses.dataclass
class Case:
    """One update method, and one row of its own to edit."""

    table: str
    key: dict                   # column -> value of the row
    update: Callable            # update(db, value, expect=, key=None): writes `written`
    written: str                # the column update() writes
    held: str                   # another column, which somebody else changes
    held_values: tuple          # (as stored, as somebody else makes it)
    nullable: str | None        # a column that is NULL on the new row
    nullable_value: Any = None  # a value to give it
    not_found: str = ""
    missing_key: dict = dataclasses.field(default_factory=dict)
    read: Callable | None = None    # the row as its getter returns it, under table column names


def _key_sql(key):
    return " AND ".join(f"{column} = %s" for column in key), list(key.values())


def text(db, case, column):
    where, params = _key_sql(case.key)
    return db.run_query(f"SELECT {column}::text AS v FROM lab.{case.table} WHERE {where}",
                        params)[0]["v"]


def set_column(db, case, column, value):
    """Somebody else's change, made with SQL of its own on another connection."""
    where, params = _key_sql(case.key)
    db.run_command(f"UPDATE lab.{case.table} SET {column} = %s WHERE {where}", [value] + params)


def history(db, case):
    return db.run_query("SELECT count(*) AS n FROM lab.row_history WHERE table_name = %s",
                        [case.table])[0]["n"]


def one(rows, **match):
    found = [r for r in rows if all(r[k] == v for k, v in match.items())]
    assert len(found) == 1
    return found[0]


def subject_case(w):
    return Case(
        "subject", {"subject_id": w.subject},
        lambda db, v, expect, key=w.subject: db.update_subject(key, notes=v, expect=expect),
        "notes", "sex", ("F", "M"), "strain", "wild-type", "subjectNotFound",
        {"key": unique("G-")},
        lambda db: db.get_subjects(subject_id=w.subject)[0])


def session_case(w):
    return Case(
        "session", {"session_id": w.session},
        lambda db, v, expect, key=w.session: db.update_session(key, notes=v, expect=expect),
        "notes", "label", ("s1", "s1-renamed"), "rig", "rig-B", "sessionNotFound",
        {"key": "00000000-0000-0000-0000-00000000dead"},
        lambda db: db.get_sessions(session_id=w.session)[0])


def project_case(w):
    name = w.db.run_query("SELECT name FROM lab.project WHERE project_id = %s",
                          [w.project])[0]["name"]
    return Case(
        "project", {"project_id": w.project},
        lambda db, v, expect, key=w.project: db.update_project(key, notes=v, expect=expect),
        "notes", "name", (name, name + " b"), "description", "tonotopy", "projectNotFound",
        {"key": "00000000-0000-0000-0000-00000000dead"},
        lambda db: db.get_projects(project_id=w.project)[0])


def project_member_case(w):
    w.db.add_project_member(project_id=w.project, person_id=w.person)

    def update(db, v, expect, key=w.person):
        db.update_project_member(project_id=w.project, person_id=key, role=v, expect=expect)

    return Case(
        "project_member", {"project_id": w.project, "person_id": w.person}, update,
        "role", "role", (None, "analyst"), None, None, "projectMemberNotFound",
        {"key": "00000000-0000-0000-0000-00000000dead"},
        lambda db: one(db.get_project_members(project_id=w.project), person_id=w.person))


def project_artifact_case(w):
    aid = w.db.add_project_artifact(project_id=w.project, title="log", kind="url",
                                    uri="https://example.org/a")
    return Case(
        "project_artifact", {"project_artifact_id": aid},
        lambda db, v, expect, key=aid: db.update_project_artifact(key, title=v, expect=expect),
        "title", "uri", ("https://example.org/a", "https://example.org/b"), "description",
        "surgery log", "projectArtifactNotFound", {"key": "00000000-0000-0000-0000-00000000dead"},
        lambda db: one(db.get_project_artifacts(project_id=w.project), project_artifact_id=aid))


def breeder_pair_case(w):
    pair = unique("P")
    w.db.add_breeder_pair(pair_code=pair, arrived_on="2026-07-02")
    return Case(
        "breeder_pair", {"pair_code": pair},
        lambda db, v, expect, key=pair: db.update_breeder_pair(key, notes=v, expect=expect),
        "notes", "arrived_on", (datetime.date(2026, 7, 2), datetime.date(2026, 7, 3)),
        "retired_on", datetime.date(2026, 12, 1), "breederPairNotFound", {"key": unique("P")},
        lambda db: one(db.get_breeder_pairs(), pair_code=pair))


def litter_case(w):
    litter = unique("L-")
    w.db.add_litter(litter_id=litter, n_pups=4)
    return Case(
        "litter", {"litter_id": litter},
        lambda db, v, expect, key=litter: db.update_litter(key, notes=v, expect=expect),
        "notes", "n_pups", (4, 5), "born_on", datetime.date(2026, 7, 4), "litterNotFound",
        {"key": unique("L-")},
        lambda db: one(db.get_litters(), litter_id=litter))


def protocol_case(w):
    code = unique("R-")
    w.db.add_protocol(code=code, expires_on="2029-06-01")
    return Case(
        "protocol", {"code": code},
        lambda db, v, expect, key=code: db.update_protocol(key, title=v, expect=expect),
        "title", "expires_on", (datetime.date(2029, 6, 1), datetime.date(2030, 6, 1)),
        "description", "amended", "protocolNotFound", {"key": unique("R-")},
        lambda db: one(db.get_protocols(), code=code))


def scan_directory_case(w):
    directory = w.db.add_scan_directory(
        storage_root_id=w.root, relative_path="rig/" + unique(), layout="intan",
        time_zone="America/New_York", scan_interval_min=60, window_start="22:00",
        window_end="04:00")

    def read(db):
        row = dict(db.get_scan_directories(scan_directory_id=directory)[0])
        row["window_start"] = row.pop("window_start_text")
        row["window_end"] = row.pop("window_end_text")
        return row

    return Case(
        "scan_directory", {"scan_directory_id": directory},
        lambda db, v, expect, key=directory: db.update_scan_directory(key, notes=v, expect=expect),
        "notes", "scan_interval_min", (60, 1440), "rig", "rig-B", "scanDirectoryNotFound",
        {"key": 2000000000}, read)


def tag_namespace_case(w):
    name = unique("ns")
    w.db.add_tag_namespace(namespace=name, mutability="mutable", cardinality="multi",
                           applies_to=["subject", "event"])
    return Case(
        "tag_namespace", {"namespace": name},
        lambda db, v, expect, key=name: db.update_tag_namespace(key, description=v,
                                                                expect=expect),
        "description", "cardinality", ("multi", "single"), None, None, "tagNamespaceNotFound",
        {"key": unique("ns")},
        lambda db: one(db.get_tag_namespaces(), namespace=name))


def variable_case(w):
    name = unique("v")
    w.db.define_variable(name, value_type="number", description="depth")
    return Case(
        "variable", {"name": name},
        lambda db, v, expect, key=name: db.update_variable_definition(key, label=v,
                                                                      expect=expect),
        "label", "description", ("depth", "below the pia"), "units", None,
        "variableNotFound", {"key": unique("v")},
        lambda db: one(db.get_variable_definitions(), name=name))


CASES = [subject_case, session_case, project_case, project_member_case, project_artifact_case,
         breeder_pair_case, litter_case, protocol_case, scan_directory_case, tag_namespace_case,
         variable_case]


@pytest.fixture(params=CASES, ids=[c.__name__.removesuffix("_case") for c in CASES])
def case(request, world):
    return request.param(world)


@pytest.fixture()
def other():
    client = connect()
    yield client
    client.disconnect()


def test_expect_that_holds_is_written(world, case):
    db = world.db
    case.update(db, "first", {case.held: case.held_values[0]})
    assert text(db, case, case.written) == "first"
    # The expected column may be the one written.
    case.update(db, "second", {case.written: "first"})
    assert text(db, case, case.written) == "second"


def test_the_login_that_added_a_record_can_be_expected(world, case):
    # every table whose rows carry created_login lists it for expect=
    db = world.db
    row = case.read(db)
    if "created_login" not in row:
        return  # this table's rows carry no login
    assert row["created_login"], row
    case.update(db, "by the same login", {"created_login": row["created_login"]})
    assert text(db, case, case.written) == "by the same login"
    with raises("rowChanged"):
        case.update(db, "by another", {"created_login": "nobody_at_all"})
    assert text(db, case, case.written) == "by the same login"


def test_what_the_getter_returns_can_be_expected(world, case):
    db = world.db
    row = case.read(db)
    columns = [c for c in row if c not in ("storage_root", "is_expired")]
    expect = {}
    for column in columns:
        try:
            case.update(db, "from the getter", {column: row[column]})
        except Exception as error:  # a computed column of the getter's view
            assert getattr(error, "identifier", "") == "invalidValue", (column, error)
            continue
        expect[column] = row[column]
        row = case.read(db)
    assert case.held in expect
    case.update(db, "all at once", {k: case.read(db)[k] for k in expect})
    assert text(db, case, case.written) == "all at once"


def test_a_column_changed_by_another_connection_stops_the_write(world, case, other):
    db = world.db
    loaded = case.held_values[0]
    if case.held == case.written:
        set_column(other, case, case.held, case.held_values[1])
    else:
        case.update(db, "loaded", {case.held: loaded})
        set_column(other, case, case.held, case.held_values[1])
    before = (text(db, case, case.written), history(db, case))
    with raises("rowChanged") as info:
        case.update(db, "mine", {case.held: loaded})
    message = str(info.value)
    assert case.held in message
    assert f'"{text(db, case, case.held)}"' in message
    assert "Nothing was written" in message
    assert (text(db, case, case.written), history(db, case)) == before


def test_expecting_no_value(world, case, other):
    db = world.db
    column = case.nullable or case.written
    value = case.nullable_value or "given"
    if column == case.written:
        set_column(other, case, column, None)
    case.update(db, "a", {column: None})
    if column != case.written:
        set_column(other, case, column, value)
    before = (text(db, case, case.written), history(db, case))
    with raises("rowChanged") as info:
        case.update(db, "b", {column: None})
    assert column in str(info.value)
    assert (text(db, case, case.written), history(db, case)) == before
    if column == case.written:
        value = "a"
    case.update(db, "c", {column: value})
    set_column(other, case, column, None)
    with raises("rowChanged") as info:
        case.update(db, "d", {column: value})
    assert f"{column} holds no value (NULL)" in str(info.value)


def test_an_unknown_column_is_refused_before_anything_is_sent(world, case):
    db = world.db
    before = history(db, case)
    for expect in ({"nope": 1}, {"notes; DROP TABLE lab.subject": 1}, ["notes"]):
        with raises("invalidValue"):
            case.update(db, "x", expect)
    assert history(db, case) == before


def test_a_key_that_matches_nothing_is_still_not_found(world, case):
    db = world.db
    for expect in ({case.held: case.held_values[0]}, {case.written: None}):
        with raises(case.not_found):
            case.update(db, "x", expect, **case.missing_key)


def test_a_change_committed_while_the_update_waits_is_seen(world, other):
    """The comparison is in the UPDATE: it is made against the row as committed."""
    db = world.db
    db.update_subject(world.subject, notes="loaded")
    raised = []

    def edit():
        try:
            db.update_subject(world.subject, notes="mine", expect={"notes": "loaded"})
        except Exception as error:
            raised.append(error)

    with other.connection.transaction():
        other.run_command("UPDATE lab.subject SET notes = 'theirs' WHERE subject_id = %s",
                          [world.subject])
        thread = threading.Thread(target=edit)
        thread.start()
        thread.join(1.0)
        assert thread.is_alive(), "the update waits for the other transaction"
    thread.join(30)
    assert [e.identifier for e in raised] == ["rowChanged"]
    assert world.text("SELECT notes AS v FROM lab.subject WHERE subject_id = %s",
                      [world.subject]) == "theirs"


def test_times_compare_to_the_microsecond_and_need_a_zone(world):
    db = world.db
    started = when(10, 0, 123457)
    db.update_session(world.session, started_at=started)
    loaded = db.get_sessions(session_id=world.session)[0]["started_at"]
    db.update_session(world.session, rig="a", expect={"started_at": loaded})
    db.update_session(world.session, rig="b",
                      expect={"started_at": started.astimezone(datetime.UTC)})
    with raises("rowChanged"):
        db.update_session(world.session, rig="c",
                          expect={"started_at": started + datetime.timedelta(microseconds=1)})
    with raises("unzonedTime"):
        db.update_session(world.session, rig="c",
                          expect={"started_at": started.replace(tzinfo=None)})
    with raises("invalidValue"):
        db.update_session(world.session, rig="c", expect={"started_at": str(started)})
    assert world.text("SELECT rig AS v FROM lab.session WHERE session_id = %s",
                      [world.session]) == "b"


def test_numbers_dates_and_lists_compare_exactly(world):
    db = world.db
    code, pair = unique("R-"), unique("P")
    db.add_protocol(code=code)
    db.set_protocol_species_limit(code, "meriones_unguiculatus", 2000000001)
    for wrong in (2000000000, 2000000002):
        with raises("rowChanged"):
            db.set_protocol_species_limit(code, "meriones_unguiculatus", 5,
                                          expect={"approved_n": wrong})
    with raises("invalidValue"):
        db.set_protocol_species_limit(code, "meriones_unguiculatus", 5,
                                      expect={"approved_n": 2000000001.4})
    db.set_protocol_species_limit(code, "meriones_unguiculatus", 2000000002,
                                  expect={"approved_n": 2000000001})
    db.add_breeder_pair(pair_code=pair, arrived_on="2026-07-02")
    db.update_breeder_pair(pair, notes="a", expect={"arrived_on": "2026-07-02"})
    with raises("rowChanged"):
        db.update_breeder_pair(pair, notes="b", expect={"arrived_on": "2026-07-01"})

    ns = unique("ns")
    db.add_tag_namespace(namespace=ns, mutability="mutable", cardinality="multi",
                         applies_to=["subject", "event"])
    loaded = one(db.get_tag_namespaces(), namespace=ns)["applies_to"]
    db.update_tag_namespace(ns, applies_to=["event", "subject", "session"],
                            expect={"applies_to": loaded})
    with raises("rowChanged"):
        db.update_tag_namespace(ns, description="x", expect={"applies_to": loaded})


def limit(db, code):
    return db.run_query(
        "SELECT approved_n, note FROM lab.protocol_species_limit WHERE protocol_code = %s",
        [code])


def test_an_approved_number_expected_as_not_there(world, other):
    db = world.db
    code = unique("R-")
    db.add_protocol(code=code)
    gerbil = "meriones_unguiculatus"
    # Expecting a number, or anything of a row, where there is none: nothing is added.
    for expect in ({"approved_n": 5}, {"note": None}, {"approved_n": None, "note": "x"}):
        with raises("rowChanged") as info:
            db.set_protocol_species_limit(code, gerbil, 10, expect=expect)
        assert "there is no approved number" in str(info.value)
    assert list(limit(db, code)) == []
    db.set_protocol_species_limit(code, gerbil, 10, note="first", expect={"approved_n": None})
    # The second person to add the first number.
    with raises("rowChanged") as info:
        other.set_protocol_species_limit(code, gerbil, 20, expect={"approved_n": None})
    assert 'approved_n holds "10"' in str(info.value)
    assert [dict(r) for r in limit(db, code)] == [{"approved_n": 10, "note": "first"}]
    # A change of the row that is there.
    other.set_protocol_species_limit(code, gerbil, 20, expect={"approved_n": 10, "note": "first"})
    with raises("rowChanged") as info:
        db.set_protocol_species_limit(code, gerbil, 30, expect={"approved_n": 10})
    assert 'approved_n holds "20"' in str(info.value)
    with raises("invalidValue"):
        db.set_protocol_species_limit(code, gerbil, 30, expect={"nope": 1})
    db.set_protocol_species_limit(code, gerbil, 30, clear="note", expect={"note": "first"})
    assert [dict(r) for r in limit(db, code)] == [{"approved_n": 30, "note": None}]
    with raises("rowChanged"):
        db.set_protocol_species_limit(code, gerbil, 40, expect={"note": "first"})


# ---------------------------------------------------------------------------
# Path prefixes
# ---------------------------------------------------------------------------

PATHS = ["p/a%b.dat", "p/a_b.dat", "p/axb.dat", "p/a b.dat", "p/a~b.dat", "p/a~",
         "p/ab.dat", "p/ab.data", "q/ab.dat", "P/ab.dat", "~/z.dat"]


def prefixes():
    out = ["", "p", "p/", "p/a", "p/a%", "p/a_", "p/a ", "p/a~", "p/a~~", "~", "P/",
           "p/é", "p/a\x7f", "p/a%%", "%", "_"]
    for path in PATHS:
        out += [path, path[:-1], path + "x", path + " ", path + "~"]
    return out


def test_path_prefixes_find_what_starts_with_them(world: World):
    db = world.db
    event = world.recording()
    stored = []
    for n, path in enumerate(PATHS):
        db.add_artifact(produced_by_event_id=event, storage_root_id=world.root,
                        relative_path=path, checksum=sha(f"{world.subject}{n}"),
                        session_id=world.session)
        stored.append(path)
    directory = db.add_scan_directory(storage_root_id=world.root, relative_path="scan",
                                      layout="intan", time_zone="America/New_York",
                                      scan_interval_min=60)
    run = db.run_query(
        "INSERT INTO lab.scan_run (scan_directory_id, command, mode, tool_version, host) "
        "VALUES (%s, 'run', 'report', 'test', 'here') RETURNING scan_run_id",
        [directory])[0]["scan_run_id"]
    for path in PATHS:
        db.run_command(
            "INSERT INTO lab.scan_file (scan_run_id, storage_root_id, relative_path, "
            "size_bytes, mtime_ns, group_key, status, reason_code, reason) VALUES "
            "(%s, %s, %s, 12, 1, 'g', 'held', 'would_correct', 'a person must look')",
            [run, world.root, path])
    for prefix in prefixes():
        want = sorted(p for p in stored if p.startswith(prefix))
        got = db.get_artifacts(storage_root_id=world.root, path_prefix=prefix)
        assert sorted(r["relative_path"] for r in got) == want, repr(prefix)
        got = db.get_scan_files(storage_root_id=world.root, path_prefix=prefix)
        assert sorted(r["relative_path"] for r in got) == want, repr(prefix)


def test_a_path_prefix_can_use_the_path_index(world, monkeypatch):
    db = world.db
    sent = []
    fetch = db._fetch

    def recording(sql, params=None):
        sent.append((sql, params))
        return fetch(sql, params)

    monkeypatch.setattr(db, "_fetch", recording)
    prefix = "p/" + unique()
    db.get_artifacts(path_prefix=prefix, active_only=False)
    sql, params = sent[-1]
    assert "starts_with(relative_path" in sql
    with db.connection.transaction(force_rollback=True):
        # A scratch database's table is small enough to be read whole.
        db.run_command("SET LOCAL enable_seqscan = off")
        plan = "\n".join(r["QUERY PLAN"] for r in fetch("EXPLAIN " + sql, params))
    assert "ix_artifact_path " in plan + " ", plan
    # PostgreSQL 15 and later derive a range from starts_with by themselves, 14
    # does not: what is looked for is the client's own upper bound, the DEL
    # after the prefix, in the condition the index is searched with.
    assert any("Index Cond" in line and prefix + "\x7f" in line
               for line in plan.splitlines()), plan
