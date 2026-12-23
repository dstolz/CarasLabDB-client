"""The breeding colony and the IACUC protocols: pairs, litters, protocols and the protocol log."""

from __future__ import annotations

import decimal
import math
import numbers
from collections.abc import Mapping
from typing import Any

from . import _values as V
from ._errors import CarasLabDBError
from ._reference import _apply_clear, _set
from ._rows import Rows


def _attributes(value: Any) -> Any:
    """attributes= of an assignment: None, a dict, or JsonText (sent as written)."""
    if not V.is_provided(value):
        return None
    if isinstance(value, (dict, V.JsonText)):
        return value
    raise V.invalid("attributes must be a dict or JsonText (a JSON object), "
                    f"not a {type(value).__name__}.")


def _pups(value: Any) -> V.JsonText:
    """The pups of a litter as the JSON list lab.fn_add_litter_pups takes."""
    if V.is_frame(value):
        value = V.frame_records(value, ("subject_id", "sex", "birth_weight_g"))
    if isinstance(value, str):
        value = [value]
    out, no_id, bad_sex, bad_weight = [], [], [], []
    for n, pup in enumerate(value, 1):
        pup = dict(pup) if isinstance(pup, Mapping) else {"subject_id": pup}
        other = [str(k) for k in pup if k not in ("subject_id", "sex", "birth_weight_g")]
        if other:
            raise V.invalid("A pup has a subject_id, a sex and a birth_weight_g, not "
                            + ", ".join(other) + ".")
        item: dict = {}
        for key in ("subject_id", "sex"):
            text = V.plain(pup.get(key))
            if V.is_provided(text) and not isinstance(text, str):
                raise V.invalid(f"{key} must hold text.")
            if V.is_provided(text) and text.strip():
                item[key] = text
        weight = V.plain(pup.get("birth_weight_g"))
        if V.is_provided(weight):
            if isinstance(weight, bool) or not isinstance(weight, (numbers.Real, decimal.Decimal)):
                raise V.invalid("birth_weight_g must be a number "
                                "(None or NaN where it was not measured).")
            if not (math.isfinite(weight) and weight > 0):
                bad_weight.append(n)
            else:
                item["birth_weight_g"] = weight
        if "subject_id" not in item:
            no_id.append(n)
        if item.get("sex", "U") not in ("F", "M", "U"):
            bad_sex.append(n)
        out.append(item)
    if not out:
        raise V.invalid("Give at least one pup.")
    for bad, problem in ((no_id, "have no subject_id"),
                         (bad_sex, "have a sex that is not F, M or U"),
                         (bad_weight, "have a birth_weight_g that is not a positive number")):
        if bad:
            raise V.invalid(f"Pup(s) {', '.join(map(str, bad))} {problem}. Nothing was written.")
    return V.JsonText(V.json_encode(out))


class Protocols:
    """Mixin: lab.breeder_pair, lab.litter, lab.protocol and lab.protocol_assignment."""

    def get_breeder_pairs(self, *, pair_code: str | None = None,
                          subject_id: str | None = None) -> Rows:
        """The breeder pairs (lab.breeder_pair), ordered by pair_code.

        subject_id keeps the pairs whose dam or sire that subject is. A
        filter left out (None) is not applied.
        """
        where = []
        subject_id = V.as_text(subject_id, "subject_id")
        if subject_id is not None:
            where.append(("(dam_subject_id = %s OR sire_subject_id = %s)", [subject_id, subject_id]))
        return self._select_from("breeder_pair", {"pair_code": V.as_text(pair_code, "pair_code")},
                                 order_by="pair_code", where=where)

    def get_litters(self, *, litter_id: str | None = None, pair_code: str | None = None) -> Rows:
        """The litters (lab.litter), ordered by pair_code, litter_number, litter_id.

        n_pups is the count the breeding record gives, which can be fewer
        than the animals filed under the litter; scheduled_wean_on is the
        date the record plans, not a wean that happened.
        """
        return self._select_from(
            "litter", {"litter_id": V.as_text(litter_id, "litter_id"),
                       "pair_code": V.as_text(pair_code, "pair_code")},
            order_by="pair_code, litter_number, litter_id")

    def get_protocols(self, *, code: str | None = None) -> Rows:
        """The IACUC protocols (lab.protocol), ordered by code.

        Each row has is_expired as well, the database's answer at its now()
        (lab.fn_protocol_expired: in force through expires_on, by the
        calendar date in America/New_York; None when expires_on is not
        recorded). The approved numbers per species are in get_protocol_usage.
        """
        clause, params = self._where({"code": V.as_text(code, "code")})
        return self._fetch(
            f"SELECT p.*, {self._t('fn_protocol_expired')}(p.expires_on) AS is_expired "
            f"FROM {self._t('protocol')} p{clause} ORDER BY p.code", params)

    def add_breeder_pair(self, *, pair_code: str, dam_subject_id: str | None = None,
                         sire_subject_id: str | None = None, arrived_on: Any = None,
                         retired_on: Any = None, notes: str | None = None,
                         created_by: str | None = None) -> str:
        """Insert a breeder pair (lab.breeder_pair); returns its pair_code.

        pair_code is the pair's code as the colony writes it; the database
        refuses a blank one or one with spaces at its ends. The dam and sire
        are subjects that exist; either may be left out (not recorded).
        arrived_on and retired_on are dates (or text written YYYY-MM-DD); a
        retired pair has retired_on. A pair is changed with
        update_breeder_pair; every change is in lab.row_history.
        """
        values = {"pair_code": V.as_text(pair_code, "pair_code")}
        _set(values, "dam_subject_id", V.as_text(dam_subject_id, "dam_subject_id"))
        _set(values, "sire_subject_id", V.as_text(sire_subject_id, "sire_subject_id"))
        _set(values, "arrived_on", V.as_date(arrived_on, "arrived_on"))
        _set(values, "retired_on", V.as_date(retired_on, "retired_on"))
        _set(values, "notes", V.as_text(notes, "notes"))
        _set(values, "created_by", self._by(created_by, "created_by"))
        return self._insert_returning("breeder_pair", values, "pair_code")

    def update_breeder_pair(self, pair_code: str, *, dam_subject_id: str | None = None,
                            sire_subject_id: str | None = None, arrived_on: Any = None,
                            retired_on: Any = None, notes: str | None = None,
                            clear: Any = None, expect: dict | None = None) -> None:
        """In-place update of a breeder pair (lab.row_history records the change).

        Only the arguments supplied are changed. clear= names columns to set
        to NULL, any of dam_subject_id, sire_subject_id, arrived_on,
        retired_on, notes. The pair_code and who created the pair are never
        changed. A code that matches no pair is "breederPairNotFound".

        expect= is {column: the value loaded for it}: the row is written only
        if each still holds it, decided in the UPDATE itself, so nobody's
        change between your read and your write is overwritten; otherwise
        "rowChanged", naming what each holds now, and nothing is written.
        None expects NULL; a time needs its zone.
        """
        values: dict = {}
        _set(values, "dam_subject_id", V.as_text(dam_subject_id, "dam_subject_id"))
        _set(values, "sire_subject_id", V.as_text(sire_subject_id, "sire_subject_id"))
        _set(values, "arrived_on", V.as_date(arrived_on, "arrived_on"))
        _set(values, "retired_on", V.as_date(retired_on, "retired_on"))
        _set(values, "notes", V.as_text(notes, "notes"))
        _apply_clear(values, clear, ("dam_subject_id", "sire_subject_id", "arrived_on",
                                     "retired_on", "notes"))
        expected = V.expected(expect, {
            "pair_code": "text", "dam_subject_id": "text", "sire_subject_id": "text",
            "arrived_on": "date", "retired_on": "date", "notes": "text", "created_at": "time",
            "created_by": "uuid", "created_login": "text"})
        if self._update("breeder_pair", values, "pair_code",
                        V.as_text(pair_code, "pair_code"), expected) == 0:
            raise CarasLabDBError("breederPairNotFound", f"No breeder pair with code {pair_code}.")

    def add_litter(self, *, litter_id: str, pair_code: str | None = None,
                   litter_number: int | None = None, born_on: Any = None,
                   n_pups: int | None = None, scheduled_wean_on: Any = None,
                   claimed_by: str | None = None, notes: str | None = None,
                   pups: Any = None, project_id: str | None = None,
                   species_code: str | None = None, created_by: str | None = None) -> str:
        """Insert a litter (lab.litter); returns its litter_id.

        n_pups is the count the breeding record gives, kept as the record has
        it. scheduled_wean_on is the date the record plans for weaning, not
        a wean that happened. claimed_by is a person_id. litter_number is the
        pair's 1st, 2nd, ... litter. A litter is changed with update_litter.

        pups adds the litter's pups in the same step (all of it or nothing),
        as add_litter_pups takes them; project_id and species_code are the
        pups' and are given only with them. n_pups is still the record's
        count: it is not worked out from pups.
        """
        with_pups = pups is not None and len(pups) > 0
        if not with_pups and (V.is_provided(project_id) or V.is_provided(species_code)):
            raise V.invalid("project_id and species_code are the pups': give them with pups.")
        values = {"litter_id": V.as_text(litter_id, "litter_id")}
        _set(values, "pair_code", V.as_text(pair_code, "pair_code"))
        _set(values, "litter_number", V.as_integer(litter_number, "litter_number", minimum=1))
        _set(values, "born_on", V.as_date(born_on, "born_on"))
        _set(values, "n_pups", V.as_integer(n_pups, "n_pups", minimum=0))
        _set(values, "scheduled_wean_on", V.as_date(scheduled_wean_on, "scheduled_wean_on"))
        _set(values, "claimed_by", V.check_uuid(claimed_by, "claimed_by"))
        _set(values, "notes", V.as_text(notes, "notes"))
        _set(values, "created_by", self._by(created_by, "created_by"))
        if not with_pups:
            return self._insert_returning("litter", values, "litter_id")
        with self._transaction():
            litter = self._insert_returning("litter", values, "litter_id")
            self.add_litter_pups(litter, pups, project_id=project_id,
                                 species_code=species_code, created_by=created_by)
        return litter

    def add_litter_pups(self, litter_id: str, pups: Any, *, project_id: str | None = None,
                        species_code: str | None = None, created_by: str | None = None) -> list:
        """Register the pups of a litter: a subject and a birth event each, all or none.

            ids = db.add_litter_pups("LITTER-ID-31", ["SUBJ-ID-0501", "SUBJ-ID-0502"],
                                     project_id=pid)
            ids = db.add_litter_pups("LITTER-ID-31",
                [{"subject_id": "SUBJ-ID-0501", "sex": "F", "birth_weight_g": 2.9}],
                project_id=pid)

        pups is a list of the new subject ids, or of dicts (or a DataFrame)
        with subject_id and any of sex ("F", "M" or "U"; not given is "U",
        undetermined) and birth_weight_g (grams, > 0), and no other key.
        add_litter takes the same with pups=, for a new litter.

        The rest comes from the records, through lab.fn_add_litter_pups: the
        date of birth is the litter's born_on, the dam and sire are its
        breeder pair's, the source is "bred_in_house". The birth event is at
        12:00 in America/New_York on that date with
        attributes.occurred_precision = "day": the record gives a date, not
        a time. The litter's n_pups is not changed. project_id is required;
        species_code is by default the parents', when both have the same one
        recorded, and must be given otherwise.

        The database refuses a litter with no date of birth and a subject id
        that exists; then no pup is registered. Returns the birth event ids,
        one per pup, in the order given.
        """
        litter_id = V.as_text(litter_id, "litter_id")
        if litter_id is None:
            raise V.invalid("litter_id is required.")
        project_id = V.check_uuid(project_id, "project_id")
        if project_id is None:
            raise V.invalid("project_id is required: every subject belongs to a project.")
        rows = self._fetch(
            f"SELECT event_id FROM {self._t('fn_add_litter_pups')}(%s, %s::jsonb, %s::uuid, "
            "%s, %s::uuid) WITH ORDINALITY ORDER BY ordinality",
            [litter_id, _pups(pups).text, project_id, V.as_text(species_code, "species_code"),
             self._by(created_by, "created_by")])
        return [r["event_id"] for r in rows]

    def update_litter(self, litter_id: str, *, pair_code: str | None = None,
                      litter_number: int | None = None, born_on: Any = None,
                      n_pups: int | None = None, scheduled_wean_on: Any = None,
                      claimed_by: str | None = None, notes: str | None = None,
                      clear: Any = None, expect: dict | None = None) -> None:
        """In-place update of a litter (lab.row_history records the change).

        Only the arguments supplied are changed. clear= names columns to set
        to NULL, any of pair_code, litter_number, born_on, n_pups,
        scheduled_wean_on, claimed_by, notes. The litter_id and who created
        the litter are never changed. An id that matches no litter is
        "litterNotFound".

        expect= is {column: the value loaded for it}: the row is written only
        if each still holds it, decided in the UPDATE itself, so nobody's
        change between your read and your write is overwritten; otherwise
        "rowChanged", naming what each holds now, and nothing is written.
        None expects NULL; a time needs its zone.
        """
        values: dict = {}
        _set(values, "pair_code", V.as_text(pair_code, "pair_code"))
        _set(values, "litter_number", V.as_integer(litter_number, "litter_number", minimum=1))
        _set(values, "born_on", V.as_date(born_on, "born_on"))
        _set(values, "n_pups", V.as_integer(n_pups, "n_pups", minimum=0))
        _set(values, "scheduled_wean_on", V.as_date(scheduled_wean_on, "scheduled_wean_on"))
        _set(values, "claimed_by", V.check_uuid(claimed_by, "claimed_by"))
        _set(values, "notes", V.as_text(notes, "notes"))
        _apply_clear(values, clear, ("pair_code", "litter_number", "born_on", "n_pups",
                                     "scheduled_wean_on", "claimed_by", "notes"))
        expected = V.expected(expect, {
            "litter_id": "text", "pair_code": "text", "litter_number": "int", "born_on": "date",
            "n_pups": "int", "scheduled_wean_on": "date", "claimed_by": "uuid", "notes": "text",
            "created_at": "time", "created_by": "uuid", "created_login": "text"})
        if self._update("litter", values, "litter_id",
                        V.as_text(litter_id, "litter_id"), expected) == 0:
            raise CarasLabDBError("litterNotFound", f"No litter with id {litter_id}.")

    def add_protocol(self, *, code: str, title: str | None = None,
                     description: str | None = None, approved_on: Any = None,
                     expires_on: Any = None, created_by: str | None = None) -> str:
        """Insert an IACUC protocol (lab.protocol); returns its code.

        expires_on is the last day of the approval: the protocol is in force
        through it (lab.fn_protocol_expired). The approved number of animals
        per species is set_protocol_species_limit. A protocol is changed
        with update_protocol.
        """
        values = {"code": V.as_text(code, "code")}
        _set(values, "title", V.as_text(title, "title"))
        _set(values, "description", V.as_text(description, "description"))
        _set(values, "approved_on", V.as_date(approved_on, "approved_on"))
        _set(values, "expires_on", V.as_date(expires_on, "expires_on"))
        _set(values, "created_by", self._by(created_by, "created_by"))
        return self._insert_returning("protocol", values, "code")

    def update_protocol(self, code: str, *, title: str | None = None,
                        description: str | None = None, approved_on: Any = None,
                        expires_on: Any = None, clear: Any = None,
                        expect: dict | None = None) -> None:
        """In-place update of a protocol (lab.row_history records the change).

        Only the arguments supplied are changed. clear= names columns to set
        to NULL, any of title, description, approved_on, expires_on. The code
        and who created the protocol are never changed. A code that matches
        no protocol is "protocolNotFound".

        expect= is {column: the value loaded for it}: the row is written only
        if each still holds it, decided in the UPDATE itself, so nobody's
        change between your read and your write is overwritten; otherwise
        "rowChanged", naming what each holds now, and nothing is written.
        None expects NULL; a time needs its zone.
        """
        values: dict = {}
        _set(values, "title", V.as_text(title, "title"))
        _set(values, "description", V.as_text(description, "description"))
        _set(values, "approved_on", V.as_date(approved_on, "approved_on"))
        _set(values, "expires_on", V.as_date(expires_on, "expires_on"))
        _apply_clear(values, clear, ("title", "description", "approved_on", "expires_on"))
        expected = V.expected(expect, {
            "code": "text", "title": "text", "description": "text", "approved_on": "date",
            "expires_on": "date", "created_at": "time", "created_by": "uuid",
            "created_login": "text"})
        if self._update("protocol", values, "code", V.as_text(code, "code"), expected) == 0:
            raise CarasLabDBError("protocolNotFound", f"No protocol with code {code}.")

    def set_protocol_species_limit(self, protocol_code: str, species_code: str,
                                   approved_n: int, *, note: str | None = None,
                                   clear: Any = None, created_by: str | None = None,
                                   expect: dict | None = None) -> None:
        """Set how many animals of a species a protocol is approved for.

        The approved number as the approval letter states it
        (lab.protocol_species_limit). A species the protocol has no number
        for yet gets one; one it has is changed (the previous row is kept in
        lab.row_history). note replaces the note when given and is left as it
        is when not; clear="note" removes it. created_by names who entered a
        new row (default: the current person) and is never changed on an
        existing one. A number is not removed: set it to 0.

        expect= (approved_n, note, ... as loaded) writes only if the row
        still holds it, else "rowChanged" with nothing written. approved_n is
        never NULL in a row, so expect={"approved_n": None} says "there is no
        number yet": it adds one, and raises "rowChanged" when somebody has
        added one first. Any other expect= changes a row that exists and
        never adds one.
        """
        protocol_code = V.as_text(protocol_code, "protocol_code")
        species_code = V.as_text(species_code, "species_code")
        approved_n = V.as_integer(approved_n, "approved_n", minimum=0)
        if protocol_code is None or species_code is None or approved_n is None:
            raise V.invalid("protocol_code, species_code and approved_n are required.")
        values = {"protocol_code": protocol_code, "species_code": species_code,
                  "approved_n": approved_n}
        _set(values, "note", V.as_text(note, "note"))
        _apply_clear(values, clear, ("note",))
        _set(values, "created_by", self._by(created_by, "created_by"))
        expected = V.expected(expect, {
            "protocol_code": "text", "species_code": "text", "approved_n": "int", "note": "text",
            "created_at": "time", "created_by": "uuid"})
        if expected:
            self._limit_as_expected(values, expected)
            return
        update = "approved_n = EXCLUDED.approved_n"
        if "note" in values:
            update += ", note = EXCLUDED.note"
        self._insert("protocol_species_limit", values,
                     suffix=" ON CONFLICT (protocol_code, species_code) DO UPDATE SET " + update)

    def _limit_as_expected(self, values: dict, expected: list) -> None:
        """set_protocol_species_limit with expect=: "rowChanged" unless the row is as expected."""
        key_sql = "protocol_code = %s AND species_code = %s"
        key = [values["protocol_code"], values["species_code"]]
        # Expecting no number yet: only an insert, and none over another's.
        adds = (any(column == "approved_n" for column, _, _ in expected)
                and all(placeholder == "NULL" for _, placeholder, _ in expected))
        if adds:
            changed = self._insert(
                "protocol_species_limit", values, returning="protocol_code",
                suffix=" ON CONFLICT (protocol_code, species_code) DO NOTHING") is None
            if changed:
                self._row_changed("protocol_species_limit", key_sql, key, expected)
        else:
            # Only a row that exists; created_by is never changed on one.
            changed = self._update_key(values, key_sql, key, expected) == 0
        if changed:
            raise CarasLabDBError(
                "rowChanged",
                f"{self._t('protocol_species_limit')} was not changed: there is no approved "
                "number for this protocol and species, so what was expected cannot hold. "
                "Nothing was written.")

    def _update_key(self, values: dict, key_sql: str, key: list, expected: list) -> int:
        """UPDATE of the approved number (and note, when given) as expected; rows changed."""
        names, placeholders, params = self._columns(
            {name: values[name] for name in ("approved_n", "note") if name in values})
        assignments = ", ".join(f"{n} = {p}" for n, p in zip(names, placeholders))
        conditions, expect_params = self._still(expected)
        rows = self._fetch(
            f"UPDATE {self._t('protocol_species_limit')} SET {assignments} WHERE {key_sql}"
            f"{conditions} RETURNING protocol_code", params + key + expect_params)
        if not rows:
            self._row_changed("protocol_species_limit", key_sql, key, expected)
        return len(rows)

    def assign_protocol(self, subject_id: str, protocol_code: str, *, assigned_on: Any = None,
                        note: str | None = None, attributes: Any = None,
                        assigned_by: str | None = None) -> int:
        """Put a subject on an IACUC protocol; returns the assignment_id.

        Appends a row to the protocol log through lab.fn_assign_protocol.
        The subject's protocol now is its latest assignment that has not
        been withdrawn; the earlier ones stay as its history.

        assigned_on is the date the animal went onto the protocol, as the
        record says (a date, or text written YYYY-MM-DD); leave it out when
        the record gives none, and it is stored as not recorded (NULL),
        never as a date made up. attributes (a dict or JsonText) says where
        the row came from. assigned_by defaults to the current person.

        The database refuses an unknown subject or protocol, the protocol
        the subject is on now (to correct that assignment, withdraw it and
        assign again), and a date earlier than the current assignment's.
        It does not refuse a protocol that has expired or that would go over
        its approved number: check_integrity reports those.
        """
        subject_id = V.as_text(subject_id, "subject_id")
        protocol_code = V.as_text(protocol_code, "protocol_code")
        if subject_id is None or protocol_code is None:
            raise V.invalid("subject_id and protocol_code are required.")
        attributes_placeholder, attributes_params = V.bind(_attributes(attributes), "attributes")
        return self._fetch(
            f"SELECT {self._t('fn_assign_protocol')}(%s, %s, %s::date, %s, "
            f"{attributes_placeholder}, %s::uuid) AS assignment_id",
            [subject_id, protocol_code, V.as_date(assigned_on, "assigned_on"),
             V.as_text(note, "note"), *attributes_params,
             self._by(assigned_by, "assigned_by")])[0]["assignment_id"]

    def withdraw_protocol_assignment(self, assignment_id: int, reason: str, *,
                                     withdrawn_by: str | None = None) -> int:
        """Withdraw a protocol assignment entered in error; returns the withdrawal_id.

        Writes a lab.protocol_assignment_withdrawal row through
        lab.fn_withdraw_protocol_assignment. The assignment stays in the log
        (get_protocol_assignments(current_only=False) shows it with
        is_withdrawn), but it is no longer the subject's protocol now and no
        longer counted against the protocol's approved number; withdrawing a
        subject's latest assignment makes the one before it current again.
        reason is required. An assignment is withdrawn once, for good: to
        put the subject back on the protocol, assign it again.
        withdrawn_by defaults to the current person.
        """
        if not isinstance(reason, str) or not reason.strip():
            raise CarasLabDBError(
                "reasonRequired",
                "A reason is required to withdraw a protocol assignment: say why it was "
                "entered in error.")
        assignment_id = V.as_integer(assignment_id, "assignment_id")
        if assignment_id is None:
            raise V.invalid("assignment_id is required.")
        return self._fetch(
            f"SELECT {self._t('fn_withdraw_protocol_assignment')}(%s::bigint, %s, %s::uuid) "
            "AS withdrawal_id",
            [assignment_id, reason, self._by(withdrawn_by, "withdrawn_by")])[0]["withdrawal_id"]

    def get_protocol_assignments(self, *, subject_id: str | None = None,
                                 protocol_code: str | None = None,
                                 current_only: bool = True) -> Rows:
        """Which protocol each subject is on, or the whole protocol log.

        With current_only=True (the default) reads
        lab.protocol_assignment_current: one row per subject, its protocol
        now (its latest assignment, in the order the database took them,
        that has not been withdrawn). protocol_code then gives the subjects
        on that protocol now. With current_only=False reads
        lab.protocol_assignment_history: every assignment, withdrawn ones
        included, with is_withdrawn, is_current and the withdrawal (reason,
        who, when). assigned_on is None where the record gives no date.
        Ordered by subject_id, assignment_id.
        """
        table = ("protocol_assignment_current" if V.flag_or(current_only, True)
                 else "protocol_assignment_history")
        return self._select_from(
            table, {"subject_id": V.as_text(subject_id, "subject_id"),
                    "protocol_code": V.as_text(protocol_code, "protocol_code")},
            order_by="subject_id, assignment_id")

    def get_protocol_usage(self, *, protocol_code: str | None = None,
                           species_code: str | None = None) -> Rows:
        """How each protocol is used, per species (lab.protocol_usage).

        One row per (protocol, species) with an approved number or an
        animal assigned: approved_n (None when none is recorded for the
        species), n_ever_assigned (distinct subjects ever assigned and not
        withdrawn: what the approved number counts), n_current_alive (on it
        now and not endpointed), n_remaining (approved_n - n_ever_assigned,
        below 0 when over) and limit_note. Subjects with no species recorded
        are a row with species_code None, which a species_code filter does
        not match. Ordered by protocol_code, species_code (None last).
        """
        return self._select_from(
            "protocol_usage", {"protocol_code": V.as_text(protocol_code, "protocol_code"),
                               "species_code": V.as_text(species_code, "species_code")},
            order_by="protocol_code, species_code")

    # ------------------------------------------------------------------
    # The transition from the master log, and the next pups' ids
    # ------------------------------------------------------------------
    def get_colony_entry(self) -> str:
        """Where colony records are entered now (lab.colony_entry.entered_in).

        "database": here, as always once the lab has cut over. "master_log":
        in the lab's master log, whose scheduled copy brings them here; until
        cut-over every write of one raises "colonyInMasterLog" with nothing
        written: a new subject (also a pup) and a change of its project, sex,
        date of birth or notes, a breeder pair, a litter, a protocol, a
        protocol assignment or its withdrawal, a birth or an endpoint, and
        the variables the master log holds. Sessions, recordings, behavior,
        weights, files, tags and everything else are recorded as usual. Only
        the database administrator changes it.
        """
        return self._fetch(f"SELECT entered_in FROM {self._t('colony_entry')}")[0]["entered_in"]

    def next_pup_ids(self, n: int) -> Rows:
        """The n subject ids the next pups get (lab.fn_next_pup_ids): ordinal, subject_id.

        They count on from the highest SUBJ-ID-<number> in the database and
        never fill a gap. Nothing is reserved: another person can take one
        first, and add_litter_pups is then refused; ask again.
        """
        n = V.as_integer(n, "n", minimum=1)
        if n is None:
            raise V.invalid("n is required: how many ids.")
        return self._fetch(f"SELECT ordinal, subject_id FROM {self._t('fn_next_pup_ids')}(%s::integer) "
                           "ORDER BY ordinal", [n])
