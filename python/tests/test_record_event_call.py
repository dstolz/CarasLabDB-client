"""What the writes that are one call of a server function send, without a database.

record_event (lab.fn_record_event), the corrections, a move and a copy: the
client checks its arguments and makes one call of the server function
(docs/architecture.md section 5). A stub stands in for the connection, so
these tests read the one statement and the JSON text it carries.
"""

import contextlib
import datetime
import decimal
import json
import zoneinfo

import pytest

from caraslabdb import CarasLabDB, CarasLabDBWarning, JsonText
from caraslabdb import _errors

from conftest import raises, sha

ZONE = zoneinfo.ZoneInfo("America/New_York")
EVENT = "11111111-2222-4333-8444-555555555555"
PERSON = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
ARTIFACT = "99999999-8888-4777-8666-555555555555"


class Stub(CarasLabDB):
    """A client with no connection: every statement it would send is kept."""

    def __init__(self):                       # no connection: the parent would open one
        self.schema = "lab"
        self.current_person_id = PERSON
        self.sent = []

    def _fetch(self, sql, params=None):
        self.sent.append((sql, params))
        return [{"answer": {"event_id": EVENT, "outcome": "inserted",
                            "outputs": [{"artifact_id": ARTIFACT, "unchanged": True}],
                            "skipped_inputs": [], "skipped_replaces": [ARTIFACT]}}]


def record(db, **more):
    args = dict(event_id=EVENT, digest=sha("x").upper(),
                occurred_at=datetime.datetime(2026, 7, 2, 10, tzinfo=ZONE))
    args.update(more)
    return db.record_event("analysis", **args)


def test_one_call_of_the_server_function_with_the_record_as_json():
    db = Stub()
    out = record(db, session_id=EVENT, detail={"pipeline_name": "p", "status": "running"},
                 inputs=[{"artifact_id": ARTIFACT, "role": "raw"}],
                 outputs=[{"storage_root_id": 3, "relative_path": "a\\b.mat",
                           "checksum": sha("c"), "replaces": ARTIFACT}],
                 missing_inputs="skip")
    assert len(db.sent) == 1
    sql, params = db.sent[0]
    assert "lab.fn_record_event(%s::jsonb, %s, %s)" in sql
    text, digest, skip = params
    assert (digest, skip) == (sha("x"), True)           # lower case, as the table keeps it
    record_sent = json.loads(text)
    assert record_sent == {
        "event_id": EVENT, "event_type": "analysis", "session_id": EVENT,
        "occurred_at": "2026-07-02T10:00:00-04:00", "recorded_by": PERSON,
        "detail": {"pipeline_name": "p", "status": "running"},
        "inputs": [{"artifact_id": ARTIFACT, "role": "raw"}],
        "outputs": [{"storage_root_id": 3, "relative_path": "a\\b.mat",
                     "checksum": sha("c"), "replaces": ARTIFACT}]}
    # The answer is returned as the dict the client has always returned.
    assert out == {"event_id": EVENT, "outcome": "inserted", "output_ids": [ARTIFACT],
                   "unchanged": [True], "skipped_inputs": [], "skipped_replaces": [ARTIFACT]}


def test_every_number_keeps_all_its_digits():
    db = Stub()
    big = 2**63 + 12345                                   # more than a bigint holds
    record(db, attributes={"gain": decimal.Decimal("0.19500"), "big": big,
                           "third": 1 / 3, "whole": 72.0},
           detail={"parameters": JsonText('{"Th": [9, 3], "fs": 30000.0, "gain": 0.19500}'),
                   "environment": {"snr": decimal.Decimal("12.3400000000000000001")}},
           outputs=[{"storage_root_id": 1, "relative_path": "x", "checksum": sha("c"),
                     "size_bytes": 2**62}])
    text = db.sent[0][1][0]
    # Read back with every number as text: nothing went through a double.
    sent = json.loads(text, parse_float=decimal.Decimal, parse_int=int)
    assert sent["attributes"]["gain"] == decimal.Decimal("0.19500")
    assert str(sent["attributes"]["gain"]) == "0.19500"
    assert sent["attributes"]["big"] == big
    assert sent["attributes"]["third"] == decimal.Decimal(repr(1 / 3))
    assert "72.0" not in text.replace("30000.0", "")      # a whole float is the whole number
    assert str(sent["detail"]["environment"]["snr"]) == "12.3400000000000000001"
    assert sent["outputs"][0]["size_bytes"] == 2**62
    # A JsonText goes in as written, spaces and trailing zeros included.
    assert '{"Th": [9, 3], "fs": 30000.0, "gain": 0.19500}' in text


def test_a_time_must_state_its_zone_and_nothing_is_sent():
    db = Stub()
    naive = datetime.datetime(2026, 7, 2, 10)
    with raises("unzonedTime"):
        record(db, occurred_at=naive)
    with raises("unzonedTime"):
        record(db, detail={"started_at": naive})
    with raises("unzonedTime"):
        record(db, recorded_at=naive)
    with raises("invalidValue"):
        record(db, detail={"finished_at": "2026-07-02 10:05"})   # text is not an instant
    assert db.sent == []


def test_a_fraction_in_a_whole_number_column_is_refused_before_any_call():
    db = Stub()
    with raises("invalidValue"):
        record(db, outputs=[{"storage_root_id": 1, "relative_path": "x", "checksum": sha("c"),
                             "size_bytes": 10.5}])
    with raises("invalidValue"):
        db.record_event("recording", event_id=EVENT, digest=sha("d"),
                        occurred_at=datetime.datetime(2026, 7, 2, 10, tzinfo=ZONE),
                        detail={"n_channels": 4.5})
    assert db.sent == []


class Raised(Exception):
    """What psycopg raises, as far as the client looks at it."""

    class diag:                                           # noqa: N801
        message_primary = "the reason"
        message_detail = '[{"field": "detail.status", "problem": "bad"}]'
        message_hint = "what to do"

    def __init__(self, sqlstate):
        super().__init__("the reason")
        self.sqlstate = sqlstate


@pytest.mark.parametrize("sqlstate, identifier", [
    ("CLB01", "idConflict"), ("CLB02", "invalidValue"), ("CLB04", "fileWithdrawn"),
    ("CLB05", "eventNotFound"), ("CLB06", "artifactNotFound"), ("CLB07", "checksumMismatch"),
    ("CLB08", "fileRecordedGone"), ("CLB09", "detailNotFound"),
    ("CLB10", "entryWithdrawn"), ("CLB11", "colonyInMasterLog")])
def test_the_functions_own_errors_become_the_clients(sqlstate, identifier):
    error = _errors.own_error(Raised(sqlstate))
    assert error.identifier == identifier
    assert "the reason" in str(error)
    assert "detail.status" in str(error)                  # the database's DETAIL is kept
    assert ("what to do" in str(error)) == (sqlstate in ("CLB10", "CLB11"))


@pytest.mark.parametrize("sqlstate", ["23503", "40P01", "42501", None])
def test_every_other_database_error_is_left_as_it_is(sqlstate):
    error = Raised(sqlstate)
    assert _errors.own_error(error) is error


# ---------------------------------------------------------------------------
# Corrections, moves and copies: argument checks and one call each
# ---------------------------------------------------------------------------

class Answers(Stub):
    """A Stub whose server functions answer ANSWER; its transactions hold nothing."""

    def __init__(self, answer):
        super().__init__()
        self.answer = answer

    def _fetch(self, sql, params=None):
        self.sent.append((sql, params))
        return [{"answer": self.answer}]

    def _transaction(self):
        return contextlib.nullcontext()


def test_a_correction_of_an_event_is_one_call():
    db = Answers({"event_id": ARTIFACT, "inputs_carried": 0, "tags_carried": [],
                  "retired_tags": [], "artifacts": []})
    assert db.supersede_event(EVENT, notes="x", detail_overrides={"weight_g": 71.9,
                                                                  "water_ml": None}) == ARTIFACT
    at = datetime.datetime(2026, 7, 2, 10, tzinfo=ZONE)
    assert db.add_husbandry_event(occurred_at=at, measure="weight", weight_g=72.0,
                                  supersedes=EVENT, carry_inputs=False) == ARTIFACT
    (sql, change), (_, whole) = db.sent
    assert "lab.fn_supersede_event(%s::uuid, %s::jsonb, %s::jsonb, %s, %s, %s::uuid)" in sql
    assert change == [EVENT, '{"notes": "x"}', '{"weight_g": 71.9, "water_ml": null}',
                      True, True, PERSON]
    assert [json.loads(whole[1]), whole[2:]] == [
        {"event_type": "husbandry", "occurred_at": "2026-07-02T10:00:00-04:00",
         "recorded_by": PERSON},
        ['{"measure": "weight", "weight_g": 72}', False, False, PERSON]]


def test_a_correction_of_an_artifact_is_one_call():
    db = Answers({"artifact_id": EVENT, "tags_carried": [], "retired_tags": ["topic:x"]})
    with pytest.warns(CarasLabDBWarning, match=f"artifact {EVENT} supersedes {ARTIFACT}, whose "
                                               r"retired tag\(s\) topic:x were not carried"):
        assert db.supersede_artifact(ARTIFACT, overrides={"format": None}) == EVENT
    sql, params = db.sent[0]
    assert "lab.fn_supersede_artifact(%s::uuid, %s::jsonb, %s, %s::uuid)" in sql
    assert params == [ARTIFACT, '{"format": null}', True, PERSON]


@pytest.mark.parametrize("what, id_name", [("move", "artifact_id"), ("copy", "source_artifact_id")])
def test_a_move_and_a_copy_are_one_call(what, id_name):
    ids = {"move": ("successor_artifact_id", "disposition_id"),
           "copy": ("copy_artifact_id", "copy_id")}[what]
    answer = {ids[0]: EVENT, "registered": True, "verification_id": 7, ids[1]: 3,
              "tags_carried": ["tag:pilot"], "variables_carried": 0, "not_carried": []}
    db = Answers(answer)
    at = datetime.datetime(2026, 7, 2, 10, tzinfo=ZONE)
    more = {"occurred_at": at} if what == "move" else {}
    out = getattr(db, "record_artifact_" + what)(
        ARTIFACT, storage_root_id=3, relative_path="a\\b.dat", observed_checksum=sha("c"),
        verified_at=at, **more)
    assert out == answer and list(out) == list(answer) and len(db.sent) == 1
    sql, params = db.sent[0]
    assert f"lab.fn_record_artifact_{what}(%s::jsonb)" in sql
    stamp = "2026-07-02T10:00:00-04:00"
    assert json.loads(params[0]) == {
        id_name: ARTIFACT, "storage_root_id": 3, "relative_path": "a\\b.dat",
        "observed_checksum": sha("c"), "verified_at": stamp, "recorded_by": PERSON,
        **({"occurred_at": stamp} if what == "move" else {})}
