function updateLitter(obj, litterId, opts)
%UPDATELITTER In-place update of a litter (lab.litter).
%
%   updateLitter(db, litterId, Name=Value) changes the litter whose
%   litter_id is LITTERID. Litters are records the lab keeps up to date, so
%   a change is an ordinary UPDATE; the database records the previous row,
%   the new row and the login that changed it in lab.row_history.
%
%   Only the arguments you supply are changed; omitted ones are left
%   untouched (use Clear= to set a column to NULL). The litter_id and who
%   created the litter are never changed here (a litter with births keeps
%   its id: lab.birth_event refers to it).
%
%   Name=Value:
%       PairCode        - the pair (a breeder pair that exists)
%       LitterNumber    - the pair's 1st, 2nd, ... litter (a whole number > 0)
%       BornOn          - datetime (date part is stored)
%       NPups           - the count the breeding record gives (whole, >= 0)
%       ScheduledWeanOn - the date the record plans for weaning
%       ClaimedBy       - person_id
%       Notes           - free text
%       Clear           - columns to set to NULL, any of "pair_code",
%                         "litter_number", "born_on", "n_pups",
%                         "scheduled_wean_on", "claimed_by", "notes". A
%                         column cannot be both cleared and set
%                         (CarasLabDB:clearAndSet).
%       Expect      - a struct, column = the value you loaded for it: the row
%                     is written only if each still holds it, decided in the
%                     UPDATE itself; else CarasLabDB:rowChanged and nothing is
%                     written (see UPDATESUBJECT). missing, NaN, NaT or []
%                     expects NULL; a time needs its zone.
%
%   A litter_id that matches no litter is CarasLabDB:litterNotFound.
%
%   Example:
%       db.updateLitter("LITTER-ID-31", NPups=5, Notes="one pup lost day 2");
%
%   See also CARASLABDB, ADDLITTER, GETLITTERS.

    arguments
        obj (1,1) CarasLabDB
        litterId (1,1) string
        opts.PairCode (1,1) string = string(missing)
        opts.LitterNumber double {mustBeInteger, mustBePositive, mustBeScalarOrEmpty} = []
        opts.BornOn (1,1) datetime = NaT
        opts.NPups double {mustBeInteger, mustBeNonnegative, mustBeScalarOrEmpty} = []
        opts.ScheduledWeanOn (1,1) datetime = NaT
        opts.ClaimedBy (1,1) string = string(missing)
        opts.Notes (1,1) string = string(missing)
        opts.Clear (1,:) string = strings(1, 0)
        opts.Expect (1,1) struct = struct()
    end

    s = struct();
    s = obj.pSet(s, "pair_code", opts.PairCode);
    s = obj.pSet(s, "litter_number", opts.LitterNumber);
    s = CarasLabDB.pSetDate(s, "born_on", opts.BornOn);
    s = obj.pSet(s, "n_pups", opts.NPups);
    s = CarasLabDB.pSetDate(s, "scheduled_wean_on", opts.ScheduledWeanOn);
    s = obj.pSet(s, "claimed_by", opts.ClaimedBy);
    s = obj.pSet(s, "notes", opts.Notes);
    s = obj.pApplyClear(s, opts.Clear, ["pair_code", "litter_number", "born_on", "n_pups", ...
        "scheduled_wean_on", "claimed_by", "notes"]);

    expected = obj.pExpect(opts.Expect, struct( ...
        "litter_id", "text", "pair_code", "text", "litter_number", "int", "born_on", "date", ...
        "n_pups", "int", "scheduled_wean_on", "date", "claimed_by", "uuid", "notes", "text", ...
        "created_at", "time", "created_by", "uuid", "created_login", "text"));

    n = obj.pUpdate(obj.pT("litter"), s, "litter_id = " + obj.sqlLiteral(litterId), "litter_id", ...
        expected);
    if n == 0
        error("CarasLabDB:litterNotFound", "No litter with id %s.", litterId);
    end
end
