function newEventId = supersedeEvent(obj, oldEventId, opts)
%SUPERSEDEEVENT Correct an event by inserting a superseding copy.
%
%   The schema is append-only. To "edit" an event you insert a new event of
%   the same type whose supersedes column points at the row being replaced;
%   the event_active view then hides the old row. This method checks your
%   overrides and calls the server's lab.fn_supersede_event, which writes the
%   new pair, and all that it takes over, in one transaction.
%
%   newId = supersedeEvent(db, oldEventId)                       % exact re-log
%   newId = supersedeEvent(db, oldEventId, Notes="corrected weight")
%   newId = supersedeEvent(db, oldEventId, ...
%               DetailOverrides=struct("weight_g", 71.9))
%   newId = supersedeEvent(db, oldEventId, ...
%               EventOverrides=struct("session_id", sid), OccurredAt=t)
%   newId = supersedeEvent(db, oldEventId, ...
%               DetailOverrides=struct("water_ml", missing))     % clear a value
%   newId = supersedeEvent(db, oldEventId, CarryInputs=false)    % then addEventInput
%
%   Name=Value:
%       OccurredAt      - override the base occurred_at (datetime with its time zone)
%       Notes           - override the base notes
%       EventOverrides  - struct of lab.event column -> new value
%       DetailOverrides - struct of detail-table column -> new value
%       CarryInputs     - true (default): copy the old event's event_input
%                         edges to the new event. false: copy none, because
%                         the inputs themselves were wrong; declare the right
%                         ones on the returned event with ADDEVENTINPUT.
%
%   Override struct field names must be actual database column names (e.g.
%   "subject_id", "weight_g"). A field holding missing, string(missing), NaN,
%   NaT or [] sets that column to NULL. The database names every field that
%   is not a column, or that it sets itself, and every value a column does not
%   take, all at once (CarasLabDB:invalidValue, nothing written). A value is held to its column's kind
%   before anything is written: a column ending in _at takes a datetime with
%   its time zone (CarasLabDB:unzonedTime; text is refused), and n_channels,
%   trials_completed and form_version a whole number (CarasLabDB:invalidValue;
%   the database would round 64.6 to 65). Every column not overridden is
%   carried forward from the superseded row exactly as stored: the database
%   copies it, so numbers keep their digits and timestamps their instant and
%   microseconds. recorded_by is set to the current person; recorded_at is
%   regenerated, and recorded_login is stamped by the database.
%
%   In the same transaction the correction also takes over the event's
%   provenance (the same carry-forward as Supersedes= on an addXEvent method):
%     * its event_input edges (the artifacts it consumed) are copied to the
%       new event, unless CarryInputs=false. A correction that declares no
%       inputs where the old event had some is reported by
%       lab.fn_check_integrity() as input_not_carried_forward;
%     * every active artifact it produced is superseded by a copy whose
%       produced_by_event_id is the new event, so the corrected event lists
%       its files. The copy is filed under the new event's subject_id and
%       session_id wherever the new event has one, so a correction that
%       moves the event to another animal or session moves its files with
%       it (the database rejects a file left under the old one);
%     * the event's current tags, and each re-pointed artifact's, are
%       copied onto the new rows (new 'add' rows in lab.tag_assignment
%       noted "carried forward from <old id>"), so the correction matches
%       the same tag filters. Retired tags cannot be assigned and are
%       skipped with a CarasLabDB:retiredTagsNotCarried warning
%       (fn_check_integrity then reports tag_not_carried_forward).
%   The current variables of the event and of each re-pointed artifact are
%   copied to the new rows by the database itself (see GETVARIABLES).
%
%   Returns the new event_id (uuid string).
%
%   Errors (nothing is written): CarasLabDB:eventNotFound,
%   CarasLabDB:detailNotFound (the event has no detail row),
%   CarasLabDB:entryWithdrawn (a form entry that was retracted),
%   CarasLabDB:invalidValue, CarasLabDB:unzonedTime,
%   CarasLabDB:supersedesNotOverridable; an event that is corrected already
%   is refused by the database, with its reason.
%
%   See also CARASLABDB, SUPERSEDEARTIFACT, ADDEVENTINPUT, ARTIFACTLINEAGE.

    arguments
        obj (1,1) CarasLabDB
        oldEventId (1,1) string
        opts.OccurredAt (1,1) datetime = NaT
        opts.Notes (1,1) string = string(missing)
        opts.EventOverrides (1,1) struct = struct()
        opts.DetailOverrides (1,1) struct = struct()
        opts.CarryInputs (1,1) logical = true
    end

    if isfield(opts.EventOverrides, "supersedes")
        error("CarasLabDB:supersedesNotOverridable", ...
            "supersedes is set by this method and cannot be overridden.");
    end

    oldEventId = CarasLabDB.pCheckUuid(oldEventId, "oldEventId");
    if ismissing(oldEventId)
        error("CarasLabDB:invalidValue", "oldEventId is required.");
    end

    % The changes to the old event; every other column is carried forward by
    % the database. A field holding no value sets its column to NULL.
    event = struct();
    event = obj.pSet(event, "occurred_at", CarasLabDB.pZoned(opts.OccurredAt, "OccurredAt"));
    event = obj.pSet(event, "notes", opts.Notes);
    event = obj.pMergeOverrides(event, opts.EventOverrides, "EventOverrides");
    detail = obj.pMergeOverrides(struct(), opts.DetailOverrides, "DetailOverrides");

    newEventId = obj.pSupersedeEvent(oldEventId, event, detail, true, opts.CarryInputs);
end
