function updateProtocol(obj, code, opts)
%UPDATEPROTOCOL In-place update of an IACUC protocol (lab.protocol).
%
%   updateProtocol(db, code, Name=Value) changes the protocol whose code is
%   CODE: its title, description and approval dates (a renewal is a new
%   ExpiresOn). Protocols are records the lab keeps up to date, so a change
%   is an ordinary UPDATE; the database records the previous row, the new
%   row and the login that changed it in lab.row_history.
%
%   Only the arguments you supply are changed; omitted ones are left
%   untouched (use Clear= to set a column to NULL). The code and who created
%   the protocol are never changed here. The approved numbers per species
%   are SETPROTOCOLSPECIESLIMIT.
%
%   Name=Value:
%       Title       - the protocol's title
%       Description - free text
%       ApprovedOn  - datetime (date part is stored)
%       ExpiresOn   - the last day of the approval; the protocol is in
%                     force through it (lab.fn_protocol_expired)
%       Clear       - columns to set to NULL, any of "title",
%                     "description", "approved_on", "expires_on". A column
%                     cannot be both cleared and set (CarasLabDB:clearAndSet).
%       Expect      - a struct, column = the value you loaded for it: the row
%                     is written only if each still holds it, decided in the
%                     UPDATE itself; else CarasLabDB:rowChanged and nothing is
%                     written (see UPDATESUBJECT). missing, NaN, NaT or []
%                     expects NULL; a time needs its zone.
%
%   A code that matches no protocol is CarasLabDB:protocolNotFound.
%
%   Example:
%       db.updateProtocol("R-JUN-25-40", ExpiresOn=datetime(2029, 6, 1));
%
%   See also CARASLABDB, ADDPROTOCOL, SETPROTOCOLSPECIESLIMIT, GETPROTOCOLS.

    arguments
        obj (1,1) CarasLabDB
        code (1,1) string
        opts.Title (1,1) string = string(missing)
        opts.Description (1,1) string = string(missing)
        opts.ApprovedOn (1,1) datetime = NaT
        opts.ExpiresOn (1,1) datetime = NaT
        opts.Clear (1,:) string = strings(1, 0)
        opts.Expect (1,1) struct = struct()
    end

    s = struct();
    s = obj.pSet(s, "title", opts.Title);
    s = obj.pSet(s, "description", opts.Description);
    s = CarasLabDB.pSetDate(s, "approved_on", opts.ApprovedOn);
    s = CarasLabDB.pSetDate(s, "expires_on", opts.ExpiresOn);
    s = obj.pApplyClear(s, opts.Clear, ["title", "description", "approved_on", "expires_on"]);

    expected = obj.pExpect(opts.Expect, struct( ...
        "code", "text", "title", "text", "description", "text", "approved_on", "date", ...
        "expires_on", "date", "created_at", "time", "created_by", "uuid", ...
        "created_login", "text"));

    n = obj.pUpdate(obj.pT("protocol"), s, "code = " + obj.sqlLiteral(code), "code", expected);
    if n == 0
        error("CarasLabDB:protocolNotFound", "No protocol with code %s.", code);
    end
end
