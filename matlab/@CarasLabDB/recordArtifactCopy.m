function out = recordArtifactCopy(obj, sourceArtifactId, opts)
%RECORDARTIFACTCOPY Record a copy of an artifact's file at another path: its row, its check and the copy record.
%
%   out = recordArtifactCopy(db, sourceId, StorageRootId=1, ...
%             RelativePath="SUBJ-ID-0421/backup/raw.dat")
%   out = recordArtifactCopy(db, sourceId, StorageRootId=1, ...
%             RelativePath="SUBJ-ID-0421/backup/raw.dat", ...
%             ObservedChecksum=hex, VerifiedAt=tHashed, Note="backup before the clean-up")
%
%   A copy is the same bytes at another place, kept alongside the original:
%   the original's row and file are not touched (a move is
%   RECORDARTIFACTMOVE). This method checks its arguments and calls the
%   server's lab.fn_record_artifact_copy, which writes, in one transaction,
%   so nothing is half recorded:
%
%     1. The row of the copy at its path. An active row that already
%        describes it there (same storage root, path and checksum) is used,
%        if its file is present. Otherwise a new artifact row is registered,
%        its columns copied exactly as stored from the row of
%        SOURCEARTIFACTID: produced_by_event_id, checksum, checksum_algo,
%        size_bytes, role, format, subject_id, session_id and attributes;
%        created_by is the current person. The new row does not supersede
%        the source.
%     2. With ObservedChecksum=: one lab.artifact_verification row with
%        status 'ok' for the row of step 1, observed_checksum
%        ObservedChecksum and verified_at VerifiedAt -- the check the
%        caller made of the bytes of the copy. ObservedChecksum must be the
%        source's checksum (compared ignoring case and surrounding spaces);
%        any other value raises CarasLabDB:checksumMismatch and nothing is
%        written.
%     3. One lab.artifact_copy row: the file of step 1's row is a copy of
%        the file of SOURCEARTIFACTID, with Note.
%     4. The source's current tags and variables are carried onto the row
%        of step 1, as RECORDARTIFACTMOVE carries them (nothing of a row
%        that was there already is overwritten; what is left out is listed
%        in NotCarried and in a CarasLabDB:notCarried warning). From then on
%        the two rows' tags and variables are separate.
%
%   The database refuses the copy record (and so the whole transaction) when
%   the file at the new path is already recorded as a copy of a file, or
%   when it would make a chain of copies come back to where it started
%   (trg_artifact_copy_policy).
%
%   Required:
%       SOURCEARTIFACTID - the active artifact row of the file that was copied
%       StorageRootId    - storage_root.root_id of the copy's place
%       RelativePath     - path below that root, as addArtifact takes it (it
%                          is compared and stored as lab.fn_normalized_path
%                          writes it: '\' read as '/'); it must differ from
%                          the source's place
%   Optional Name=Value:
%       ObservedChecksum - the checksum the caller computed of the copy
%                          (hex, the source's algorithm)
%       VerifiedAt       - when it was computed (datetime with its time zone);
%                          required with ObservedChecksum
%       Note             - free text on the copy record
%
%   Returns a struct with the fields
%       CopyArtifactId   the row of the copy
%       Registered       true when step 1 inserted that row
%       VerificationId   the verification row of step 2 (NaN: none)
%       CopyId           the lab.artifact_copy row of step 3
%       TagsCarried      the tags added to the copy's row (string row)
%       VariablesCarried how many variable values were carried
%       NotCarried       what was left out, one sentence each (string column)
%
%   Errors (nothing is written): CarasLabDB:artifactNotFound
%   (SOURCEARTIFACTID is not an active row), CarasLabDB:invalidValue (the
%   new place is the source's, or VerifiedAt is missing),
%   CarasLabDB:unzonedTime (VerifiedAt has no time zone),
%   CarasLabDB:checksumMismatch, CarasLabDB:fileRecordedGone (an active row
%   describes these bytes at the new path, but its file is recorded as
%   gone: record it 'restored' first).
%
%   To record that two files registered already are a copy and its source,
%   use MARKARTIFACTCOPY.
%
%   See also CARASLABDB, MARKARTIFACTCOPY, GETARTIFACTCOPIES,
%   RECORDARTIFACTMOVE, ADDARTIFACT, ADDARTIFACTVERIFICATION.

    arguments
        obj (1,1) CarasLabDB
        sourceArtifactId (1,1) string
        opts.StorageRootId (1,1) double {mustBeInteger}
        opts.RelativePath (1,1) string
        opts.ObservedChecksum (1,1) string = string(missing)
        opts.VerifiedAt (1,1) datetime = NaT
        opts.Note (1,1) string = string(missing)
    end

    out = obj.pRecordPlace("copy", sourceArtifactId, opts);
end
