classdef Outbox
    % labclient.Outbox  What waits on this computer to be sent to the lab database: one file per record.
    %   Every record for the database is written here first (by the program that captures it), so
    %   nothing is lost while the server is out of reach, MATLAB closes or
    %   the computer restarts. Each program (tool) has an outbox of its own:
    %   tools/<tool>/outbox in labclient.DB.folder(), one subfolder per state.
    %   A MATLAB looks at, counts and sends only the outboxes of the tools
    %   registered in it (labclient.Sync.registerTool); put writes to the
    %   folder of the record's own tool, registered or not. The states:
    %
    %     pending   waiting to be sent (an unsealed one still waits for the
    %               SHA-256 of an output, labclient.Hasher)
    %     claimed   being sent by one MATLAB; a heartbeat file says which
    %               and when it last showed life
    %     held      waiting for a person (a file that changed after it was
    %               captured, a subject to assign, ...); the note says why
    %     failed    the database refused it; the note gives its reason
    %     done      sent (kept as a local log)
    %     discarded put aside by a person, never to be sent (kept, with who
    %               and why)
    %
    %   A bundle is <bundle_id>.json (labclient.Bundles); a note beside it,
    %   <bundle_id>.note.json, says when and why it moved. Files are written
    %   to a temporary name and renamed into place, so a crash never leaves
    %   half a file. A claim is a rename, which only one process can win.
    %
    %     status = labclient.Outbox.put(b)           % a new bundle, pending; or the newer version of an unsent one;
    %                                                % held, with the reason, when the database would refuse it
    %     claim = labclient.Outbox.take(id)          % like claim, for an unsent record in any state (put uses it)
    %     [b, state] = labclient.Outbox.read(id)
    %     labclient.Outbox.update(b)                 % rewrite a pending or claimed bundle
    %     T = labclient.Outbox.list(State="pending") % id, tool, state, type, captured_at, sealed, file, note
    %     n = labclient.Outbox.counts()              % one count per state
    %     st = labclient.Outbox.stateOf(id)          % "" when it is not here
    %     claim = labclient.Outbox.claim(id)         % [] when another process has it
    %     labclient.Outbox.heartbeat(claim)
    %     labclient.Outbox.finish(claim, "done" | "failed" | "held" | "pending", Reason=, Flags=)
    %     labclient.Outbox.move(id, state, Reason=, Flags=)  % hold, release, retry, discard
    %     n = labclient.Outbox.recoverStale(MaxAge=120)
    %
    %   A method that takes an id looks for it in the outboxes of the
    %   registered tools; Tool= (a name, registered or not) looks in that
    %   one only. list and counts take Tool= too. A file that is not a
    %   bundle of this client's format (caraslabdb-bundle/2) is left where
    %   it is, never changed, failed or deleted: counts counts it in its
    %   state (it waits for a client that reads it), list does not show it
    %   and nothing claims it.
    %
    %   Two MATLABs (of one program) may share its outbox: a claim is an
    %   atomic rename, a claim that shows no life for MaxAge seconds goes back
    %   to pending (with its note's flags), and an owner that finds its claim
    %   gone does not touch what it no longer holds (finish returns false,
    %   heartbeat writes nothing). A claim is its owner's only while its
    %   heartbeat file names it (owns).
    %
    %   See also labclient.Bundles, labclient.Sync, labclient.Hasher, labclient.DB.folder.

    properties (Constant)
        States = ["pending" "claimed" "held" "failed" "done" "discarded"]
        NotSendable = "not_sendable"   % the flag of a record held because the database would refuse it (put)
    end

    methods (Static)
        function d = root(tool)
            %root  The outbox folder of TOOL (tools/<tool>/outbox; each state's subfolder created when missing).
            labclient.Bundles.checkTool(tool);
            d = string(fullfile(labclient.DB.folder(), "tools", tool, "outbox"));
            for s = labclient.Outbox.States
                f = fullfile(d, s);
                if ~isfolder(f); mkdir(f); end
            end
        end

        function f = file(id, state, tool)
            %file  Where bundle ID of TOOL lives in STATE.
            f = string(fullfile(labclient.Outbox.root(tool), state, labclient.Outbox.checkId(id) + ".json"));
        end

        function [status, why] = put(b)
            %put  Write bundle B as pending: new, or the newer version of a record not sent yet.
            %   STATUS says what happened:
            %     "added"      B's id is new here; B waits to be sent
            %     "unchanged"  a bundle of this id with the same text is here
            %                  already (in any state): nothing was written
            %     "replaced"   a bundle of this id that was not sent yet (to
            %                  send, held or failed) is replaced by B, which
            %                  goes to pending with no flags (or is held: see
            %                  WHY); what its hash jobs
            %                  had is dropped. A toolbox that saves a session
            %                  again before the record was sent, or corrects a
            %                  weight the same day, puts the new bundle under
            %                  the same event id.
            %   Raised, for the caller to act on (it needs a new event, whose
            %   id supersedes the sent one's, not a replaced bundle):
            %     labclient:Outbox:Sent       B's id was sent already (done)
            %     labclient:Outbox:Discarded  a person discarded that id
            %     labclient:Outbox:Claimed    it is being sent this moment, by
            %                                 this or another MATLAB: try again
            %   A replacement takes the record the way a sender does (a
            %   rename into "claimed" that one process wins), so it can never
            %   be sent half old, half new, nor lose a race with a sender.
            %
            %   WHY is what the database would refuse in B, a row of
            %   sentences (labclient.Bundles.problems), empty when there is
            %   nothing. A record with something in it is kept all the same
            %   (STATUS says "added" or "replaced" as for any other), but
            %   HELD, with WHY as its reason and the flag NotSendable, and
            %   it is not sent until a person releases it in the Database
            %   window. So nothing a toolbox recorded is lost, and what is
            %   wrong shows here and now ("need you" on the lamp) instead of
            %   as a failed record once the database is reached. A corrected
            %   record put under the same id replaces it and goes to pending.
            id = labclient.Outbox.checkId(b.bundle_id);
            tool = string(b.tool);
            labclient.Bundles.checkTool(tool);
            txt = labclient.Bundles.encode(b);
            why = labclient.Bundles.problems(b);
            reason = "";
            if ~isempty(why)
                reason = "The database would refuse this record: " + strjoin(why, "; ") + ...
                    ". It is kept and not sent: correct what records it and record again, or discard it.";
            end
            [old, state] = labclient.Outbox.readText(id, tool);
            if state == ""
                if isempty(why)
                    writeJsonFile(labclient.Outbox.file(id, "pending", tool), txt, Text=true);
                else
                    writeJsonFile(labclient.Outbox.file(id, "held", tool), txt, Text=true);
                    labclient.Outbox.moveTo(tool, id, "held", "held", reason, labclient.Outbox.NotSendable);   % its note
                end
                status = "added";
                return
            end
            if old == txt; status = "unchanged"; return; end
            try
                labclient.Bundles.decode(old);
            catch
                error("labclient:Outbox:UnknownFormat", ...
                    "Record %s is in the outbox in a format this client does not read: it is left as it is.", id);
            end
            switch state
                case "done"
                    error("labclient:Outbox:Sent", ...
                        "Record %s was sent already: it cannot be replaced; record a new event that supersedes it.", id);
                case "discarded"
                    error("labclient:Outbox:Discarded", "Record %s was discarded by a person: it is not replaced.", id);
                case "claimed"
                    error("labclient:Outbox:Claimed", "Record %s is being sent now: try again in a moment.", id);
            end
            c = labclient.Outbox.take(id, Tool=tool);
            if isempty(c)
                error("labclient:Outbox:Claimed", "Record %s is being sent now: try again in a moment.", id);
            end
            try
                writeJsonFile(labclient.Outbox.file(id, "claimed", tool), txt, Text=true);
                labclient.Hasher.clearJobs(id, tool);
            catch ME
                labclient.Outbox.finish(c, "pending", Reason="its replacement could not be written: " + string(ME.message));
                rethrow(ME);
            end
            if isempty(why)
                labclient.Outbox.finish(c, "pending", Reason="replaced by a newer version of the record (it was " + ...
                    state + ")", Flags=strings(1, 0));
            else
                labclient.Outbox.finish(c, "held", Reason=reason, Flags=labclient.Outbox.NotSendable);
            end
            status = "replaced";
        end

        function [b, state] = read(id, opts)
            %read  Bundle ID and its state ([] and "" when it is not here, or not a bundle of this client's format).
            arguments
                id (1,1) string
                opts.Tool (1,1) string = ""
            end
            [txt, state] = labclient.Outbox.readText(id, opts.Tool);
            b = [];
            if state == ""; return; end
            try
                b = labclient.Bundles.decode(txt);
            catch
                state = "";
            end
        end

        function tf = update(b)
            %update  Rewrite bundle B where it is (pending, claimed or held), e.g. with a hash added.
            %   TF is false, and nothing is written, when the bundle there is
            %   no longer B's capture: a newer version replaced it (put)
            %   while a hash was being taken, and B's hashes are not its.
            id = labclient.Outbox.checkId(b.bundle_id);
            tool = string(b.tool);
            [old, state] = labclient.Outbox.readText(id, tool);
            if ~ismember(state, ["pending" "claimed" "held"])
                error("labclient:Outbox:State", "Bundle %s cannot be changed: it is %s.", id, ...
                    labclient.Outbox.stateWord(state));
            end
            tf = true;
            try
                tf = labclient.Bundles.decode(old).captured_at == string(b.captured_at);
            catch
            end
            if ~tf; return; end
            writeJsonFile(labclient.Outbox.file(id, state, tool), labclient.Bundles.encode(b), Text=true);
        end

        function T = list(opts)
            %list  The bundles in STATE (all states when "") of the registered tools (or of Tool=) as a table, oldest capture first.
            %   Columns: id, tool, state, type, captured_at, sealed, file,
            %   note (why it is held or failed, "" for none).
            arguments
                opts.State (1,1) string = ""
                opts.Tool (1,1) string = ""
            end
            states = labclient.Outbox.States;
            if opts.State ~= ""; states = opts.State; end
            id = strings(0, 1); tl = id; st = id; ty = id; at = id; fl = id; nt = id; sealed = false(0, 1);
            for tool = labclient.Outbox.toolsOf(opts.Tool)
              for s = states
                d = labclient.Outbox.bundleFiles(tool, s);
                for k = 1:numel(d)
                    f = string(fullfile(d(k).folder, d(k).name));
                    try
                        b = labclient.Bundles.decode(fileread(f));
                    catch
                        continue   % not a bundle of this format: left alone
                    end
                    id(end+1, 1) = b.bundle_id; %#ok<AGROW>
                    tl(end+1, 1) = tool; %#ok<AGROW>
                    st(end+1, 1) = s; %#ok<AGROW>
                    ty(end+1, 1) = b.type; %#ok<AGROW>
                    at(end+1, 1) = b.captured_at; %#ok<AGROW>
                    sealed(end+1, 1) = labclient.Bundles.isSealed(b); %#ok<AGROW>
                    fl(end+1, 1) = f; %#ok<AGROW>
                    n = labclient.Outbox.note(b.bundle_id, s, Tool=tool);
                    nt(end+1, 1) = n.reason; %#ok<AGROW>
                end
              end
            end
            T = table(id, tl, st, ty, at, sealed, fl, nt, ...
                'VariableNames', {'id', 'tool', 'state', 'type', 'captured_at', 'sealed', 'file', 'note'});
            T = sortrows(T, 'captured_at');
        end

        function st = stateOf(id, opts)
            %stateOf  The state bundle ID is in ("" when the outboxes of the registered tools (or Tool=) do not have it).
            arguments
                id (1,1) string
                opts.Tool (1,1) string = ""
            end
            st = "";
            try
                id = labclient.Outbox.checkId(id);
            catch
                return
            end
            [~, st] = labclient.Outbox.locate(id, opts.Tool);
        end

        function c = counts(opts)
            %counts  The number of files in each state, as a struct, over the registered tools (or Tool=).
            %   A file of a format this client does not read is counted in
            %   the state it is in: it waits for a client that reads it.
            arguments
                opts.Tool (1,1) string = ""
            end
            c = struct();
            for s = labclient.Outbox.States
                c.(s) = 0;
            end
            for tool = labclient.Outbox.toolsOf(opts.Tool)
                for s = labclient.Outbox.States
                    c.(s) = c.(s) + numel(labclient.Outbox.bundleFiles(tool, s));
                end
            end
        end

        function n = note(id, state, opts)
            %note  The note of bundle ID in STATE: state, reason, at, host ("" each when none), flags.
            %   FLAGS (a string row) are what a person decided for it, e.g.
            %   "on_behalf" (send it although another login captured it).
            arguments
                id (1,1) string
                state (1,1) string
                opts.Tool (1,1) string = ""
            end
            n = struct("state", "", "reason", "", "at", "", "host", "", "flags", strings(1, 0));
            id = labclient.Outbox.checkId(id);
            tool = labclient.Outbox.toolOf(id, state, opts.Tool);
            if tool == ""; return; end
            f = fullfile(labclient.Outbox.root(tool), state, id + ".note.json");
            if ~isfile(f); return; end
            x = readJsonFile(f, ErrorOnFail=false);
            if ~isstruct(x); return; end
            for k = ["state" "reason" "at" "host"]
                if isfield(x, k); n.(k) = string(x.(k)); end
            end
            if isfield(x, "flags") && ~isempty(x.flags)
                n.flags = reshape(string(x.flags), 1, []);
            end
        end

        function c = claim(id, opts)
            %claim  Take pending bundle ID for this MATLAB to send; [] when it is not pending (another process has it).
            arguments
                id (1,1) string
                opts.Tool (1,1) string = ""
            end
            c = labclient.Outbox.take(id, "pending", Tool=opts.Tool);
        end

        function c = take(id, from, opts)
            %take  Rename bundle ID from one of the states FROM (default: pending, held, failed) into claimed.
            %   The rename is atomic, so of several processes trying only one
            %   wins; the others get []. The winner owns the record until it
            %   ends the claim (finish) or its heartbeat goes stale
            %   (recoverStale). claim is take from pending; put takes an
            %   unsent record this way to replace it.
            arguments
                id (1,1) string
                from (1,:) string = ["pending" "held" "failed"]
                opts.Tool (1,1) string = ""
            end
            id = labclient.Outbox.checkId(id);
            c = [];
            for s = from
                tool = labclient.Outbox.toolOf(id, s, opts.Tool);
                if tool == ""; continue; end
                src = labclient.Outbox.file(id, s, tool);
                dst = labclient.Outbox.file(id, "claimed", tool);
                [ok, ~] = movefile(src, dst);
                if ~ok || ~isfile(dst); return; end
                labclient.Outbox.moveNote(tool, id, s, "claimed");
                c = struct("id", id, "tool", tool, "host", labclient.Bundles.host(), "pid", labclient.Outbox.pid(), ...
                    "claimed_at", labclient.Bundles.now());
                labclient.Outbox.writeBeat(c);   % the claim's heartbeat: what owns looks for
                return
            end
        end

        function heartbeat(claim)
            %heartbeat  Say that the claim is still being worked on (nothing is written for a claim that was taken back).
            if ~labclient.Outbox.owns(claim); return; end
            labclient.Outbox.writeBeat(claim);
        end

        function tf = owns(claim)
            %owns  True while CLAIM is the claim on its bundle: the bundle is claimed, and its heartbeat names this claim.
            %   A claim whose heartbeat file is gone is nobody's: take writes
            %   it with the claim, and recoverStale deletes a stale one
            %   before it gives the bundle back, so an owner whose claim was
            %   taken back neither finishes nor beats for it, also while
            %   another MATLAB claims the bundle anew.
            tf = false;
            if ~isfile(labclient.Outbox.file(claim.id, "claimed", claim.tool)); return; end
            hb = readJsonFile(fullfile(labclient.Outbox.root(claim.tool), "claimed", claim.id + ".claim.json"), ErrorOnFail=false);
            if ~isstruct(hb) || ~all(isfield(hb, ["claimed_at" "host" "pid"])); return; end
            try
                p = double(hb.pid);
                if isempty(p); p = NaN; end   % a pid not known is written null
                tf = string(hb.claimed_at) == string(claim.claimed_at) && ...
                    string(hb.host) == string(claim.host) && isequaln(p, double(claim.pid));
            catch
                tf = false;   % a heartbeat that cannot be read names no claim
            end
        end

        function kept = finish(claim, state, opts)
            %finish  End a claim: the bundle goes to STATE (done, failed, held or back to pending).
            %   KEPT is false when the claim was no longer there to end: its
            %   heartbeat went stale and another MATLAB took the record
            %   back (a send that took longer than recoverStale's MaxAge
            %   with no sign of life). The send is then harmless to have
            %   made twice (the database writes a record once), and nothing
            %   here is changed.
            arguments
                claim (1,1) struct
                state (1,1) string {mustBeMember(state, ["done" "failed" "held" "pending"])}
                opts.Reason (1,1) string = ""
                opts.Flags (1,:) string = string(missing)   % replace the flags (default: keep them)
            end
            kept = labclient.Outbox.owns(claim);
            if ~kept; return; end
            flags = labclient.Outbox.flagsFor(claim.tool, claim.id, "claimed", opts.Flags);
            labclient.Outbox.moveTo(claim.tool, claim.id, "claimed", state, opts.Reason, flags);
            hb = fullfile(labclient.Outbox.root(claim.tool), "claimed", claim.id + ".claim.json");
            if isfile(hb); delete(hb); end
        end

        function move(id, state, opts)
            %move  Move bundle ID (not claimed) to STATE: hold it, release it, retry a failed one.
            arguments
                id (1,1) string
                state (1,1) string {mustBeMember(state, ["pending" "held" "failed" "done" "discarded"])}
                opts.Reason (1,1) string = ""
                opts.Flags (1,:) string = string(missing)   % replace the flags (default: keep them)
                opts.Tool (1,1) string = ""
            end
            [txt, from, tool] = labclient.Outbox.readText(id, opts.Tool);
            if from ~= "" && from ~= "claimed"
                try
                    labclient.Bundles.decode(txt);
                catch
                    error("labclient:Outbox:UnknownFormat", ...
                        "Bundle %s is in a format this client does not read: it is left as it is.", id);
                end
            end
            if from == ""
                error("labclient:Outbox:Missing", "Bundle %s is not in the outbox.", id);
            elseif from == "claimed"
                error("labclient:Outbox:State", "Bundle %s is being sent; it cannot be moved now.", id);
            end
            keep = isscalar(opts.Flags) && ismissing(opts.Flags);
            if from == state && keep; return; end
            id = labclient.Outbox.checkId(id);
            labclient.Outbox.moveTo(tool, id, from, state, opts.Reason, ...
                labclient.Outbox.flagsFor(tool, id, from, opts.Flags));
        end

        function n = recoverStale(opts)
            %recoverStale  Give back claims that showed no life for MaxAge seconds (their MATLAB stopped).
            %   A claim shows life by its heartbeat (beat_at). One with no
            %   heartbeat to read -- its MATLAB stopped between the rename
            %   and writing it, or the claim is being made this moment -- is
            %   aged from when this MATLAB first saw it so (a rename keeps a
            %   file's time, so the bundle file's says nothing of the
            %   claim). The stale heartbeat is deleted before the bundle
            %   goes back to pending: from then on the old owner owns
            %   nothing (owns), and a heartbeat a new owner writes is never
            %   deleted here. The note's flags (what a person decided, e.g.
            %   on_behalf) go back with it.
            arguments
                opts.MaxAge (1,1) double {mustBePositive} = 120
                opts.Tool (1,1) string = ""
            end
            n = 0;
            nowT = datetime("now", "TimeZone", "local");
            quiet = strings(1, 0);   % the claims seen with no heartbeat, still claimed
            for tool = labclient.Outbox.toolsOf(opts.Tool)
            d = labclient.Outbox.bundleFiles(tool, "claimed");
            for k = 1:numel(d)
                id = string(erase(d(k).name, ".json"));
                try
                    labclient.Bundles.decode(fileread(fullfile(d(k).folder, d(k).name)));
                catch
                    continue   % a format this client does not read: not its claim to give back
                end
                hbFile = fullfile(d(k).folder, id + ".claim.json");
                [who, beat] = labclient.Outbox.beatOf(hbFile);
                if isnat(beat)
                    beat = labclient.Outbox.firstQuiet(id, nowT);
                    quiet(end + 1) = id; %#ok<AGROW>
                end
                if seconds(nowT - beat) <= opts.MaxAge; continue; end
                if labclient.Outbox.beatOf(hbFile) ~= who; continue; end   % claimed anew, or ended, meanwhile
                flags = labclient.Outbox.note(id, "claimed", Tool=tool).flags;
                if isfile(hbFile); delete(hbFile); end
                try
                    labclient.Outbox.moveTo(tool, id, "claimed", "pending", "claim given back: its MATLAB stopped", flags);
                    n = n + 1;
                    quiet = quiet(quiet ~= id);
                catch
                    % another MATLAB gave it back first, or its owner just ended it
                end
            end
            end
            labclient.Outbox.firstQuiet(quiet);   % forget the others
        end
    end

    methods (Static, Access = private)
        function id = checkId(id)
            id = lower(string(id));
            if isempty(regexp(char(id), '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$', 'once'))
                error("labclient:Outbox:BadId", "'%s' is not a bundle id (a uuid).", id);
            end
        end

        function t = toolsOf(tool)
            %toolsOf  TOOL as a one-element list, or when "" the tools registered in this MATLAB.
            if tool ~= ""
                labclient.Bundles.checkTool(tool);
                t = tool;
            else
                t = reshape(labclient.Sync.tools(), 1, []);
            end
        end

        function [tool, state] = locate(id, tool)
            %locate  The tool (of TOOL, or the registered ones) and the state whose outbox holds bundle ID ("" "" when none).
            state = "";
            for t = labclient.Outbox.toolsOf(tool)
                for s = labclient.Outbox.States
                    if isfile(fullfile(labclient.Outbox.root(t), s, id + ".json"))
                        tool = t;
                        state = s;
                        return
                    end
                end
            end
            tool = "";
        end

        function tool = toolOf(id, state, tool)
            %toolOf  The tool whose outbox holds bundle ID in STATE ("" when none).
            tool0 = tool;
            tool = "";
            for t = labclient.Outbox.toolsOf(tool0)
                if isfile(fullfile(labclient.Outbox.root(t), state, id + ".json"))
                    tool = t;
                    return
                end
            end
        end

        function d = bundleFiles(tool, state)
            %bundleFiles  The bundle files in TOOL's STATE folder (not the notes and heartbeats).
            d = dir(fullfile(labclient.Outbox.root(tool), state, "*.json"));
            d = d(~endsWith({d.name}, [".note.json" ".claim.json"]));
        end

        function [txt, state, tool] = readText(id, tool)
            id = labclient.Outbox.checkId(id);
            txt = "";
            [tool, state] = labclient.Outbox.locate(id, tool);
            if state ~= ""
                txt = string(fileread(fullfile(labclient.Outbox.root(tool), state, id + ".json")));
            end
        end

        function moveTo(tool, id, from, to, reason, flags)
            if nargin < 6; flags = strings(1, 0); end
            old = fullfile(labclient.Outbox.root(tool), from, id + ".note.json");
            if from ~= to
                src = labclient.Outbox.file(id, from, tool);
                dst = labclient.Outbox.file(id, to, tool);
                [ok, msg] = movefile(src, dst);
                if ~ok
                    error("labclient:Outbox:Move", "Bundle %s could not be moved from %s to %s: %s", id, from, to, msg);
                end
            end
            if isfile(old); delete(old); end
            n = struct("state", to, "reason", reason, "at", labclient.Bundles.now(), "host", labclient.Bundles.host(), ...
                "flags", {cellstr(flags)});
            writeJsonFile(fullfile(labclient.Outbox.root(tool), to, id + ".note.json"), n);
        end

        function f = flagsFor(tool, id, state, given)
            %flagsFor  GIVEN, or the flags of the note bundle ID of TOOL has in STATE when GIVEN is missing.
            if isscalar(given) && ismissing(given)
                n = labclient.Outbox.note(id, state, Tool=tool);
                f = n.flags;
            else
                f = given;
            end
        end

        function writeBeat(claim)
            %writeBeat  Write CLAIM's heartbeat file, beat_at now.
            hb = claim;
            hb.beat_at = labclient.Bundles.now();
            writeJsonFile(fullfile(labclient.Outbox.root(claim.tool), "claimed", claim.id + ".claim.json"), hb);
        end

        function [who, beat] = beatOf(hbFile)
            %beatOf  The claim heartbeat file HBFILE names (its claimed_at; "" when none) and its last beat (NaT when none).
            who = "";
            beat = NaT("TimeZone", "local");
            hb = readJsonFile(hbFile, ErrorOnFail=false);
            if ~isstruct(hb); return; end
            try
                if isfield(hb, "claimed_at") && ~isempty(hb.claimed_at); who = string(hb.claimed_at); end
                if isfield(hb, "beat_at") && ~isempty(hb.beat_at)
                    beat = datetime(string(hb.beat_at), "InputFormat", labclient.Bundles.TimeFormat, ...
                        "TimeZone", "local");
                end
            catch
            end
        end

        function t = firstQuiet(id, nowT)
            %firstQuiet  When this MATLAB first saw claim ID with no heartbeat (NOWT, the first time it is asked).
            %   firstQuiet(IDS), with one argument, forgets every claim but IDS.
            persistent seen
            if isempty(seen); seen = containers.Map('KeyType', 'char', 'ValueType', 'any'); end
            t = NaT("TimeZone", "local");
            if nargin < 2
                for key = reshape(string(keys(seen)), 1, [])
                    if ~any(string(id) == key); remove(seen, char(key)); end
                end
                return
            end
            if ~isKey(seen, char(id)); seen(char(id)) = nowT; end
            t = seen(char(id));
        end

        function moveNote(tool, id, from, to)
            src = fullfile(labclient.Outbox.root(tool), from, id + ".note.json");
            if isfile(src)
                movefile(src, fullfile(labclient.Outbox.root(tool), to, id + ".note.json"));
            end
        end

        function p = pid()
            try
                p = double(feature('getpid'));
            catch
                p = NaN;
            end
        end

        function w = stateWord(state)
            if state == ""; w = "not in the outbox"; else; w = state; end
        end
    end
end
