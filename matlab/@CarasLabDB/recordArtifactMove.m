function out = recordArtifactMove(obj, artifactId, opts)
%RECORDARTIFACTMOVE Record that an artifact's file is now at another path, with the same bytes.
%
%   out = recordArtifactMove(db, aid, StorageRootId=1, ...
%             RelativePath="SUBJ-ID-0421/archive/raw.dat", OccurredAt=t)
%   out = recordArtifactMove(db, aid, StorageRootId=1, ...
%             RelativePath="SUBJ-ID-0421/archive/raw.dat", OccurredAt=t, ...
%             ObservedChecksum=hex, VerifiedAt=tHashed, Note="found by its checksum")
%
%   A file that has moved is not corrected (its row is a true record of what
%   was produced, and the analyses that read it go on pointing at it) and not
%   retracted: its file is recorded as 'moved' in lab.artifact_disposition,
%   which names the row of the same bytes at the new path. This method
%   checks its arguments and calls the server's lab.fn_record_artifact_move,
%   which writes all of that in one transaction, so nothing is half recorded:
%
%     1. The row of the file at its new path. An active row that already
%        describes it there (same storage root, path and checksum) is used,
%        if its file is present. Otherwise a new artifact row is
%        registered, its columns copied exactly as stored from the row of
%        ARTIFACTID: produced_by_event_id, checksum, checksum_algo,
%        size_bytes, role, format, subject_id, session_id and attributes;
%        created_by is the current person. The new row does not supersede
%        the old one.
%     2. With ObservedChecksum=: one lab.artifact_verification row with
%        status 'ok' for the row of step 1, observed_checksum
%        ObservedChecksum and verified_at VerifiedAt -- the check the
%        caller made of the bytes at the new path. ObservedChecksum must be
%        the old row's checksum (compared ignoring case and surrounding
%        spaces); any other value raises CarasLabDB:checksumMismatch and
%        nothing is written.
%     3. A 'moved' disposition of ARTIFACTID's file, successor the row of
%        step 1, occurred_at OccurredAt, with Note.
%     4. The old row's current tags and variables are carried onto the row
%        of step 1, so the file at its new path is found by the same tag
%        filters and has the same values. Nothing of a row that was there
%        already is overwritten: a tag it has is not added again, a tag of a
%        single-valued namespace in which it has another tag is left out,
%        and a variable it has keeps its value; a retired tag cannot be
%        assigned and is left out. Tags are added through lab.fn_tag, noted
%        "carried forward from <ARTIFACTID>"; variables through
%        lab.fn_carry_variables, which keeps each value's set_at and set_by.
%        What is left out is listed in NotCarried and in a
%        CarasLabDB:notCarried warning. The old row keeps its own.
%
%   The old row stays active and leaves lab.artifact_present; the integrity
%   checks and tools/verify_artifacts.py then look for the file at its new
%   path only. The database refuses the move (and so the whole transaction)
%   when the old file is already recorded as replaced, moved or deleted.
%
%   Required:
%       ARTIFACTID     - the active artifact row whose file moved
%       StorageRootId  - storage_root.root_id of the new place
%       RelativePath   - path below that root, as addArtifact takes it (it is
%                        compared and stored as lab.fn_normalized_path writes
%                        it: '\' read as '/'); it must differ from the old path
%       OccurredAt     - when the file moved (datetime with its time zone)
%   Optional Name=Value:
%       ObservedChecksum - the checksum the caller computed of the file at
%                          its new path (hex, the old row's algorithm)
%       VerifiedAt       - when it was computed (datetime with its time zone);
%                          required with ObservedChecksum
%       Note             - free text on the disposition
%
%   Returns a struct with the fields
%       SuccessorArtifactId  the row of the file at its new path
%       Registered           true when step 1 inserted that row
%       VerificationId       the verification row of step 2 (NaN: none)
%       DispositionId        the disposition row of step 3
%       TagsCarried          the tags added to that row (string row)
%       VariablesCarried     how many variable values were carried
%       NotCarried           what was left out, one sentence each (string column)
%
%   Errors (nothing is written): CarasLabDB:artifactNotFound (ARTIFACTID is
%   not an active row), CarasLabDB:invalidValue (the new path is the old
%   one, or VerifiedAt is missing), CarasLabDB:unzonedTime (a time without
%   its time zone), CarasLabDB:checksumMismatch,
%   CarasLabDB:fileRecordedGone (an active row describes these bytes at the
%   new path, but its file is recorded as gone: record it 'restored' first).
%
%   See also CARASLABDB, ADDARTIFACTDISPOSITION, ADDARTIFACT,
%   ADDARTIFACTVERIFICATION, GETARTIFACTDISPOSITIONS.

    arguments
        obj (1,1) CarasLabDB
        artifactId (1,1) string
        opts.StorageRootId (1,1) double {mustBeInteger}
        opts.RelativePath (1,1) string
        opts.OccurredAt (1,1) datetime
        opts.ObservedChecksum (1,1) string = string(missing)
        opts.VerifiedAt (1,1) datetime = NaT
        opts.Note (1,1) string = string(missing)
    end

    if isnat(opts.OccurredAt)
        error("CarasLabDB:invalidValue", "OccurredAt is required: when the file moved.");
    end
    out = obj.pRecordPlace("move", artifactId, opts);
end
