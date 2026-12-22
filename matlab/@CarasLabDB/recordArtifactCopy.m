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
%   RECORDARTIFACTMOVE). This method writes, in one transaction, so nothing
%   is half recorded:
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
%       VerifiedAt       - when it was computed; required with ObservedChecksum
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

    sourceArtifactId = CarasLabDB.pCheckUuid(sourceArtifactId, "sourceArtifactId");
    if ismissing(sourceArtifactId)
        error("CarasLabDB:invalidValue", "sourceArtifactId is required.");
    end
    if ismissing(opts.RelativePath) || strlength(strtrim(opts.RelativePath)) == 0
        error("CarasLabDB:invalidValue", "RelativePath is required.");
    end
    checked = obj.pIsProvided(opts.ObservedChecksum);
    if checked && isnat(opts.VerifiedAt)
        error("CarasLabDB:invalidValue", ...
            "VerifiedAt is required with ObservedChecksum: when the checksum was computed.");
    end
    if ~checked && ~isnat(opts.VerifiedAt)
        error("CarasLabDB:invalidValue", ...
            "VerifiedAt is only recorded with ObservedChecksum: give the checksum computed.");
    end

    out = obj.pTransact(@() local_write(obj, sourceArtifactId, opts, checked));
end

% -------------------------------------------------------------------------
function out = local_write(obj, sourceArtifactId, opts, checked)
%LOCAL_WRITE The writes of RECORDARTIFACTCOPY. Runs inside PTRANSACT.
    rows = obj.pRowsAsText(obj.pT("artifact_active"), ...
        "r.artifact_id = " + obj.sqlLiteral(sourceArtifactId) + "::uuid", "artifact_id");
    if isempty(rows)
        error("CarasLabDB:artifactNotFound", ...
            "No active artifact with id %s: a copy is recorded against the current row.", ...
            sourceArtifactId);
    end
    src = rows{1};

    % The new path as the database writes it (lab.fn_normalized_path, the one
    % definition), so that the source's own place is recognised however it
    % is spelled.
    P = obj.pSelect("SELECT " + obj.pT("fn_normalized_path") + "(" + ...
        obj.sqlLiteral(opts.RelativePath) + ") AS relative_path;");
    newPath = CarasLabDB.pColText(P.relative_path(1));
    if double(src.storage_root_id) == opts.StorageRootId ...
            && src.relative_path == newPath
        error("CarasLabDB:invalidValue", ...
            "%s is the place of artifact %s itself: a copy is at another path.", ...
            opts.RelativePath, sourceArtifactId);
    end
    observed = string(missing);
    if checked
        observed = lower(strtrim(opts.ObservedChecksum));
        if observed ~= src.checksum
            error("CarasLabDB:checksumMismatch", ...
                "The file at %s has checksum %s, not the %s of artifact %s: it is not " + ...
                "the same bytes, so it is not a copy of that file.", ...
                opts.RelativePath, observed, src.checksum, sourceArtifactId);
        end
    end

    % 1. The row of the copy: an active one, or a new one.
    there = obj.getArtifacts(StorageRootId=opts.StorageRootId, ...
        RelativePath=newPath, Checksum=src.checksum, ActiveOnly=true);
    out = struct("CopyArtifactId", string(missing), "Registered", false, ...
        "VerificationId", NaN, "CopyId", NaN, "TagsCarried", strings(1, 0), ...
        "VariablesCarried", 0, "NotCarried", strings(0, 1));
    if height(there) > 0
        ids = CarasLabDB.pColText(there.artifact_id);
        present = obj.getArtifacts(StorageRootId=opts.StorageRootId, ...
            RelativePath=newPath, Checksum=src.checksum, ActiveOnly=true, PresentOnly=true);
        if height(present) == 0
            error("CarasLabDB:fileRecordedGone", ...
                "Artifact %s describes these bytes at %s, but its file is recorded as " + ...
                "replaced, moved or deleted. Record it 'restored' first, then the copy.", ...
                ids(1), newPath);
        end
        out.CopyArtifactId = CarasLabDB.pColText(present.artifact_id(1));
    else
        s = struct( ...
            "produced_by_event_id", src.produced_by_event_id, ...
            "storage_root_id",      opts.StorageRootId, ...
            "relative_path",        newPath, ...
            "checksum",             src.checksum, ...
            "checksum_algo",        src.checksum_algo);
        for col = ["size_bytes", "role", "format", "subject_id", "session_id", "attributes"]
            s = obj.pSet(s, col, src.(col));    % exact text; NULL left to the default
        end
        s = obj.pSet(s, "created_by", obj.pCreatedBy(string(missing)));
        out.CopyArtifactId = obj.pInsertReturning(obj.pT("artifact"), s, "artifact_id");
        out.Registered = true;
    end

    % 2. The check of the copy, as the caller made it.
    if checked
        out.VerificationId = obj.addArtifactVerification(ArtifactId=out.CopyArtifactId, ...
            Status="ok", ObservedChecksum=observed, VerifiedAt=opts.VerifiedAt);
    end

    % 3. The copy record.
    out.CopyId = obj.markArtifactCopy(out.CopyArtifactId, ...
        SourceArtifactId=sourceArtifactId, Note=opts.Note);

    % 4. The source's tags and variables, onto the copy's row (last, so that a
    %    copy the database refuses warns about nothing).
    carried = obj.pCarryToFile(sourceArtifactId, out.CopyArtifactId);
    out.TagsCarried = carried.TagsCarried;
    out.VariablesCarried = carried.VariablesCarried;
    out.NotCarried = carried.NotCarried;
end
