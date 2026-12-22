function eventIds = addLitterPups(obj, litterId, pups, opts)
%ADDLITTERPUPS Register the pups of a litter: a subject and a birth event each, all or none.
%
%   ids = db.addLitterPups("LITTER-ID-31", ["SUBJ-ID-0501" "SUBJ-ID-0502"], ProjectId=pid)
%   T = table(["SUBJ-ID-0501"; "SUBJ-ID-0502"], ["F"; "M"], [2.9; NaN], ...
%             VariableNames=["subject_id", "sex", "birth_weight_g"]);
%   ids = db.addLitterPups("LITTER-ID-31", T, ProjectId=pid)
%
%   PUPS is the new subject ids (text), or a table with a variable
%   subject_id and any of
%       sex             "F", "M" or "U" (missing or blank = "U", undetermined)
%       birth_weight_g  numeric, grams, > 0 (NaN = not measured)
%   and no other variable. ADDLITTER takes the same with Pups=, to add the
%   litter and its pups in one step; this method is for a litter that is
%   recorded already, for instance when the pups get their ids at weaning.
%
%   The rest comes from the records, through lab.fn_add_litter_pups: the
%   date of birth is the litter's BornOn, the dam and sire are its breeder
%   pair's (one the pair does not name is not recorded), and the source is
%   "bred_in_house". The birth event is at 12:00 in America/New_York on that
%   date with attributes.occurred_precision = "day", since the record gives
%   a date and not a time. The litter's own pup count is not changed.
%
%   Name=Value:
%       ProjectId   - the pups' project (required)
%       SpeciesCode - the pups' species (default: their parents', when both
%                     have the same one recorded; otherwise it must be given)
%       CreatedBy   - person_id (default: the current person)
%
%   The database refuses a litter with no date of birth and a subject id
%   that exists; then none of the pups is registered. Returns the birth
%   event ids as a string column, one per pup, in the order given.
%
%   See also CARASLABDB, ADDLITTER, GETLITTERS, ADDSUBJECT, ADDBIRTHEVENT.

    arguments
        obj (1,1) CarasLabDB
        litterId (1,1) string
        pups
        opts.ProjectId (1,1) string = string(missing)
        opts.SpeciesCode (1,1) string = string(missing)
        opts.CreatedBy (1,1) string = string(missing)
    end

    if ismissing(litterId)
        error("CarasLabDB:invalidValue", "litterId is required.");
    end
    R = obj.pWrite("SELECT event_id::text AS event_id FROM " + ...
        obj.pLitterPupsCall(obj.sqlLiteral(litterId), pups, opts) + ...
        " WITH ORDINALITY ORDER BY ordinality;");
    eventIds = CarasLabDB.pColText(R.event_id);
end
