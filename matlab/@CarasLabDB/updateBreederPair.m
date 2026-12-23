function updateBreederPair(obj, pairCode, opts)
%UPDATEBREEDERPAIR In-place update of a breeder pair (lab.breeder_pair).
%
%   updateBreederPair(db, pairCode, Name=Value) changes the pair whose
%   pair_code is PAIRCODE. Breeder pairs are records the lab keeps up to
%   date, so a change is an ordinary UPDATE; the database records the
%   previous row, the new row and the login that changed it in
%   lab.row_history.
%
%   Only the arguments you supply are changed; omitted ones are left
%   untouched (use Clear= to set a column to NULL). The pair_code and who
%   created the pair are never changed here.
%
%   Name=Value:
%       DamSubjectId  - the dam (a subject that exists)
%       SireSubjectId - the sire (a subject that exists)
%       ArrivedOn     - datetime (date part is stored)
%       RetiredOn     - datetime: the pair is retired from that date
%       Notes         - free text
%       Clear         - columns to set to NULL, any of "dam_subject_id",
%                       "sire_subject_id", "arrived_on", "retired_on",
%                       "notes". A column cannot be both cleared and set
%                       (CarasLabDB:clearAndSet).
%       Expect      - a struct, column = the value you loaded for it: the row
%                     is written only if each still holds it, decided in the
%                     UPDATE itself; else CarasLabDB:rowChanged and nothing is
%                     written (see UPDATESUBJECT). missing, NaN, NaT or []
%                     expects NULL; a time needs its zone.
%
%   A pair_code that matches no pair is CarasLabDB:breederPairNotFound.
%
%   Example:
%       db.updateBreederPair("GG", RetiredOn=datetime(2026, 12, 1));
%       db.updateBreederPair("GG", Clear="retired_on");
%
%   See also CARASLABDB, ADDBREEDERPAIR, GETBREEDERPAIRS.

    arguments
        obj (1,1) CarasLabDB
        pairCode (1,1) string
        opts.DamSubjectId (1,1) string = string(missing)
        opts.SireSubjectId (1,1) string = string(missing)
        opts.ArrivedOn (1,1) datetime = NaT
        opts.RetiredOn (1,1) datetime = NaT
        opts.Notes (1,1) string = string(missing)
        opts.Clear (1,:) string = strings(1, 0)
        opts.Expect (1,1) struct = struct()
    end

    s = struct();
    s = obj.pSet(s, "dam_subject_id", opts.DamSubjectId);
    s = obj.pSet(s, "sire_subject_id", opts.SireSubjectId);
    s = CarasLabDB.pSetDate(s, "arrived_on", opts.ArrivedOn);
    s = CarasLabDB.pSetDate(s, "retired_on", opts.RetiredOn);
    s = obj.pSet(s, "notes", opts.Notes);
    % Clear= names columns; pApplyClear admits only this fixed list, so the
    % names never reach the SQL as caller text.
    s = obj.pApplyClear(s, opts.Clear, ...
        ["dam_subject_id", "sire_subject_id", "arrived_on", "retired_on", "notes"]);

    expected = obj.pExpect(opts.Expect, struct( ...
        "pair_code", "text", "dam_subject_id", "text", "sire_subject_id", "text", ...
        "arrived_on", "date", "retired_on", "date", "notes", "text", "created_at", "time", ...
        "created_by", "uuid", "created_login", "text"));

    % A mistyped code would otherwise update zero rows and report success.
    n = obj.pUpdate(obj.pT("breeder_pair"), s, "pair_code = " + obj.sqlLiteral(pairCode), "pair_code", ...
        expected);
    if n == 0
        error("CarasLabDB:breederPairNotFound", "No breeder pair with code %s.", pairCode);
    end
end
