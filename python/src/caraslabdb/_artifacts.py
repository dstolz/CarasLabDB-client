"""Artifacts: registered files, their verifications, dispositions and lineage."""

from __future__ import annotations

import os
from typing import Any, Callable, Mapping

from . import _values as V
from ._errors import CarasLabDBError, warn
from ._events import _only_keys
from ._reference import _set
from ._rows import Rows

_DISPOSITIONS = ("replaced", "moved", "deleted", "restored")


class Artifacts:
    """Mixin: lab.artifact and what belongs to a file."""

    # ------------------------------------------------------------------
    # Private
    # ------------------------------------------------------------------
    def _insert_artifact(self, values: Mapping) -> str:
        """Insert one lab.artifact row; carry tags if it supersedes.

        When VALUES sets supersedes, the predecessor's current tags are
        copied onto the new row, so the caller runs this inside a
        transaction: the artifact and its carried tags commit together.
        """
        artifact_id = self._insert_returning("artifact", values, "artifact_id")
        old = values.get("supersedes")
        if V.is_provided(old):
            self._carry_tags("artifact", old.text if isinstance(old, V.Text) else old,
                             artifact_id)
        return artifact_id

    def _artifact_successor(self, row: Mapping) -> dict:
        """The insert mapping of the row that supersedes artifact ROW (read as text).

        Every column is carried forward except the regenerated ones
        (created_login is stamped by the database); supersedes points at ROW
        and created_by is the current person.
        """
        successor = {k: v for k, v in row.items()
                     if k not in ("artifact_id", "created_at", "created_by", "created_login",
                                  "supersedes")}
        successor["supersedes"] = row["artifact_id"].text
        _set(successor, "created_by", self.current_person_id)
        return successor

    # ------------------------------------------------------------------
    # Registration
    # ------------------------------------------------------------------
    def add_artifact(self, *, produced_by_event_id: str, storage_root_id: int,
                     relative_path: str, checksum: str, artifact_id: str | None = None,
                     checksum_algo: str | None = None, size_bytes: int | None = None,
                     role: str | None = None, format: str | None = None,
                     subject_id: str | None = None, session_id: str | None = None,
                     supersedes: str | None = None, attributes: Any = None,
                     created_by: str | None = None) -> str:
        """Register a file artifact produced by an event; returns the artifact_id.

        relative_path is the path under the storage root, genuinely relative
        and with forward slashes (the database rejects absolute paths, drive
        letters, backslashes and '..' segments). checksum is hex of the
        exact width the algorithm produces (sha256 / blake3: 64 characters,
        md5: 32); the database lower-cases it and rejects anything else.
        checksum_algo is "sha256" (the default), "md5" or "blake3".
        subject_id / session_id, where given, must be the producing event's.

        With supersedes=, the superseded artifact's current tags are copied
        onto the new row in the same transaction, and the database copies
        its current variables. To register a file from its path, with the
        relative path, checksum and size worked out, use
        add_artifact_from_file.
        """
        V.check_member(checksum_algo, ("sha256", "md5", "blake3"), "checksum_algo")
        values: dict = {
            "produced_by_event_id": V.check_uuid(produced_by_event_id, "produced_by_event_id"),
            "storage_root_id": V.as_integer(storage_root_id, "storage_root_id"),
            "relative_path": V.as_text(relative_path, "relative_path"),
            "checksum": V.as_text(checksum, "checksum")}
        for required in ("produced_by_event_id", "storage_root_id", "relative_path", "checksum"):
            if values[required] is None:
                raise V.invalid(f"{required} is required.")
        _set(values, "artifact_id", V.check_uuid(artifact_id, "artifact_id"))
        _set(values, "checksum_algo", checksum_algo)
        _set(values, "size_bytes", V.as_integer(size_bytes, "size_bytes", minimum=0))
        _set(values, "role", V.as_text(role, "role"))
        _set(values, "format", V.as_text(format, "format"))
        _set(values, "subject_id", V.as_text(subject_id, "subject_id"))
        _set(values, "session_id", V.check_uuid(session_id, "session_id"))
        _set(values, "supersedes", V.check_uuid(supersedes, "supersedes"))
        _set(values, "attributes", attributes)
        _set(values, "created_by", self._by(created_by, "created_by"))
        if "supersedes" in values:
            # A correction: the row and its carried-forward tags in one transaction.
            with self._transaction():
                return self._insert_artifact(values)
        return self._insert_artifact(values)

    def add_artifact_from_file(self, file_path: str | os.PathLike, *,
                               produced_by_event_id: str, storage_root_id: int,
                               root_path: str | os.PathLike, artifact_id: str | None = None,
                               role: str | None = None, format: str | None = None,
                               session_id: str | None = None, subject_id: str | None = None,
                               attributes: Any = None,
                               progress: Callable[[int], None] | None = None) -> dict:
        """Register a file as an artifact, computing its size, checksum and path.

            out = db.add_artifact_from_file(
                "/mnt/data/SUBJ-ID-0421/2026-07-02_pen1/raw.dat", produced_by_event_id=eid,
                storage_root_id=1, root_path="/mnt/data", role="raw")

        Works out, from the file itself, the size in bytes, the SHA-256 of
        the contents (a large recording takes as long as reading it once)
        and the path relative to root_path with forward slashes. root_path
        is where the storage root storage_root_id is mounted on THIS
        computer ("Z:\\data" on one machine, "/mnt/data" on another), so the
        stored path resolves on every machine; a file that is not under it
        raises "fileNotUnderRoot". Nothing is written if any step fails,
        and the file is only read. A file whose size is not the number of
        bytes hashed, or that has another size once it is read (one still
        being written), raises "fileReadIncomplete": the size registered
        is the size of the bytes the checksum is of. format defaults to the
        file's extension, lower case.

        Returns a dict: artifact_id, checksum, checksum_algo ("sha256"),
        size_bytes and relative_path as registered.

        Checked on Linux. On Windows, check the first few files registered
        this way against a known hash (certutil -hashfile <file> SHA256) and
        the relative_path against the path you expect.
        """
        file_abs, relative_path = V.relative_to_root(file_path, root_path)
        size_bytes = os.path.getsize(file_abs)
        if not V.is_provided(format):
            extension = os.path.splitext(file_abs)[1]
            format = extension[1:].lower() if len(extension) > 1 else None
        hashed = 0

        def count(read: int) -> None:
            nonlocal hashed
            hashed = read
            if progress is not None:
                progress(read)

        checksum = V.file_checksum(file_abs, algo="sha256", progress=count)
        # The checksum is of the bytes read; they must be the size registered,
        # not the size the file had a moment before (as the MATLAB class holds
        # it: CarasLabDB:fileReadIncomplete).
        try:
            size_after = os.path.getsize(file_abs)
        except OSError:
            size_after = -1
        if hashed != size_bytes or size_after != size_bytes:
            raise CarasLabDBError(
                "fileReadIncomplete",
                f"{file_abs} changed while it was read: it had {size_bytes} bytes when the "
                f"reading began, {hashed} were read and it has "
                f"{'none' if size_after < 0 else size_after} now. Nothing was written.")
        new_id = self.add_artifact(
            produced_by_event_id=produced_by_event_id, artifact_id=artifact_id,
            storage_root_id=storage_root_id, relative_path=relative_path, checksum=checksum,
            checksum_algo="sha256", size_bytes=size_bytes, role=role, format=format,
            subject_id=subject_id, session_id=session_id, attributes=attributes)
        return {"artifact_id": new_id, "checksum": checksum, "checksum_algo": "sha256",
                "size_bytes": size_bytes, "relative_path": relative_path}

    def supersede_artifact(self, old_artifact_id: str, *,
                           overrides: Mapping | None = None) -> str:
        """Correct an artifact by inserting a superseding copy; returns the new artifact_id.

            new = db.supersede_artifact(old, overrides={"role": "derived"})
            new = db.supersede_artifact(old, overrides={"checksum": "ff00...", "size_bytes": 123})

        Reads the old row, carries every column forward exactly as stored
        except artifact_id and created_at (regenerated) and created_login
        (stamped by the database), applies the overrides (keys are column
        names of lab.artifact; None sets NULL), sets supersedes to the old
        id and created_by to the current person, and inserts the new row.
        A correction may keep the same file -- to fix role, format or
        session -- but the database still rejects a second active row for
        one file. The artifact's current tags are copied onto the new row in
        the same transaction (retired tags are skipped with a
        "retiredTagsNotCarried" warning); its current variables are copied
        by the database.
        """
        overrides = dict(overrides or {})
        if "supersedes" in overrides:
            raise CarasLabDBError(
                "supersedesNotOverridable",
                "supersedes is set by this method and cannot be overridden.")
        old_id = V.check_uuid(old_artifact_id, "old_artifact_id")
        if old_id is None:
            raise V.invalid("old_artifact_id is required.")
        found = self._rows_as_text("artifact", "r.artifact_id = %s::uuid", [old_id],
                                   "artifact_id")
        if not found:
            raise CarasLabDBError("artifactNotFound", f"No artifact with id {old_artifact_id}.")
        _only_keys(overrides, tuple(found[0]), "overrides")
        overrides = {k: V.column_value(k, v, "overrides") for k, v in overrides.items()}
        values = self._artifact_successor(found[0])
        values.update(overrides)
        # The new row and its carried-forward tags commit together or not at all.
        with self._transaction():
            return self._insert_artifact(values)

    # ------------------------------------------------------------------
    # Retrieval
    # ------------------------------------------------------------------
    def get_artifacts(self, *, artifact_id: str | None = None,
                      produced_by_event_id: str | None = None, subject_id: str | None = None,
                      session_id: str | None = None, role: str | None = None,
                      checksum: str | None = None, storage_root_id: int | None = None,
                      relative_path: str | None = None, path_prefix: str | None = None,
                      present_only: bool = False, active_only: bool | None = None,
                      limit: int | None = None, tags: Any = None, any_tags: Any = None,
                      not_tags: Any = None) -> Rows:
        """Artifacts, newest first (created_at DESC, artifact_id).

        By default only active rows are returned (neither superseded nor
        retracted). active_only=False reads lab.artifact_version: every
        version of every artifact, plus the columns superseded_by,
        is_current and is_retracted. present_only=True reads
        lab.artifact_present instead: active rows whose file has not been
        recorded as replaced, moved or deleted since -- where a file is now.

        checksum is matched as the database stores it (surrounding white
        space dropped, hex lower-cased). storage_root_id and relative_path
        find a file by where it is, the path compared as the database writes
        it (lab.fn_normalized_path: 'S1\\s1\\a.mat' finds 'S1/s1/a.mat');
        path_prefix keeps the rows whose relative_path starts with that text,
        exactly as given (a folder: end it with '/'). tags / any_tags /
        not_tags filter on current tags (see get_events).
        """
        active = self._active(active_only)
        table = "artifact_active" if active else "artifact_version"
        if V.flag_or(present_only, False):
            if not active:
                raise V.invalid(
                    "present_only=True needs active_only=True: only a current row's file "
                    "can be present.")
            table = "artifact_present"
        checksum = V.as_text(checksum, "checksum")
        filters = {
            "artifact_id": V.check_uuid(artifact_id, "artifact_id"),
            "produced_by_event_id": V.check_uuid(produced_by_event_id, "produced_by_event_id"),
            "subject_id": V.as_text(subject_id, "subject_id"),
            "session_id": V.check_uuid(session_id, "session_id"),
            "role": V.as_text(role, "role"),
            # The column holds lower(btrim(checksum)).
            "checksum": None if checksum is None else checksum.strip().lower(),
            "storage_root_id": V.as_integer(storage_root_id, "storage_root_id")}
        where = self._tag_where("artifact", tags, any_tags, not_tags)
        relative_path = V.as_text(relative_path, "relative_path")
        if relative_path is not None:
            where.append((f"relative_path = {self._t('fn_normalized_path')}(%s)",
                          [relative_path]))
        if V.is_provided(path_prefix):
            # starts_with, never LIKE: '_' and '%' are ordinary characters in a path.
            where.append(("starts_with(relative_path, %s)",
                          [V.as_text(path_prefix, "path_prefix")]))
        return self._select_from(table, filters, order_by="created_at DESC, artifact_id",
                                 limit=limit, where=where)

    def artifact_lineage(self, artifact_id: str, *, direction: str = "up",
                         follow_corrections: bool = True) -> Rows:
        """Walk the provenance graph from an artifact (lab.fn_artifact_lineage).

        direction "up" returns ancestors (the events and artifacts this one
        was derived from), "down" descendants. With follow_corrections=True
        (the default) the walk is over current rows and every id returned is
        the current version of that node; False returns the rows exactly as
        recorded, superseded ones included. Columns depth, event_id,
        artifact_id, ordered by depth (0 = the artifact itself).
        """
        V.check_member(direction, ("up", "down"), "direction")
        artifact_id = V.check_uuid(artifact_id, "artifact_id")
        if artifact_id is None:
            raise V.invalid("artifact_id is required.")
        return self._fetch(
            f"SELECT depth, event_id, artifact_id FROM {self._t('fn_artifact_lineage')}"
            "(%s::uuid, %s, %s) ORDER BY depth, artifact_id, event_id",
            [artifact_id, direction, V.flag_or(follow_corrections, True)])

    def get_provenance_edges(self, *, from_id: str | None = None, to_id: str | None = None,
                             edge_type: str | None = None) -> Rows:
        """The uniform produces / consumes edge list (a view)."""
        return self._select_from(
            "provenance_edge", {"from_id": V.check_uuid(from_id, "from_id"),
                                "to_id": V.check_uuid(to_id, "to_id"),
                                "edge_type": V.as_text(edge_type, "edge_type")},
            order_by="edge_type, from_id, to_id")

    # ------------------------------------------------------------------
    # Verification
    # ------------------------------------------------------------------
    def add_artifact_verification(self, *, artifact_id: str, status: str,
                                  observed_checksum: str | None = None,
                                  verified_by: str | None = None,
                                  verified_at: Any = None) -> int:
        """Record a checksum check ("ok", "missing" or "mismatch"); returns verification_id.

        Through lab.fn_record_verification: a check whose result (status and
        observed checksum) differs from the latest result of the artifact's
        file is a new lab.artifact_verification row; a check that finds that
        result again is counted as a repeat of it
        (lab.artifact_verification_repeat) and the id returned is that
        result's row. get_artifact_verifications shows each row with
        n_checks and its latest check.
        """
        V.check_member(status, ("ok", "missing", "mismatch"), "status")
        artifact_id = V.check_uuid(artifact_id, "artifact_id")
        if artifact_id is None or not V.is_provided(status):
            raise V.invalid("artifact_id and status are required.")
        return self._fetch(
            f"SELECT verification_id FROM {self._t('fn_record_verification')}"
            "(%s::uuid, %s, %s::text, %s::timestamptz, %s::uuid)",
            [artifact_id, status, V.as_text(observed_checksum, "observed_checksum"),
             V.as_time(verified_at, "verified_at"),
             self._by(verified_by, "verified_by")])[0]["verification_id"]

    def get_artifact_verifications(self, *, artifact_id: str | None = None,
                                   by_file: bool = False) -> Rows:
        """Checksum verification history, newest first.

        One row per result found (lab.artifact_verification_history):
        verified_at / verified_by when it was first found, n_checks how many
        checks found it, last_verified_at / last_verified_by /
        last_verified_login the latest of them.

        With by_file=True (needs artifact_id) the checks of the artifact's
        file: those recorded against any row describing the same (storage
        root, path, checksum), so a correction of the row does not hide its
        file's history.
        """
        artifact_id = V.check_uuid(artifact_id, "artifact_id")
        order_by = "verified_at DESC, verification_id DESC"
        if not V.flag_or(by_file, False):
            return self._select_from("artifact_verification_history",
                                     {"artifact_id": artifact_id},
                                     order_by=order_by)
        if artifact_id is None:
            raise V.invalid("by_file=True needs artifact_id=.")
        artifact = self._t("artifact")
        same_file = (
            f"artifact_id IN (SELECT f.artifact_id FROM {artifact} f JOIN {artifact} a "
            "ON a.storage_root_id = f.storage_root_id AND a.relative_path = f.relative_path "
            "AND a.checksum = f.checksum WHERE a.artifact_id = %s::uuid)")
        return self._select_from("artifact_verification_history", order_by=order_by,
                                 where=[(same_file, [artifact_id])])

    # ------------------------------------------------------------------
    # Disposition: what became of a registered file
    # ------------------------------------------------------------------
    def add_artifact_disposition(self, *, artifact_id: str, disposition: str, occurred_at: Any,
                                 successor_artifact_id: str | None = None,
                                 note: str | None = None, attributes: Any = None,
                                 recorded_by: str | None = None) -> int:
        """Record what became of a registered file; returns the disposition_id.

        disposition is "replaced" (other bytes are at the path now;
        successor_artifact_id, when given, is their row), "moved" (the bytes
        are elsewhere; successor_artifact_id is required: the row for the
        same checksum at the new path), "deleted", or "restored" (the same
        bytes are back at the path).

        The artifact row stays active: a disposition is not a correction and
        not a retraction. The file leaves lab.artifact_present
        (get_artifacts(present_only=True)) and the integrity checks of files
        skip it. The database refuses a disposition that does not fit the
        file's state: disposing of a file already recorded as gone, or
        restoring one that is present.
        """
        V.check_member(disposition, _DISPOSITIONS, "disposition")
        values = {"artifact_id": V.check_uuid(artifact_id, "artifact_id"),
                  "disposition": disposition,
                  "occurred_at": V.zoned(occurred_at, "occurred_at")}
        if values["artifact_id"] is None or not V.is_provided(disposition):
            raise V.invalid("artifact_id and disposition are required.")
        _set(values, "successor_artifact_id",
             V.check_uuid(successor_artifact_id, "successor_artifact_id"))
        _set(values, "note", V.as_text(note, "note"))
        _set(values, "attributes", attributes)
        _set(values, "recorded_by", self._by(recorded_by, "recorded_by"))
        return self._insert_returning("artifact_disposition", values, "disposition_id")

    def get_artifact_dispositions(self, *, artifact_id: str | None = None,
                                  disposition: str | None = None,
                                  latest_per_file: bool = False) -> Rows:
        """The file-disposition log, or each file's latest disposition.

        By default the rows recorded against this artifact row, newest
        first. latest_per_file=True reads lab.artifact_disposition_latest:
        the latest disposition of its file, whichever row of the file it was
        recorded against (no row: never disposed of).
        """
        V.check_member(disposition, _DISPOSITIONS, "disposition")
        filters = {"artifact_id": V.check_uuid(artifact_id, "artifact_id"),
                   "disposition": disposition}
        if V.flag_or(latest_per_file, False):
            return self._select_from("artifact_disposition_latest", filters,
                                     order_by="artifact_id")
        return self._select_from("artifact_disposition", filters,
                                 order_by="disposition_id DESC")

    def record_artifact_move(self, artifact_id: str, *, storage_root_id: int,
                             relative_path: str, occurred_at: Any,
                             observed_checksum: str | None = None, verified_at: Any = None,
                             note: str | None = None) -> dict:
        """Record that an artifact's file is now at another path, with the same bytes.

        A file that has moved is not corrected and not retracted: its file
        is recorded as 'moved' in lab.artifact_disposition, which names the
        row of the same bytes at the new path. In one transaction:
          1. The row of the file at its new path. An active row that already
             describes it there (same storage root, path and checksum) is
             used, if its file is present. Otherwise a new artifact row is
             registered, its columns copied exactly as stored from the row
             of ARTIFACT_ID; created_by is the current person. The new row
             does not supersede the old one.
          2. With observed_checksum=: one 'ok' verification of the row of
             step 1, at verified_at -- the check the caller made of the
             bytes at the new path. It must be the old row's checksum
             ("checksumMismatch" otherwise, and nothing is written).
          3. A 'moved' disposition of ARTIFACT_ID's file, successor the row
             of step 1, at occurred_at, with note.
          4. The old row's current tags and variables are carried onto the
             row of step 1. Nothing of a row that was there already is
             overwritten: a tag it has is not added again, a tag of a
             single-valued namespace in which it has another tag is left
             out, and a variable it has keeps its value; a retired tag is
             left out. Tags go through lab.fn_tag, noted "carried forward
             from <ARTIFACT_ID>"; variables through lab.fn_carry_variables,
             which keeps each value's set_at and set_by. What is left out is
             in not_carried and a "notCarried" warning.

        Returns a dict: successor_artifact_id, registered (True when step 1
        inserted that row), verification_id (None: none), disposition_id,
        tags_carried (the tags added), variables_carried (a count) and
        not_carried (what was left out, one sentence each).

        Errors (nothing is written): "artifactNotFound" (ARTIFACT_ID is not
        an active row), "invalidValue" (the new path is the old one, or
        verified_at is missing), "checksumMismatch", "fileRecordedGone" (an
        active row describes these bytes at the new path, but its file is
        recorded as gone: record it 'restored' first).
        """
        artifact_id = V.check_uuid(artifact_id, "artifact_id")
        if artifact_id is None:
            raise V.invalid("artifact_id is required.")
        storage_root_id = V.as_integer(storage_root_id, "storage_root_id")
        relative_path = V.as_text(relative_path, "relative_path")
        if storage_root_id is None or relative_path is None or not relative_path.strip():
            raise V.invalid("storage_root_id and relative_path are required.")
        if not V.is_provided(occurred_at):
            raise V.invalid("occurred_at is required: when the file moved.")
        occurred_at = V.zoned(occurred_at, "occurred_at")
        checked = V.is_provided(observed_checksum)
        if checked and not V.is_provided(verified_at):
            raise V.invalid(
                "verified_at is required with observed_checksum: when the checksum was computed.")
        if not checked and V.is_provided(verified_at):
            raise V.invalid(
                "verified_at is only recorded with observed_checksum: give the checksum computed.")
        if checked:
            verified_at = V.zoned(verified_at, "verified_at")

        with self._transaction():
            found = self._rows_as_text("artifact_active", "r.artifact_id = %s::uuid",
                                       [artifact_id], "artifact_id")
            if not found:
                raise CarasLabDBError(
                    "artifactNotFound",
                    f"No active artifact with id {artifact_id}: a move is recorded against "
                    "the current row.")
            old = found[0]
            old_checksum = old["checksum"].text
            # The new path as the database writes it (lab.fn_normalized_path,
            # the one definition): 'SUBJ-ID-0421\archive\raw.dat' is
            # 'SUBJ-ID-0421/archive/raw.dat', and 'SUBJ-ID-0421/s1/./raw.dat' is the path
            # the file already has.
            given = relative_path
            relative_path = self._fetch(
                f"SELECT {self._t('fn_normalized_path')}(%s) AS relative_path",
                [given])[0]["relative_path"]
            if (int(old["storage_root_id"].text) == storage_root_id
                    and old["relative_path"].text == relative_path):
                raise V.invalid(
                    f"{given} is the path artifact {artifact_id} already has: "
                    "a move is to another path.")
            observed = None
            if checked:
                observed = V.as_text(observed_checksum, "observed_checksum").strip().lower()
                if observed != old_checksum:
                    raise CarasLabDBError(
                        "checksumMismatch",
                        f"The file at {given} has checksum {observed}, not the "
                        f"{old_checksum} of artifact {artifact_id}: it is not the same bytes, "
                        "so it is not where that file moved.")

            # 1. The row of the bytes at the new path: an active one, or a new one.
            out = {"successor_artifact_id": None, "registered": False,
                   "verification_id": None, "disposition_id": None,
                   "tags_carried": [], "variables_carried": 0, "not_carried": []}
            there = self.get_artifacts(storage_root_id=storage_root_id,
                                       relative_path=relative_path, checksum=old_checksum,
                                       active_only=True)
            if there:
                present = self.get_artifacts(
                    storage_root_id=storage_root_id, relative_path=relative_path,
                    checksum=old_checksum, present_only=True, active_only=True)
                if not present:
                    raise CarasLabDBError(
                        "fileRecordedGone",
                        f"Artifact {there[0]['artifact_id']} describes these bytes at "
                        f"{relative_path}, but its file is recorded as replaced, moved or "
                        "deleted. Record it 'restored' first, then the move.")
                out["successor_artifact_id"] = present[0]["artifact_id"]
            else:
                values = {"produced_by_event_id": old["produced_by_event_id"],
                          "storage_root_id": storage_root_id,
                          "relative_path": relative_path,
                          "checksum": old["checksum"],
                          "checksum_algo": old["checksum_algo"]}
                for column in ("size_bytes", "role", "format", "subject_id", "session_id",
                               "attributes"):
                    _set(values, column, old.get(column))    # exact text; NULL left out
                _set(values, "created_by", self.current_person_id)
                out["successor_artifact_id"] = self._insert_returning(
                    "artifact", values, "artifact_id")
                out["registered"] = True

            # 2. The check of the bytes at the new path, as the caller made it.
            if checked:
                out["verification_id"] = self.add_artifact_verification(
                    artifact_id=out["successor_artifact_id"], status="ok",
                    observed_checksum=observed, verified_at=verified_at)

            # 3. The old file: moved, to that row.
            out["disposition_id"] = self.add_artifact_disposition(
                artifact_id=artifact_id, disposition="moved", occurred_at=occurred_at,
                successor_artifact_id=out["successor_artifact_id"], note=note)

            # 4. The old row's tags and variables, onto that row (last, so that
            #    a move the database refuses warns about nothing).
            out.update(self._carry_to_file(artifact_id, out["successor_artifact_id"]))
            return out

    def record_artifact_copy(self, source_artifact_id: str, *, storage_root_id: int,
                             relative_path: str, observed_checksum: str | None = None,
                             verified_at: Any = None, note: str | None = None) -> dict:
        """Record a copy of an artifact's file at another path: its row, its check and the copy record.

        A copy is the same bytes at another place, kept alongside the
        original: the original's row and file are not touched (a move is
        record_artifact_move). In one transaction:
          1. The row of the copy at its path. An active row that already
             describes it there (same storage root, path and checksum) is
             used, if its file is present. Otherwise a new artifact row is
             registered, its columns copied exactly as stored from the row
             of SOURCE_ARTIFACT_ID; created_by is the current person. The
             new row does not supersede the source.
          2. With observed_checksum=: one 'ok' verification of the row of
             step 1, at verified_at -- the check the caller made of the
             copy. It must be the source's checksum ("checksumMismatch"
             otherwise, and nothing is written).
          3. One lab.artifact_copy row: the file of step 1's row is a copy
             of the file of SOURCE_ARTIFACT_ID, with note.
          4. The source's current tags and variables are carried onto the
             row of step 1, as record_artifact_move carries them (nothing
             of a row that was there already is overwritten; what is left
             out is in not_carried and a "notCarried" warning). From then
             on the two rows' tags and variables are separate.

        The database refuses the copy record (and so the whole transaction)
        when the copy's file is already recorded as a copy of a file, or
        when a chain of copies would come back to where it started.

        Returns a dict: copy_artifact_id, registered (True when step 1
        inserted that row), verification_id (None: none), copy_id,
        tags_carried, variables_carried and not_carried.

        Errors (nothing is written): "artifactNotFound" (SOURCE_ARTIFACT_ID
        is not an active row), "invalidValue" (the new place is the
        source's, or verified_at is missing), "checksumMismatch",
        "fileRecordedGone" (an active row describes these bytes at the new
        path, but its file is recorded as gone: record it 'restored' first).
        """
        source_artifact_id = V.check_uuid(source_artifact_id, "source_artifact_id")
        if source_artifact_id is None:
            raise V.invalid("source_artifact_id is required.")
        storage_root_id = V.as_integer(storage_root_id, "storage_root_id")
        relative_path = V.as_text(relative_path, "relative_path")
        if storage_root_id is None or relative_path is None or not relative_path.strip():
            raise V.invalid("storage_root_id and relative_path are required.")
        checked = V.is_provided(observed_checksum)
        if checked and not V.is_provided(verified_at):
            raise V.invalid(
                "verified_at is required with observed_checksum: when the checksum was computed.")
        if not checked and V.is_provided(verified_at):
            raise V.invalid(
                "verified_at is only recorded with observed_checksum: give the checksum computed.")
        if checked:
            verified_at = V.zoned(verified_at, "verified_at")

        with self._transaction():
            found = self._rows_as_text("artifact_active", "r.artifact_id = %s::uuid",
                                       [source_artifact_id], "artifact_id")
            if not found:
                raise CarasLabDBError(
                    "artifactNotFound",
                    f"No active artifact with id {source_artifact_id}: a copy is recorded "
                    "against the current row.")
            src = found[0]
            src_checksum = src["checksum"].text
            given = relative_path
            relative_path = self._fetch(
                f"SELECT {self._t('fn_normalized_path')}(%s) AS relative_path",
                [given])[0]["relative_path"]
            if (int(src["storage_root_id"].text) == storage_root_id
                    and src["relative_path"].text == relative_path):
                raise V.invalid(
                    f"{given} is the place of artifact {source_artifact_id} itself: "
                    "a copy is at another path.")
            observed = None
            if checked:
                observed = V.as_text(observed_checksum, "observed_checksum").strip().lower()
                if observed != src_checksum:
                    raise CarasLabDBError(
                        "checksumMismatch",
                        f"The file at {given} has checksum {observed}, not the "
                        f"{src_checksum} of artifact {source_artifact_id}: it is not the same "
                        "bytes, so it is not a copy of that file.")

            # 1. The row of the copy: an active one, or a new one.
            out = {"copy_artifact_id": None, "registered": False,
                   "verification_id": None, "copy_id": None,
                   "tags_carried": [], "variables_carried": 0, "not_carried": []}
            there = self.get_artifacts(storage_root_id=storage_root_id,
                                       relative_path=relative_path, checksum=src_checksum,
                                       active_only=True)
            if there:
                present = self.get_artifacts(
                    storage_root_id=storage_root_id, relative_path=relative_path,
                    checksum=src_checksum, present_only=True, active_only=True)
                if not present:
                    raise CarasLabDBError(
                        "fileRecordedGone",
                        f"Artifact {there[0]['artifact_id']} describes these bytes at "
                        f"{relative_path}, but its file is recorded as replaced, moved or "
                        "deleted. Record it 'restored' first, then the copy.")
                out["copy_artifact_id"] = present[0]["artifact_id"]
            else:
                values = {"produced_by_event_id": src["produced_by_event_id"],
                          "storage_root_id": storage_root_id,
                          "relative_path": relative_path,
                          "checksum": src["checksum"],
                          "checksum_algo": src["checksum_algo"]}
                for column in ("size_bytes", "role", "format", "subject_id", "session_id",
                               "attributes"):
                    _set(values, column, src.get(column))    # exact text; NULL left out
                _set(values, "created_by", self.current_person_id)
                out["copy_artifact_id"] = self._insert_returning(
                    "artifact", values, "artifact_id")
                out["registered"] = True

            # 2. The check of the copy, as the caller made it.
            if checked:
                out["verification_id"] = self.add_artifact_verification(
                    artifact_id=out["copy_artifact_id"], status="ok",
                    observed_checksum=observed, verified_at=verified_at)

            # 3. The copy record.
            out["copy_id"] = self.mark_artifact_copy(
                out["copy_artifact_id"], source_artifact_id=source_artifact_id, note=note)

            # 4. The source's tags and variables, onto the copy's row (last, so
            #    that a copy the database refuses warns about nothing).
            out.update(self._carry_to_file(source_artifact_id, out["copy_artifact_id"]))
            return out

    def _carry_to_file(self, old_id: str, new_id: str) -> dict:
        """Carry an artifact's current tags and variables onto the row of its file at a new place.

        For record_artifact_move and record_artifact_copy, inside their
        transaction. Nothing of NEW_ID's own is changed: a tag it has is not
        added again; a retired tag, or one of a single-valued namespace in
        which NEW_ID has another tag, is left out; a variable it has keeps
        its value (lab.fn_carry_variables with p_skip_existing). Returns
        tags_carried, variables_carried and not_carried; warns
        "notCarried" when something was left out.
        """
        out = {"tags_carried": [], "variables_carried": 0, "not_carried": []}
        if str(old_id) == str(new_id):
            return out
        tc, tag, ns = self._t("tag_current"), self._t("tag"), self._t("tag_namespace")
        rows = self._fetch(
            "SELECT c.tag, (t.retired_at IS NOT NULL) AS retired, "
            f"EXISTS (SELECT 1 FROM {tc} n WHERE n.entity_kind = 'artifact' "
            "AND n.artifact_id = %s::uuid AND n.tag = c.tag) AS present, "
            f"(SELECT string_agg(n.tag, ', ' ORDER BY n.tag) FROM {tc} n "
            "WHERE ns.cardinality = 'single' AND n.entity_kind = 'artifact' "
            "AND n.artifact_id = %s::uuid AND n.namespace = c.namespace "
            "AND n.tag <> c.tag) AS other "
            f"FROM {tc} c JOIN {tag} t ON t.tag = c.tag "
            f"JOIN {ns} ns ON ns.namespace = t.namespace "
            "WHERE c.entity_kind = 'artifact' AND c.artifact_id = %s::uuid ORDER BY c.tag",
            [new_id, new_id, old_id])
        for row in rows:
            if row["present"]:
                continue
            if row["retired"]:
                out["not_carried"].append(
                    f"tag {row['tag']}: it is retired, and a retired tag cannot be assigned")
            elif row["other"]:
                out["not_carried"].append(
                    f"tag {row['tag']}: the row at the new place has {row['other']} in that "
                    "single-valued namespace")
            else:
                self._fn_tag("artifact", str(new_id), row["tag"], "add",
                             f"carried forward from {old_id}", self.current_person_id)
                out["tags_carried"].append(row["tag"])
        vc = self._t("variable_current")
        for row in self._fetch(
                f"SELECT s.variable, s.value AS was, n.value AS here FROM {vc} s JOIN {vc} n "
                "ON n.entity_kind = s.entity_kind AND n.variable = s.variable "
                "AND n.entity_id = %s::uuid::text WHERE s.entity_kind = 'artifact' "
                "AND s.entity_id = %s::uuid::text AND n.value IS DISTINCT FROM s.value "
                "ORDER BY s.variable", [new_id, old_id]):
            out["not_carried"].append(
                f"variable {row['variable']}: the row at the new place has {row['here']} "
                f"(kept), not {row['was']}")
        out["variables_carried"] = int(self._fetch(
            f"SELECT {self._t('fn_carry_variables')}('artifact', %s::uuid, %s::uuid, true) AS n",
            [old_id, new_id])[0]["n"])
        if out["not_carried"]:
            warn("notCarried", f"Artifact {old_id}: not carried onto artifact {new_id}: "
                 + "; ".join(out["not_carried"]))
        return out

    def mark_artifact_copy(self, artifact_id: str, *, source_artifact_id: str,
                           note: str | None = None, recorded_by: str | None = None) -> int:
        """Record that an artifact's file is a copy of another's; returns copy_id.

        One lab.artifact_copy row: the file of ARTIFACT_ID was copied from
        the file of source_artifact_id, and both are kept (a move is
        record_artifact_move). Both rows must already be registered; to
        register the copy's row and its check with the record, in one
        transaction, use record_artifact_copy. The database refuses a record
        that is not a copy: another checksum or algorithm, the same place, a
        file already recorded as a copy of a file, or a chain of copies that
        would come back to where it started. recorded_by is the current
        person unless named.
        """
        values = {"artifact_id": V.check_uuid(artifact_id, "artifact_id"),
                  "source_artifact_id": V.check_uuid(source_artifact_id, "source_artifact_id")}
        if values["artifact_id"] is None or values["source_artifact_id"] is None:
            raise V.invalid("artifact_id and source_artifact_id are required.")
        _set(values, "note", V.as_text(note, "note"))
        _set(values, "recorded_by", self._by(recorded_by, "recorded_by"))
        return self._insert_returning("artifact_copy", values, "copy_id")

    def get_artifact_copies(self, *, artifact_id: str | None = None,
                            source_artifact_id: str | None = None) -> Rows:
        """The copy records (lab.artifact_copy), oldest first.

        artifact_id= gives what that row is a copy of, source_artifact_id=
        the copies made of it; as recorded, against the rows named then.
        lab.provenance_edge lists the same records as copy_of edges.
        """
        filters = {"artifact_id": V.check_uuid(artifact_id, "artifact_id"),
                   "source_artifact_id": V.check_uuid(source_artifact_id, "source_artifact_id")}
        return self._select_from("artifact_copy", filters, order_by="copy_id")
