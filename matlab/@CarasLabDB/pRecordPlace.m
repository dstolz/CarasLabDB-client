function out = pRecordPlace(obj, what, artifactId, opts)
%PRECORDPLACE A file of the same bytes at another place: RECORDARTIFACTMOVE ("move") and RECORDARTIFACTCOPY ("copy").
%   Checks what needs no database, then makes one call of the server's
%   lab.fn_record_artifact_move / fn_record_artifact_copy, which does the
%   writing. OPTS has StorageRootId, RelativePath, ObservedChecksum,
%   VerifiedAt and Note, and for a move OccurredAt. What the function did
%   not carry is a CarasLabDB:notCarried warning. OUT is the struct the two
%   methods document.

    arguments
        obj (1,1) CarasLabDB
        what (1,1) string {mustBeMember(what, ["move", "copy"])}
        artifactId (1,1) string
        opts (1,1) struct
    end

    if what == "move"
        idColumn = "artifact_id";
        idArgument = "artifactId";
        newRow = ["SuccessorArtifactId", "successor_artifact_id"];
        logRow = ["DispositionId", "disposition_id"];
    else
        idColumn = "source_artifact_id";
        idArgument = "sourceArtifactId";
        newRow = ["CopyArtifactId", "copy_artifact_id"];
        logRow = ["CopyId", "copy_id"];
    end

    artifactId = CarasLabDB.pCheckUuid(artifactId, idArgument);
    if ismissing(artifactId)
        error("CarasLabDB:invalidValue", "%s is required.", idArgument);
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

    record = struct();
    record.(idColumn) = artifactId;
    record.storage_root_id = opts.StorageRootId;
    record.relative_path = opts.RelativePath;       % as given: the function writes it its one way
    if what == "move"
        record.occurred_at = local_zoned(opts.OccurredAt, "OccurredAt");
    end
    if checked
        record.observed_checksum = strtrim(opts.ObservedChecksum);
        record.verified_at = local_zoned(opts.VerifiedAt, "VerifiedAt");
    end
    record = obj.pSet(record, "note", opts.Note);
    record = obj.pSet(record, "recorded_by", obj.CurrentPersonId);

    answer = obj.pCallWrite(obj.pT("fn_record_artifact_" + what) + "(" + ...
        CarasLabDB.pColumnsLiteral(record) + ")", ...
        @(a) local_warnNotCarried(artifactId, string(a.(newRow(2))), a));

    verificationId = NaN;       % null: no check was given
    if ~isempty(answer.verification_id)
        verificationId = double(answer.verification_id);
    end
    out = struct();
    out.(newRow(1)) = string(answer.(newRow(2)));
    out.Registered = logical(answer.registered);
    out.VerificationId = verificationId;
    out.(logRow(1)) = double(answer.(logRow(2)));
    out.TagsCarried = reshape(string(answer.tags_carried), 1, []);
    out.VariablesCarried = double(answer.variables_carried);
    out.NotCarried = reshape(string(answer.not_carried), [], 1);
end

% -------------------------------------------------------------------------
function t = local_zoned(t, name)
%LOCAL_ZONED Refuse a datetime without its time zone (CarasLabDB:unzonedTime).
    if isempty(t.TimeZone)
        error("CarasLabDB:unzonedTime", ...
            "%s has no time zone. Give the zone it was read in, e.g. " + ...
            "datetime(..., ""TimeZone"", ""America/New_York"").", name);
    end
end

function local_warnNotCarried(oldId, newId, answer)
%LOCAL_WARNNOTCARRIED Say which tags and variables were not carried onto the row at the new place.
    left = reshape(string(answer.not_carried), 1, []);
    if ~isempty(left)
        warning("CarasLabDB:notCarried", ...
            "Artifact %s: not carried onto artifact %s:\n  %s", oldId, newId, ...
            strjoin(left, newline + "  "));
    end
end
