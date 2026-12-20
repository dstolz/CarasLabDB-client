"""The breeding colony and the IACUC protocols: pairs, litters, protocols and the protocol log."""

from __future__ import annotations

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
                            clear: Any = None) -> None:
        """In-place update of a breeder pair (lab.row_history records the change).

        Only the arguments supplied are changed. clear= names columns to set
        to NULL, any of dam_subject_id, sire_subject_id, arrived_on,
        retired_on, notes. The pair_code and who created the pair are never
        changed. A code that matches no pair is "breederPairNotFound".
        """
        values: dict = {}
        _set(values, "dam_subject_id", V.as_text(dam_subject_id, "dam_subject_id"))
        _set(values, "sire_subject_id", V.as_text(sire_subject_id, "sire_subject_id"))
        _set(values, "arrived_on", V.as_date(arrived_on, "arrived_on"))
        _set(values, "retired_on", V.as_date(retired_on, "retired_on"))
        _set(values, "notes", V.as_text(notes, "notes"))
        _apply_clear(values, clear, ("dam_subject_id", "sire_subject_id", "arrived_on",
                                     "retired_on", "notes"))
        if self._update("breeder_pair", values, "pair_code",
                        V.as_text(pair_code, "pair_code")) == 0:
            raise CarasLabDBError("breederPairNotFound", f"No breeder pair with code {pair_code}.")

    def add_litter(self, *, litter_id: str, pair_code: str | None = None,
                   litter_number: int | None = None, born_on: Any = None,
                   n_pups: int | None = None, scheduled_wean_on: Any = None,
                   claimed_by: str | None = None, notes: str | None = None,
                   created_by: str | None = None) -> str:
        """Insert a litter (lab.litter); returns its litter_id.

        n_pups is the count the breeding record gives, kept as the record has
        it. scheduled_wean_on is the date the record plans for weaning, not
        a wean that happened. claimed_by is a person_id. litter_number is the
        pair's 1st, 2nd, ... litter. A litter is changed with update_litter.
        """
        values = {"litter_id": V.as_text(litter_id, "litter_id")}
        _set(values, "pair_code", V.as_text(pair_code, "pair_code"))
        _set(values, "litter_number", V.as_integer(litter_number, "litter_number", minimum=1))
        _set(values, "born_on", V.as_date(born_on, "born_on"))
        _set(values, "n_pups", V.as_integer(n_pups, "n_pups", minimum=0))
        _set(values, "scheduled_wean_on", V.as_date(scheduled_wean_on, "scheduled_wean_on"))
        _set(values, "claimed_by", V.check_uuid(claimed_by, "claimed_by"))
        _set(values, "notes", V.as_text(notes, "notes"))
        _set(values, "created_by", self._by(created_by, "created_by"))
        return self._insert_returning("litter", values, "litter_id")

    def update_litter(self, litter_id: str, *, pair_code: str | None = None,
                      litter_number: int | None = None, born_on: Any = None,
                      n_pups: int | None = None, scheduled_wean_on: Any = None,
                      claimed_by: str | None = None, notes: str | None = None,
                      clear: Any = None) -> None:
        """In-place update of a litter (lab.row_history records the change).

        Only the arguments supplied are changed. clear= names columns to set
        to NULL, any of pair_code, litter_number, born_on, n_pups,
        scheduled_wean_on, claimed_by, notes. The litter_id and who created
        the litter are never changed. An id that matches no litter is
        "litterNotFound".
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
        if self._update("litter", values, "litter_id",
                        V.as_text(litter_id, "litter_id")) == 0:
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
                        expires_on: Any = None, clear: Any = None) -> None:
        """In-place update of a protocol (lab.row_history records the change).

        Only the arguments supplied are changed. clear= names columns to set
        to NULL, any of title, description, approved_on, expires_on. The code
        and who created the protocol are never changed. A code that matches
        no protocol is "protocolNotFound".
        """
        values: dict = {}
        _set(values, "title", V.as_text(title, "title"))
        _set(values, "description", V.as_text(description, "description"))
        _set(values, "approved_on", V.as_date(approved_on, "approved_on"))
        _set(values, "expires_on", V.as_date(expires_on, "expires_on"))
        _apply_clear(values, clear, ("title", "description", "approved_on", "expires_on"))
        if self._update("protocol", values, "code", V.as_text(code, "code")) == 0:
            raise CarasLabDBError("protocolNotFound", f"No protocol with code {code}.")

    def set_protocol_species_limit(self, protocol_code: str, species_code: str,
                                   approved_n: int, *, note: str | None = None,
                                   clear: Any = None, created_by: str | None = None) -> None:
        """Set how many animals of a species a protocol is approved for.

        The approved number as the approval letter states it
        (lab.protocol_species_limit). A species the protocol has no number
        for yet gets one; one it has is changed (the previous row is kept in
        lab.row_history). note replaces the note when given and is left as it
        is when not; clear="note" removes it. created_by names who entered a
        new row (default: the current person) and is never changed on an
        existing one. A number is not removed: set it to 0.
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
        update = "approved_n = EXCLUDED.approved_n"
        if "note" in values:
            update += ", note = EXCLUDED.note"
        self._insert("protocol_species_limit", values,
                     suffix=" ON CONFLICT (protocol_code, species_code) DO UPDATE SET " + update)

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
