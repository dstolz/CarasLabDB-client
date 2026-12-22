function eventIds = addHusbandryBatch(obj, T, opts)
%ADDHUSBANDRYBATCH Record one sheet of husbandry readings, one event per row, all or none.
%
%   T = table(["SUBJ-ID-0421"; "SUBJ-ID-0422"; "SUBJ-ID-0423"], [71.9; NaN; 68.2], ...
%             VariableNames=["subject_id", "weight_g"]);
%   ids = addHusbandryBatch(db, T, OccurredAt=datetime("now", "TimeZone", "local"))
%   ids = addHusbandryBatch(db, T, Measure="water_restriction", Notes="week 3")
%
%   T is a table with a variable subject_id and any of
%       weight_g       numeric, grams, > 0     (NaN = not measured)
%       water_ml       numeric, millilitres, >= 0 (NaN = not measured)
%       health_status  text                    (missing or blank = none)
%       notes          text, stored on that row's event
%   Other variables of T are ignored. One husbandry event (lab.event +
%   lab.husbandry_event, like ADDHUSBANDRYEVENT) is written for every row
%   that has at least one of those four values; a row with none -- an animal
%   that was not weighed -- is skipped.
%
%   Everything is validated before anything is written: T must have
%   subject_id and at least one of the four variables, every row with a
%   value needs a subject_id, weights must be positive and water volumes
%   non-negative (CarasLabDB:invalidValue names the rows). The events are
%   then inserted in ONE transaction, so a failure on any row -- a
%   subject_id that does not exist, say -- leaves none of them behind.
%
%   Name=Value:
%       OccurredAt - when the readings were taken, for every row (default:
%                    now). Pass it for readings entered after the fact.
%       Measure    - what was measured, stored on every event (default
%                    "weight"; e.g. "health_check", "water_restriction")
%       Notes      - note for the rows that have none of their own
%       RecordedBy - person_id (default: the current person)
%       EventIds   - one uuid per row of T, in row order (below)
%
%   EventIds makes the sheet safe to send again when the answer to it was
%   lost: the caller mints the ids and keeps them with the sheet. A row with
%   a value needs its id; that of a skipped row may be missing and is not
%   used. Each event is then written through lab.fn_record_event under its
%   id and a digest of all that is recorded. The same sheet sent again (the
%   same EventIds, values, OccurredAt, Measure, Notes and RecordedBy: give
%   OccurredAt, whose default is another time at each call) writes nothing
%   and returns the same ids. Another sheet under those ids -- a value
%   changed, a row more or a row less -- is refused with nothing written
%   (CarasLabDB:idConflict): correct a stored reading with SUPERSEDEEVENT,
%   and send new readings under ids of their own. As in RECORDEVENT,
%   OccurredAt must then carry a time zone (CarasLabDB:unzonedTime).
%
%   Returns the new event ids as a string column with one element per row of
%   T, in row order; the element of a skipped row is missing.
%
%   See also CARASLABDB, ADDHUSBANDRYEVENT, GETSUBJECTCURRENT, SUPERSEDEEVENT, RECORDEVENT.

    arguments
        obj (1,1) CarasLabDB
        T table
        opts.OccurredAt (1,1) datetime = datetime("now", "TimeZone", "local")
        opts.Measure (1,1) string = "weight"
        opts.Notes (1,1) string = string(missing)
        opts.RecordedBy (1,1) string = string(missing)
        opts.EventIds = []
    end

    % ---- validate: nothing is sent to the database before this passes ----
    valueVars = ["weight_g", "water_ml", "health_status", "notes"];
    names = string(T.Properties.VariableNames);
    if ~ismember("subject_id", names)
        error("CarasLabDB:invalidValue", "T needs a subject_id variable.");
    end
    if ~any(ismember(valueVars, names))
        error("CarasLabDB:invalidValue", ...
            "T needs at least one of the variables %s.", strjoin(valueVars, ", "));
    end
    if ismissing(opts.Measure) || strlength(strip(opts.Measure)) == 0
        error("CarasLabDB:invalidValue", "Measure must not be blank.");
    end
    if isnat(opts.OccurredAt)
        error("CarasLabDB:invalidValue", "OccurredAt must be a date and time, not NaT.");
    end

    nRows = height(T);
    eventIds = repmat(string(missing), nRows, 1);
    withIds = ~(isnumeric(opts.EventIds) && isempty(opts.EventIds));    % [] is "not given"
    given = eventIds;
    if withIds
        if ~(isstring(opts.EventIds) || ischar(opts.EventIds) || iscellstr(opts.EventIds))
            error("CarasLabDB:invalidValue", "EventIds must be uuids, as text.");
        end
        ids = reshape(string(opts.EventIds), [], 1);
        if numel(ids) ~= nRows
            error("CarasLabDB:invalidValue", ...
                "EventIds has %d ids for the %d rows of T: give one per row, in row order. " + ...
                "Nothing was written.", numel(ids), nRows);
        end
        for r = 1:nRows
            given(r) = CarasLabDB.pCheckUuid(ids(r), "EventIds");
        end
        named = given(~ismissing(given));
        if numel(unique(named)) < numel(named)
            error("CarasLabDB:invalidValue", ...
                "EventIds names an id more than once. Nothing was written.");
        end
        if isempty(opts.OccurredAt.TimeZone)
            error("CarasLabDB:unzonedTime", ...
                "OccurredAt has no time zone. Give the zone it was read in, e.g. " + ...
                "datetime(..., ""TimeZone"", ""America/New_York"").");
        end
    end
    if nRows == 0
        return
    end

    subject = local_textColumn(T, "subject_id");
    weight  = local_numberColumn(T, "weight_g");
    water   = local_numberColumn(T, "water_ml");
    health  = local_textColumn(T, "health_status");
    notes   = local_textColumn(T, "notes");

    hasValue = ~isnan(weight) | ~isnan(water) | ~ismissing(health) | ~ismissing(notes);
    local_refuse(hasValue & ismissing(subject), "have a value but no subject_id");
    local_refuse(~isnan(weight) & ~(isfinite(weight) & weight > 0), ...
        "have a weight_g that is not a positive number");
    local_refuse(~isnan(water) & ~(isfinite(water) & water >= 0), ...
        "have a water_ml that is not zero or a positive number");
    if withIds
        local_refuse(hasValue & ismissing(given), "have a value but no id in EventIds");
    end

    rows = find(hasValue);
    if isempty(rows) && all(ismissing(given))
        return      % no row has a value: nothing to record
    end

    % ---- one insert struct pair per row to write ----
    recordedBy = obj.pCreatedBy(opts.RecordedBy);
    bases = cell(1, numel(rows));
    details = cell(1, numel(rows));
    for k = 1:numel(rows)
        r = rows(k);
        note = notes(r);
        if ismissing(note)
            note = opts.Notes;
        end
        base = struct("event_type", "husbandry");
        base.occurred_at = opts.OccurredAt;
        base.subject_id = subject(r);
        base = obj.pSet(base, "notes", note);
        base = obj.pSet(base, "recorded_by", recordedBy);

        detail = struct("measure", opts.Measure);
        detail = obj.pSet(detail, "weight_g", weight(r));
        detail = obj.pSet(detail, "water_ml", water(r));
        detail = obj.pSet(detail, "health_status", health(r));

        bases{k} = base;
        details{k} = detail;
    end

    % ---- write: every event of the sheet, or none ----
    if withIds
        calls = strings(1, numel(rows));
        for k = 1:numel(rows)
            record = bases{k};
            record.event_id = given(rows(k));
            record.occurred_at.TimeZone = "UTC";    % the digest is of the instant, however it is told
            record.detail = details{k};
            text = CarasLabDB.pJson(record);
            calls(k) = "SELECT " + obj.pT("fn_record_event") + "(" + ...
                obj.sqlLiteral(CarasLabDB.jsonText(text)) + ", " + ...
                obj.sqlLiteral(CarasLabDB.pTextSha256(text)) + ", false)::text AS answer;";
        end
        try
            obj.pTransact(@() local_recordSheet(obj, calls, rows, given));
        catch ME
            throw(CarasLabDB.pRecordError(ME));
        end
        eventIds(rows) = given(rows);
        return
    end
    detailTable = obj.pT("husbandry_event");
    eventIds(rows) = obj.pTransact(@() obj.pInsertEventBatch(bases, detailTable, details));
end

% -------------------------------------------------------------------------
function done = local_recordSheet(obj, calls, rows, given)
%LOCAL_RECORDSHEET Send CALLS, the lab.fn_record_event of each of ROWS. Run only inside PTRANSACT.
%   A sheet is stored whole or not at all, so when some of the ids GIVEN are
%   events already and others are not (or the id of a row that has no value
%   is one) it is not the sheet that was sent before: CarasLabDB:idConflict.
    existing = false(numel(rows), 1);
    for k = 1:numel(rows)
        R = obj.pWrite(calls(k));
        answer = jsondecode(char(CarasLabDB.pColText(R.answer(1))));
        existing(k) = string(answer.outcome) == "existing";
    end
    % After the rows are sent: each waited for another sender of its id.
    isBlank = ~ismissing(given);
    isBlank(rows) = false;
    blank = find(isBlank);
    emptied = [];
    if ~isempty(blank)
        lits = strings(1, numel(blank));
        for k = 1:numel(blank)
            lits(k) = obj.sqlLiteral(given(blank(k)));
        end
        R = obj.pSelect("SELECT event_id::text AS event_id FROM " + obj.pT("event") + ...
            " WHERE event_id = ANY(ARRAY[" + strjoin(lits, ", ") + "]::uuid[])");
        if height(R) > 0
            emptied = blank(ismember(given(blank), CarasLabDB.pColText(R.event_id)));
        end
    end
    what = "";
    if ~isempty(emptied)
        what = "row(s) " + local_list(emptied) + " have no value, but their ids are events";
    elseif any(existing) && ~all(existing)
        what = "row(s) " + local_list(rows(existing)) + " are recorded and row(s) " + ...
            local_list(rows(~existing)) + " are not";
    end
    if what ~= ""
        error("CarasLabDB:idConflict", ...
            "Another sheet is in the database under these EventIds: %s. Nothing was " + ...
            "written. Send new readings under ids of their own.", what);
    end
    done = true;
end

function t = local_list(rows)
%LOCAL_LIST Row numbers as text: "2, 3".
    t = strjoin(string(reshape(rows, 1, [])), ", ");
end

function col = local_textColumn(T, name)
%LOCAL_TEXTCOLUMN Variable NAME of T as a string column; missing where blank or absent.
    nRows = height(T);
    col = repmat(string(missing), nRows, 1);
    if ~ismember(name, string(T.Properties.VariableNames))
        return
    end
    try
        v = string(T.(char(name)));
    catch
        error("CarasLabDB:invalidValue", "T.%s must hold text.", name);
    end
    if ~isequal(size(v), [nRows 1])
        error("CarasLabDB:invalidValue", "T.%s must be a single column of text.", name);
    end
    isBlank = ismissing(v);
    isBlank(~isBlank) = strlength(strip(v(~isBlank))) == 0;
    v(isBlank) = missing;
    col = v;
end

function col = local_numberColumn(T, name)
%LOCAL_NUMBERCOLUMN Variable NAME of T as a numeric column of its own class; NaN where absent.
    nRows = height(T);
    col = NaN(nRows, 1);
    if ~ismember(name, string(T.Properties.VariableNames))
        return
    end
    v = T.(char(name));
    if ~(isnumeric(v) && isreal(v) && isequal(size(v), [nRows 1]))
        error("CarasLabDB:invalidValue", ...
            "T.%s must be a single numeric column (NaN where there is no value).", name);
    end
    col = v;        % not double(v): a single(68.2) is 68.1999969482422 as a double
end

function local_refuse(bad, problem)
%LOCAL_REFUSE Raise CarasLabDB:invalidValue naming the rows of T flagged in BAD.
    if any(bad)
        rowList = strjoin(string(reshape(find(bad), 1, [])), ", ");
        error("CarasLabDB:invalidValue", "Row(s) %s of T %s. Nothing was written.", rowList, problem);
    end
end
