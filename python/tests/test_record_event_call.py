"""record_event without a database: what it sends to lab.fn_record_event.

The client checks its arguments and makes one call of the server function
(docs/architecture.md section 5). A stub stands in for the connection, so
these tests read the one statement and the JSON text it carries.
"""

import datetime
import decimal
import json
import zoneinfo

import pytest

from caraslabdb import CarasLabDB, JsonText
from caraslabdb import _events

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

    def __init__(self, sqlstate):
        super().__init__("the reason")
        self.sqlstate = sqlstate


@pytest.mark.parametrize("sqlstate, identifier", [
    ("CLB01", "idConflict"), ("CLB02", "invalidValue"), ("CLB04", "fileWithdrawn")])
def test_the_functions_own_errors_become_the_clients(sqlstate, identifier):
    error = _events._record_event_error(Raised(sqlstate))
    assert error.identifier == identifier
    assert "the reason" in str(error)
    assert "detail.status" in str(error)                  # the database's DETAIL is kept


@pytest.mark.parametrize("sqlstate", ["23503", "40P01", "42501", None])
def test_every_other_database_error_is_left_as_it_is(sqlstate):
    error = Raised(sqlstate)
    assert _events._record_event_error(error) is error
