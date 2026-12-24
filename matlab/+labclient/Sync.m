classdef Sync
    % labclient.Sync  Send what waits in the outbox to the lab database, one record at a time, never in the way.
    %   The apps start one timer per MATLAB (start): every few seconds it
    %   finishes the hashes still needed (labclient.Hasher), gives back the claims
    %   of a MATLAB that stopped, and, when the database answers within 2 s,
    %   sends one record (labclient.Outbox, oldest first, a record after those it
    %   names in "after"). A record that was tried and has to wait steps
    %   aside: those not tried yet go first, and a tick that only found one
    %   still waiting goes on to the next (WaitingPerTick at most). It opens
    %   no window: what needs a person shows on the lamp, and is seen to in
    %   the Database window. While a toolbox has a run going that must not be
    %   disturbed (suspend), it waits. flush sends as many as a time budget
    %   allows: a script calls it, and so can a toolbox at the end of a run.
    %
    %   Sending a record (sendBundle):
    %     - the dataset's session is found by the id its session file holds,
    %       or created: in the folder's storage root, for the subject the
    %       session file names (labclient.SubjectAssignDialog) or else the one the
    %       folder's name gives. A subject that is not in the database holds
    %       the record until a person creates it or assigns the session to
    %       another (the folder is never renamed);
    %     - the person who did the work is named: the record's performer,
    %       found by id or email; else, for a record captured under this
    %       computer's login, the person the connection is. A record captured
    %       under another login is held until a person chooses "Send as me"
    %       in the Database window (the database stamps the real login);
    %     - every input whose file the database has is an edge; one it does
    %       not have yet is sent later as an "edges" record (added to the
    %       event's version in force; found by its place and bytes when its
    %       id is none the database has; held after WaitLimit days); one this
    %       computer cannot name is listed in attributes.unresolved_inputs,
    %       never guessed from its path;
    %     - CarasLabDB.recordEvent writes it once, in one transaction: sent
    %       again, it is "existing".
    %   A connection that breaks or times out puts the record back to wait
    %   (labclient.DB.lost); a transaction the database could not finish for
    %   now (a deadlock, a serialization failure, a statement cancelled) puts
    %   it back to wait behind the others ("waiting"), so it holds none of them
    %   up; the same id with other content is held (a conflict);
    %   anything else the database refuses fails, with its reason, whatever
    %   words that reason echoes from a value ("connection", "timeout").
    %   Nothing is renamed, dropped or merged.
    %
    %     labclient.Sync.start()               % the timer (once per MATLAB)
    %     r = labclient.Sync.useManual()       % tests: no timer until R is cleared
    %     r = labclient.Sync.suspend()         % no sending until R is cleared
    %     res = labclient.Sync.flush(Budget=10)
    %     res = labclient.Sync.sendNext(backend)
    %     T = labclient.Sync.subjectHolds()    % the records waiting for a subject
    %     labclient.Sync.release(folderId, subjectId, datasets)
    %     tf = labclient.Sync.enabled()        % the settings say Enabled and CarasLabDB can be used
    %     labclient.Sync.registerTool(name, hooks)   % see "Tools and their hooks"
    %
    %   Sending a "files" record (labclient.Bundles.files) registers copies of
    %   files an event produced, once each, after the event (an event
    %   corrected since: its version in force; a retracted one holds the
    %   record); an item that
    %   names the artifact it Replaces (new bytes at the same path of a file
    %   of an event already sent) records that file as replaced by it -- or,
    %   when that file was replaced before, the version at the path now
    %   (replaceFile; safe when the records arrive out of order).
    %   A "husbandry" event goes as any other (Detail measure, weight_g,
    %   water_ml, health_status; a column not measured is not sent).
    %   A record whose raw files are byte for byte files of an event of its
    %   own type (recording, behavior) already in the database is recorded as a copy of that
    %   event's files, whichever program sent it first (a file with no bytes
    %   in it says nothing of that): all its files become
    %   files of that event, and its inputs that event's inputs. It is held
    %   when that event is not in force (retracted, or corrected while its
    %   files stayed with it), or is another subject's than the one the
    %   record names or its dataset gives, or says something else: another
    %   time, or another value of a Detail column both give (disagreements).
    %   A person decides about such a record (flag CopyDiffers; "File as copy"
    %   in the Database window).
    %
    %   Tools and their hooks. Every record names its tool (the name of the
    %   program that recorded it: labclient.Bundles.event(Tool=...)), and
    %   each tool has an outbox of its own (labclient.Outbox). A program
    %   registers its tool once per MATLAB:
    %
    %     labclient.Sync.registerTool("my_program")
    %
    %   A MATLAB looks at, counts and sends only the records of the tools
    %   registered in it; the records of any other tool are not touched or
    %   counted. Hooks are needed only by a program whose records name a
    %   dataset FOLDER (the folder of one recording, say): three things only
    %   that program knows -- reading the dataset's session file, noting a
    %   copy of another session in it, and noting the subject a person
    %   assigned:
    %
    %     labclient.Sync.registerTool("my_program", struct( ...
    %         "readSession",   @(folder, name) ..., ...   % struct: session_id, subject_id, recording_event_id
    %         "copyOfSession", @(folder, name, sessionId, kind, eventId) ..., ...
    %         "assignSubject", @(folder, name, subjectId) ...))
    %
    %   A dataset record of a tool that registered without all three hooks
    %   waits untouched. A record of no dataset folder needs none.
    %
    %   Two MATLABs running one program share its outbox. The claim is a
    %   rename that one process wins; a claim keeps a heartbeat (kept fresh
    %   while the record is worked on) and is given back when its MATLAB
    %   stopped; sending a record twice writes it once. A record of a format
    %   this client does not read is left where it is, counted as waiting.
    %
    %   A record with no dataset can name its subject directly
    %   (labclient.Bundles.event, SubjectId=): it is sent for that subject
    %   with no session. A subject the database does not have holds it, as
    %   it holds a dataset's records (subjectHolds, release).
    %
    %   See also labclient.Outbox, labclient.DB, labclient.SubjectAssignDialog, labclient.Panel.

    properties (Constant)
        Period = 15          % seconds between ticks
        TickWait = 2         % seconds a tick waits for the server at most
        WaitingPerTick = 3   % records a tick tries at most when each is found to be still waiting
        WaitLimit = 14       % days an edges record waits for its files before it is held for a person
        EdgesRetry = 600     % seconds a record that is "waiting" (an edges record waiting for its files, one whose transaction failed for now) steps aside (unless a record was sent since)
        ReplaceHops = 100    % versions of one file followed from the one a replacement names to the one at the path now
        EmptySha256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"   % of a file with no bytes in it
        NeedsSubject = "needs_subject"
        NeedsLogin = "needs_login"       % captured under another login: a person must say "send as me"
        OnBehalf = "on_behalf"
        CopyDiffers = "copy_differs"     % held: a copy of an event that says something else (disagreements)
        FileAsCopy = "file_as_copy"      % a person's word: file it as a copy all the same
        Transient = ["CarasLabDB:transactionInterrupted" "CarasLabDB:connectionFailed"]
    end

    methods (Static)
        function start(opts)
            %start  The drain timer of this MATLAB (started once).
            %   IfEnabled=true starts it only when the database is turned on
            %   here (the apps; the Database window starts it when it is).
            %   PARENT, the window of the app that starts it, may be given;
            %   nothing is ever shown over it.
            arguments
                opts.Parent = []
                opts.IfEnabled (1,1) logical = false
            end
            if opts.IfEnabled && ~labclient.Sync.enabled(); return; end
            st = labclient.Sync.state();
            if st.Manual; return; end   % useManual: the tests send by hand
            if ~isempty(st.Timer) && isvalid(st.Timer); return; end
            t = timer("Name", "labclient.Sync", "Period", labclient.Sync.Period, "StartDelay", 5, ...
                "ExecutionMode", "fixedSpacing", "BusyMode", "drop", ...
                "TimerFcn", @(~, ~) labclient.Sync.tick());
            st.Timer = t;
            labclient.Sync.state(st);
            start(t);
        end

        function stop()
            %stop  Stop the drain timer.
            st = labclient.Sync.state();
            if ~isempty(st.Timer) && isvalid(st.Timer)
                stop(st.Timer);
                delete(st.Timer);
            end
            st.Timer = [];
            labclient.Sync.state(st);
        end

        function tf = enabled(s)
            %enabled  True when records are to be kept and sent for the lab database on this computer.
            %   The settings say Enabled and the CarasLabDB class can be
            %   used (not asked while a test backend stands in for it).
            if nargin < 1; s = labclient.Settings.load(); end
            tf = s.Enabled && (labclient.DB.hasFactory() || labclient.CarasBackend.hasClass());
        end

        function registerTool(name, hooks)
            %registerTool  Make tool NAME (a program) known to this MATLAB: its outbox is looked at, counted and sent from here.
            %   NAME matches ^[a-z][a-z0-9_]*$ (labclient:Bundles:BadTool
            %   otherwise); it is the Tool= of the records the program makes.
            %   HOOKS, which may be left out, is a struct of function
            %   handles for a program whose records name a dataset folder:
            %   readSession(folder, name) returning a struct with
            %   session_id, subject_id and recording_event_id (strings, ""
            %   for none); copyOfSession(folder, name, sessionId, kind,
            %   eventId) and assignSubject(folder, name, subjectId). A member
            %   given must be a function handle. Registering again replaces
            %   the registration.
            arguments
                name (1,1) string
                hooks (1,1) struct = struct()
            end
            labclient.Bundles.checkTool(name);
            known = ["readSession" "copyOfSession" "assignSubject"];
            kept = struct();
            for f = reshape(string(fieldnames(hooks)), 1, [])
                if ~any(f == known)
                    error("labclient:Sync:BadHooks", "%s is not a hook of tool %s (they are %s).", f, name, strjoin(known, ", "));
                end
                if ~isa(hooks.(f), "function_handle")
                    error("labclient:Sync:BadHooks", "The hook %s of tool %s must be a function handle.", f, name);
                end
                kept.(f) = hooks.(f);
            end
            R = labclient.Sync.registry();
            R.(name) = struct("name", name, "hooks", kept);
            labclient.Sync.registry(R);
        end

        function unregisterTool(name)
            %unregisterTool  Forget tool NAME in this MATLAB: its outbox is no longer looked at.
            arguments
                name (1,1) string
            end
            R = labclient.Sync.registry();
            if isfield(R, name)
                R = rmfield(R, name);
                labclient.Sync.registry(R);
            end
        end

        function tf = hasTool(name)
            %hasTool  True when tool NAME is registered in this MATLAB.
            name = string(name);
            tf = isscalar(name) && ~ismissing(name) && isfield(labclient.Sync.registry(), name);
        end

        function tf = hasHooks(name)
            %hasHooks  True when tool NAME is registered here with all three hooks (a dataset folder's records need them).
            tf = false;
            R = labclient.Sync.registry();
            name = string(name);
            if ~isscalar(name) || ~isfield(R, name); return; end
            tf = all(isfield(R.(name).hooks, ["readSession" "copyOfSession" "assignSubject"]));
        end

        function names = tools()
            %tools  The tools registered in this MATLAB.
            R = labclient.Sync.registry();
            names = strings(1, 0);
            for f = reshape(string(fieldnames(R)), 1, [])
                names(end + 1) = string(R.(f).name); %#ok<AGROW>
            end
        end

        function h = hooks(name)
            %hooks  The hooks of tool NAME (labclient:Sync:NoTool when it is not registered here or lacks one).
            name = string(name);
            R = labclient.Sync.registry();
            if ~isscalar(name) || ~isfield(R, name) || ~labclient.Sync.hasHooks(name)
                error("labclient:Sync:NoTool", ...
                    "The tool %s is not registered in this MATLAB with the hooks its datasets' records need: they wait for it.", name);
            end
            h = R.(name).hooks;
        end

        function r = useManual()
            %useManual  No timer until R is cleared (tests: they call tick, flush and sendNext themselves).
            %   Clearing R puts things back as they were: a timer that ran
            %   runs again. Runs that suspended sending
            %   still do. So a program can test itself while it is in use.
            st = labclient.Sync.state();
            before = struct("Manual", st.Manual, ...
                "LastSent", st.LastSent, "Running", ~isempty(st.Timer) && isvalid(st.Timer));
            labclient.Sync.stop();
            st = labclient.Sync.state();
            st.Manual = true;
            st.LastSent = NaT("TimeZone", "local");
            labclient.Sync.state(st);
            r = onCleanup(@() labclient.Sync.endManual(before));
        end

        function r = suspend()
            %suspend  No sending until R is cleared (a run that must not be disturbed is going).
            st = labclient.Sync.state();
            st.Suspended = st.Suspended + 1;
            labclient.Sync.state(st);
            r = onCleanup(@() labclient.Sync.resume());
        end

        function tf = suspended()
            st = labclient.Sync.state();
            tf = st.Suspended > 0;
        end

        function tick()
            %tick  One pass of the timer: hashes, stale claims, and one record sent when the server answers.
            %   A record that is found to be still waiting is not that one:
            %   the next is tried, WaitingPerTick of them at most and for no
            %   longer than TickWait seconds, so a tick stays short. It
            %   never opens a window.
            try
                if ~labclient.Sync.enabled() || labclient.Sync.suspended(); return; end
                labclient.Outbox.recoverStale();
                sealed = labclient.Hasher.work(Budget=1);
                [ids, tools] = labclient.Sync.nextIds();
                if isempty(ids)
                    if sealed > 0; labclient.DB.outboxChanged(); end
                    return
                end
                b = labclient.DB.connect(MaxWait=labclient.Sync.TickWait);
                if isempty(b); return; end
                t0 = tic;
                for k = 1:labclient.Sync.WaitingPerTick
                    [r, ids, tools] = labclient.Sync.sendNext(b, ids, tools);
                    if r.outcome ~= "waiting" || toc(t0) > labclient.Sync.TickWait; break; end
                end
            catch ME
                st = labclient.Sync.state();
                if ~st.Warned
                    warning("labclient:Sync:Tick", "Sending to the lab database stopped for now: %s", ME.message);
                    st.Warned = true;
                    labclient.Sync.state(st);
                end
            end
        end

        function res = flush(opts)
            %flush  Send what can be sent within Budget seconds; RES counts sent, pending, held, failed and unreadable (damaged files).
            %   RES.message says why nothing, or no more, was sent.
            arguments
                opts.Budget (1,1) double {mustBeNonnegative} = 10
            end
            res = struct("sent", 0, "pending", 0, "held", 0, "failed", 0, "unreadable", 0, "message", "");
            if ~labclient.Sync.enabled()
                res.message = "The lab database is turned off on this computer.";
                return
            end
            t0 = tic;
            try
                labclient.Outbox.recoverStale();
                labclient.Hasher.work(Budget=max(0, opts.Budget / 2));
                if ~isempty(labclient.Sync.nextIds())
                    b = labclient.DB.connect(MaxWait=max(2, min(5, opts.Budget)));
                    if isempty(b)
                        res.message = labclient.DB.status().Message;
                    else
                        while toc(t0) < opts.Budget
                            r = labclient.Sync.sendNext(b);
                            if r.outcome == "none"; break; end
                            if r.outcome == "done"; res.sent = res.sent + 1; end
                            if r.outcome == "pending"; break; end   % the server stopped answering
                        end   % ("waiting": an edges record whose files are not there yet, or a record whose
                              % transaction failed for now, steps aside)
                    end
                end
            catch ME
                % the outbox itself could not be written (a full disk): the records are as they were
                if string(ME.identifier) ~= "labclient:writeJsonFile:CannotWrite"; rethrow(ME); end
                res.message = "Sending stopped: " + string(ME.message);
            end
            c = labclient.Outbox.counts();
            res.pending = c.pending + c.claimed;
            res.held = c.held;
            res.failed = c.failed;
            res.unreadable = c.unreadable;
            labclient.DB.outboxChanged();
        end

        function [r, ids, tools] = sendNext(b, ids, tools)
            %sendNext  Claim and send the next record that may go; R.outcome "none" when nothing may.
            %   With IDS and TOOLS, what is left of the records a tick found
            %   (as this gives them back), the next is taken from those and
            %   the outbox is not listed again.
            r = struct("id", "", "outcome", "none", "reason", "");
            if nargin < 3; [ids, tools] = labclient.Sync.nextIds(); end
            while ~isempty(ids)
                claim = labclient.Outbox.claim(ids(1), Tool=tools(1));
                ids(1) = [];
                tools(1) = [];
                if isempty(claim); continue; end   % another MATLAB took it
                r = labclient.Sync.sendClaimed(b, claim);
                labclient.DB.outboxChanged();
                return
            end
        end

        function T = subjectHolds()
            %subjectHolds  The records held for a subject (of the registered tools): folder_id, name, folder, bundle_id, tool (a row each).
            %   A dataset's record: folder_id is the subject its folder's
            %   name gives, name and folder the dataset's. A
            %   record of no dataset that names its subject
            %   (labclient.Bundles.event, SubjectId=): folder_id is that
            %   subject id, folder "", name says what the record is
            %   ("husbandry 2026-11-17"). tool is the record's tool.
            T = table(strings(0, 1), strings(0, 1), strings(0, 1), strings(0, 1), strings(0, 1), ...
                'VariableNames', {'folder_id', 'name', 'folder', 'bundle_id', 'tool'});
            H = labclient.Outbox.list(State="held");
            for k = 1:height(H)
                n = labclient.Outbox.note(H.id(k), "held", Tool=H.tool(k));
                if ~any(n.flags == labclient.Sync.NeedsSubject); continue; end
                b = labclient.Outbox.read(H.id(k), Tool=H.tool(k));
                if isempty(b) || b.type ~= "event"; continue; end
                d = b.record.dataset;
                if string(d.folder) ~= ""
                    row = table(string(d.subject_folder_id), string(d.name), string(d.folder), b.bundle_id, ...
                        labclient.Bundles.toolOf(b), 'VariableNames', T.Properties.VariableNames);
                else
                    nm = string(b.record.event.event_type) + " " + extractBefore(string(b.record.event.occurred_at) + "          ", 11);
                    row = table(string(b.record.subject_id), strtrim(nm), "", b.bundle_id, labclient.Bundles.toolOf(b), ...
                        'VariableNames', T.Properties.VariableNames);
                end
                T = [T; row]; %#ok<AGROW>
            end
        end

        function [t, c] = datasetText(P)
            %datasetText  Where a dataset's records stand: "4 sent, 1 to send, 1 needs you".
            %   P is what a toolbox keeps of the records it captured for one
            %   dataset: a scalar struct with one member per record, each a
            %   struct with the record's event_id (a member without one is
            %   skipped). C counts sent, waiting, need (held or failed),
            %   discarded and elsewhere (no record in this computer's outbox:
            %   captured while the database was off, or on another computer).
            %   "" when no record has an event id.
            c = struct("sent", 0, "waiting", 0, "need", 0, "discarded", 0, "elsewhere", 0);
            t = "";
            if ~isstruct(P) || ~isscalar(P); return; end
            any_ = false;
            for k = string(fieldnames(P)).'
                r = P.(k);
                if ~isstruct(r) || ~isscalar(r) || ~isfield(r, "event_id"); continue; end
                any_ = true;
                switch labclient.Outbox.stateOf(string(r.event_id))
                    case "done";                  c.sent = c.sent + 1;
                    case {"pending", "claimed"};  c.waiting = c.waiting + 1;
                    case {"held", "failed"};      c.need = c.need + 1;
                    case "discarded";             c.discarded = c.discarded + 1;
                    otherwise;                    c.elsewhere = c.elsewhere + 1;
                end
            end
            if ~any_; return; end
            parts = strings(1, 0);
            if c.sent > 0; parts(end + 1) = c.sent + " sent"; end
            if c.waiting > 0; parts(end + 1) = c.waiting + " to send"; end
            if c.need > 0; parts(end + 1) = c.need + labclient.Sync.plural(c.need, " needs you", " need you"); end
            if c.discarded > 0; parts(end + 1) = c.discarded + " discarded"; end
            if c.elsewhere > 0; parts(end + 1) = c.elsewhere + " not recorded here"; end
            t = strjoin(parts, ", ");
        end

        function release(folderId, subjectId, datasets)
            %release  Assign subject SUBJECTID to the held records of DATASETS (a subjectHolds table) and send them again.
            %   FOLDERID is the subject id the records name (a dataset's
            %   folder name gives it; a record of no dataset states it). The
            %   records held for it that are among DATASETS go back to wait:
            %     - a dataset's record (folder ~= ""): SUBJECTID is noted in
            %       its session file through its tool's assignSubject hook
            %       (labclient:Sync:NoTool when this MATLAB does not run that
            %       tool with its hooks); the folder is not renamed;
            %     - a record of no dataset (folder == "", matched by its
            %       bundle_id): its subject id is rewritten to SUBJECTID
            %       (the old one is kept in the event's attributes as
            %       subject_assigned_from) and the record sealed again.
            %   DATASETS needs the columns name, folder and tool, and bundle_id
            %   for a record of no dataset (as subjectHolds gives them).
            subjectId = string(subjectId);
            folderId = string(folderId);
            vars = string(datasets.Properties.VariableNames);
            hasBundle = ismember("bundle_id", vars);
            for k = 1:height(datasets)
                if string(datasets.folder(k)) == ""; continue; end
                h = labclient.Sync.hooks(string(datasets.tool(k)));
                h.assignSubject(datasets.folder(k), datasets.name(k), subjectId);
            end
            T = labclient.Sync.subjectHolds();
            T = T(T.folder_id == folderId, :);
            isDs = T.folder ~= "";
            keep = isDs & ismember(labclient.pathKey(T.folder), ...
                labclient.pathKey(string(datasets.folder(string(datasets.folder) ~= ""))));
            if hasBundle
                keep = keep | (~isDs & ismember(T.bundle_id, string(datasets.bundle_id)));
            end
            for id = reshape(T.bundle_id(keep & ~isDs), 1, [])
                labclient.Sync.retarget(id, subjectId);
            end
            for id = reshape(T.bundle_id(keep), 1, [])
                labclient.Outbox.move(id, "pending", Reason="subject " + subjectId + " assigned");
            end
            labclient.DB.outboxChanged();
        end

        function r = sendClaimed(be, claim)
            %sendClaimed  Send the claimed record CLAIM through backend BE and end the claim.
            r = struct("id", claim.id, "outcome", "", "reason", "");
            note = labclient.Outbox.note(claim.id, "claimed", Tool=claim.tool);
            % What a person decided (send as me) stays; what the last try
            % found missing is found again by the next.
            keep = reshape(setdiff(note.flags, [labclient.Sync.NeedsSubject, labclient.Sync.NeedsLogin, ...
                labclient.Sync.CopyDiffers, labclient.Outbox.NotSendable], "stable"), 1, []);
            flags = strings(1, 0);
            st = labclient.Sync.state();
            st.Claim = claim;
            labclient.Sync.state(st);
            clearClaim = onCleanup(@() labclient.Sync.endClaim());
            try
                b = labclient.Outbox.read(claim.id, Tool=claim.tool);
                if b.type == "edges"
                    [state, reason] = labclient.Sync.sendEdges(be, b, note.waiting_since);
                elseif b.type == "files"
                    [state, reason] = labclient.Sync.sendFiles(be, b);
                else
                    [state, reason, flags] = labclient.Sync.sendEvent(be, b, note);
                end
            catch ME
                if any(string(ME.identifier) == ["labclient:Sync:NoTool" "labclient:Sync:Corrected"])
                    state = "pending";
                    reason = "waiting: " + string(ME.message);
                else
                    [state, reason] = labclient.Sync.classify(ME);
                    if state == "pending" && labclient.Sync.stepsAside(ME)
                        % the database answered, and this record's transaction is to run
                        % again: it steps aside as a record waiting for its files does. Those not
                        % tried yet go before it (nextIds) and a tick goes on past it (tick), so
                        % however many wait, none of them holds up the records behind it
                        reason = "waiting: " + reason;
                    elseif state == "pending"
                        labclient.DB.lost(ME.message);   % out of reach: nothing else is tried, nothing reordered
                    end
                end
            end
            clear clearClaim
            r.outcome = state;
            since = "";
            if state == "pending" && startsWith(reason, "waiting")
                r.outcome = "waiting";
                since = note.waiting_since;   % the first time it was found so
                if since == ""; since = labclient.Bundles.now(); end
            end
            labclient.Outbox.finish(claim, state, Reason=reason, WaitingSince=since, ...
                Flags=reshape(unique([keep, reshape(string(flags), 1, [])], "stable"), 1, []));
            if state == "done"
                st = labclient.Sync.state();
                st.LastSent = datetime("now", "TimeZone", "local");
                labclient.Sync.state(st);
            end
            r.reason = reason;
        end
    end

    methods (Static, Access = private)
        function R = registry(new)
            %registry  The tools registered in this MATLAB (a struct keyed by valid tool names).
            persistent r
            if isempty(r); r = struct(); end
            if nargin > 0; r = new; end
            R = r;
        end

        function endClaim()
            st = labclient.Sync.state();
            st.Claim = [];
            labclient.Sync.state(st);
        end

        function retarget(id, subjectId)
            %retarget  Rewrite held record ID of no dataset to name subject SUBJECTID, and seal it again.
            [b, st] = labclient.Outbox.read(id);
            if isempty(b) || st ~= "held" || b.type ~= "event"; return; end
            old = string(b.record.subject_id);
            attr = string(b.record.event.attributes_json);
            if ~contains(attr, '"subject_assigned_from"') && old ~= ""
                attr = labclient.Sync.addMember(attr, "subject_assigned_from", string(jsonencode(char(old))));
            end
            b.record.event.attributes_json = attr;
            b.record.subject_id = string(subjectId);
            b.digest = "";
            b = labclient.Bundles.seal(b);
            labclient.Outbox.update(b);
        end

        function beat()
            %beat  Say that the record being sent is still worked on (so no other MATLAB takes its claim back).
            st = labclient.Sync.state();
            if ~isempty(st.Claim)
                try
                    labclient.Outbox.heartbeat(st.Claim);
                catch
                end
            end
        end

        function st = state(new)
            persistent s
            if isempty(s)
                s = struct("Timer", [], "Suspended", 0, "Warned", false, "Manual", false, ...
                    "LastSent", NaT("TimeZone", "local"), "Claim", []);
            end
            if nargin > 0; s = new; end
            st = s;
        end

        function endManual(before)
            %endManual  Back to what BEFORE (useManual) says.
            st = labclient.Sync.state();
            st.Manual = before.Manual;
            st.LastSent = before.LastSent;
            labclient.Sync.state(st);
            if before.Running; labclient.Sync.start(); end
        end

        function t = plural(n, one, many)
            if n == 1; t = one; else; t = many; end
        end

        function resume()
            st = labclient.Sync.state();
            st.Suspended = max(0, st.Suspended - 1);
            labclient.Sync.state(st);
        end

        function [ids, tools] = nextIds()
            %nextIds  The sealed pending records of the registered tools that may go now, in the order to send them (and their tools).
            %   First those not tried yet, oldest first; then the "waiting"
            %   ones whose turn has come again (once another record was sent
            %   since they were tried, or after EdgesRetry), the one tried
            %   longest ago first, so each of them gets its turn. A record
            %   comes after those it names in "after" while they are unsent.
            %   Only the pending records are read: the outbox keeps every
            %   record ever sent, and this runs at every tick.
            T = labclient.Outbox.list(State="pending");
            T = T(T.sealed, :);
            ids = strings(1, 0);
            tools = strings(1, 0);
            if isempty(T); return; end
            again = false(1, 0);                       % per id: a "waiting" one, and when it was tried
            tried = NaT(1, 0, "TimeZone", "local");
            st = labclient.Sync.state();
            nowT = datetime("now", "TimeZone", "local");
            for k = 1:height(T)
                b = labclient.Outbox.read(T.id(k), Tool=T.tool(k));
                if isempty(b); continue; end
                % A record about a dataset folder this MATLAB cannot fully
                % send (its tool has no hooks here) waits, neither claimed
                % nor failed.
                if b.type == "event" && string(b.record.dataset.folder) ~= "" ...
                        && ~labclient.Sync.hasHooks(labclient.Bundles.toolOf(b))
                    continue
                end
                if labclient.Sync.mustFollow(b); continue; end   % after a record still to be sent
                at = NaT("TimeZone", "local");
                isAgain = startsWith(T.note(k), "waiting");
                if isAgain
                    % its files were not there (edges, files), a folder's
                    % raw files are still being hashed (an event), or its
                    % transaction failed for now (a deadlock, stepsAside), or its
                    % event was corrected as it was sent (addFile): tried
                    % again once something was sent since, or after EdgesRetry
                    n = labclient.Outbox.note(T.id(k), "pending", Tool=T.tool(k));
                    try
                        at = datetime(n.at, "InputFormat", labclient.Bundles.TimeFormat, "TimeZone", "local");
                    catch
                    end
                    sentSince = ~isnat(st.LastSent) && ~isnat(at) && st.LastSent > at;
                    if ~sentSince && ~isnat(at) && seconds(nowT - at) < labclient.Sync.EdgesRetry; continue; end
                end
                ids(end + 1) = T.id(k); %#ok<AGROW>
                tools(end + 1) = T.tool(k); %#ok<AGROW>
                again(end + 1) = isAgain; %#ok<AGROW>
                tried(end + 1) = at; %#ok<AGROW>
            end
            first = find(~again);
            later = find(again);
            if ~isempty(later)
                [~, o] = sort(tried(later), "MissingPlacement", "first");
                later = later(o);
            end
            ids = ids([first, later]);
            tools = tools([first, later]);
        end

        function tf = mustFollow(b)
            %mustFollow  True while a record B names in "after" is here and unsent (looked for by its id, nothing read).
            tf = false;
            for id = b.after
                if any(labclient.Outbox.stateOf(id) == labclient.Outbox.Unsent)
                    tf = true;
                    return
                end
            end
        end

        function [state, reason, flags] = sendEvent(be, b, note)
            %sendEvent  Send event record B; STATE done / held / failed / pending, FLAGS for a held one.
            flags = strings(1, 0);
            s = labclient.Settings.load();
            ev = b.record.event;
            by = b.captured_by.db_username;
            if by ~= "" && by ~= s.Username && ~any(note.flags == labclient.Sync.OnBehalf)
                state = "held";
                reason = "Captured under the login " + by + ", not " + s.Username + ...
                    ": send it as yourself from the Database window, or from " + by + "'s login.";
                flags = labclient.Sync.NeedsLogin;
                return
            end
            roots = be.storageRoots();
            also = strings(1, 0);
            if any(ev.event_type == ["recording" "behavior"])
                % A second copy of a recording (or behavior session) already in
                % the database: its files are copies of that event's, not a
                % new recording.
                [cs, S, E, why, from, also, Er] = labclient.Sync.copyOf(be, b.record.outputs, ev.event_id, ev.event_type);
                if cs == "ambiguous" || cs == "withdrawn"
                    state = "held";
                    reason = why;
                    return
                elseif cs == "copy"
                    [state, reason, flags] = labclient.Sync.sendCopy(be, b, S, E, Er, from, roots, s, ...
                        any(note.flags == labclient.Sync.FileAsCopy));
                    return
                end
            end
            [sid, subject, why, need] = labclient.Sync.resolveSession(be, b.tool, b.record, roots, s);
            if need == "wait"
                state = "pending";
                reason = why;
                return
            elseif why ~= ""
                state = "held";
                reason = why;
                if need ~= ""; flags = need; end
                return
            end
            if subject == "" && ev.event_type ~= "analysis"
                state = "held";
                reason = "A " + ev.event_type + " event is about an animal: this record names no subject " + ...
                    "(Bundles.event, SubjectId=), and has no dataset to give one.";
                return
            end
            person = labclient.Sync.performer(be, ev.performer, by == "" || by == s.Username || ...
                any(note.flags == labclient.Sync.OnBehalf));
            if person == ""
                state = "held";
                reason = "No lab person is named for this record, and none could be found for it.";
                return
            end
            [outs, why] = labclient.Sync.outputs(b.record.outputs, roots, s);
            if why ~= ""
                state = "held";
                reason = why;
                return
            end
            [ins, unresolved] = labclient.Sync.inputs(be, b.record.inputs, roots, s);
            attr = ev.attributes_json;
            if ~isempty(also)
                % some raw files are byte for byte files of other events (a settings file the same in two recordings)
                attr = labclient.Sync.addMember(attr, "raw_files_also_in_events", string(jsonencode(cellstr(also))));
            end
            if ~isempty(unresolved)
                % a list, also of one (jsonencode writes a 1x1 struct as an object)
                attr = labclient.Sync.addMember(attr, "unresolved_inputs", string(jsonencode(num2cell(unresolved))));
            end
            if any(note.flags == labclient.Sync.OnBehalf)
                attr = labclient.Sync.addMember(attr, "sent_on_behalf_of", string(jsonencode(by)));
            end
            d = ev.detail;
            for f = ["started_at" "finished_at"]
                if isfield(d, f)
                    if isempty(d.(f)) || all(string(d.(f)) == "", "all")   % not given ([] is a null in the bundle)
                        d = rmfield(d, f);
                    else
                        d.(f) = labclient.Sync.parseTime(d.(f));
                    end
                end
            end
            if ev.event_type == "husbandry"
                % a column not measured is not sent (the database leaves it NULL), whatever way it was written
                for f = reshape(string(fieldnames(d)), 1, [])
                    if labclient.Bundles.notMeasured(d.(f))
                        d = rmfield(d, f);
                    end
                end
            end
            req = struct("EventType", ev.event_type, "EventId", ev.event_id, "Digest", b.digest, ...
                "OccurredAt", labclient.Sync.parseTime(ev.occurred_at), "SubjectId", subject, "SessionId", sid, ...
                "Notes", ev.notes, "AttributesJson", attr, "RecordedBy", person, "Detail", d, ...
                "Inputs", ins, "Outputs", outs);
            if isfield(ev, "work_key")
                % the work itself, for work another program may record too
                if ~(ischar(ev.work_key) || (isstring(ev.work_key) && isscalar(ev.work_key)))
                    % never made text of here: string(7) would be a key nobody gave
                    state = "held";
                    reason = "Its work key is not text: it cannot be sent as the name of its work.";
                    return
                end
                if strlength(string(ev.work_key)) > 0
                    req.WorkKey = string(ev.work_key);
                end
            end
            out = be.recordEvent(req);
            state = "done";
            target = string(ev.event_id);   % the event this record is in the database as
            if out.Outcome == "existing"
                reason = "already in the database";
            elseif out.Outcome == "same_work"
                % Another record of this work, under an id of its own, is the
                % event: the database wrote nothing of this one. What this
                % record names that the event lacks is added to that event.
                target = string(out.EventId);
                reason = "this work is in the database already, as event " + target + ...
                    " (another record of it); nothing of this record was written";
            else
                reason = "sent";
            end
            skipped = reshape(string(out.SkippedInputs), 1, []);
            if ~isempty(skipped)
                items = b.record.inputs(ismember([b.record.inputs.artifact_id], skipped));
                labclient.Outbox.put(labclient.Bundles.edges(Tool=b.tool, EventId=target, Inputs=items, ...
                    CapturedBy=b.captured_by));
                reason = reason + sprintf("; %d input(s) sent later, when their files are in the database", ...
                    numel(skipped));
            end
            if out.Outcome == "same_work"
                ids = reshape(string(out.OutputIds), 1, []);
                absent = ismissing(ids) | strlength(ids) == 0;   % no active row describes the file
                if any(absent) && numel(absent) == numel(b.record.outputs)
                    labclient.Outbox.put(labclient.Bundles.files(Tool=b.tool, EventId=target, ...
                        Outputs=b.record.outputs(absent), CapturedBy=b.captured_by));
                    reason = reason + sprintf("; %d file(s) that record did not name, sent as files of that event", ...
                        nnz(absent));
                end
            end
            if ~isempty(out.SkippedReplaces)
                reason = reason + sprintf("; %d replaced file(s) not in the database, not marked replaced", ...
                    numel(out.SkippedReplaces));
            end
            if any(out.Unchanged)
                reason = reason + sprintf("; %d file(s) already registered with the same bytes", nnz(out.Unchanged));
            end
        end

        function [state, reason] = sendEdges(be, b, since)
            %sendEdges  Add the input edges of edges record B; what is still missing waits.
            %   An edge refused while its file (or its event) is not in the
            %   database waits for it; one refused with both there (a
            %   provenance cycle, a permission) fails the record, as classify
            %   says, and is never taken for a file still to come.
            %
            %   The edges are added to the event's version in force: one
            %   corrected since takes them on its correction, and one
            %   retracted holds the record, as for a files record. An input
            %   whose id the database does not have, but whose bytes at its
            %   place are a registered file (the database keeps the id a
            %   file was first registered under), is that file.
            %
            %   SINCE is when the record was first found waiting ("" not
            %   yet). One that has waited WaitLimit days is held: what it
            %   waits for may never come, and a person can say. Released, it
            %   waits as long again.
            ev = string(b.record.event_id);
            [target, st, how] = labclient.Sync.currentEvent(be, ev);
            if st == "missing"
                [state, reason] = labclient.Sync.stillWaiting(since, "the event of these inputs, " + ev + ...
                    ", is not in the database yet");
                return
            elseif st ~= "current"
                state = "held";
                reason = "The event of these inputs, " + ev + ", " + how + ": they are not recorded as inputs of an " + ...
                    "event that is not in force. Discard this record, or restore the event by a correction and release it.";
                return
            end
            missing = 0;
            byPlace = 0;
            roots = [];
            s = labclient.Settings.load();
            for k = 1:numel(b.record.inputs)
                labclient.Sync.beat();
                it = b.record.inputs(k);
                added = false;
                if it.artifact_id ~= ""
                    try
                        be.addEventInput(target, it.artifact_id, it.role);
                        added = true;
                    catch ME
                        if endsWith(string(ME.identifier), ":Unreachable") || ...
                                any(string(ME.identifier) == labclient.Sync.Transient)
                            rethrow(ME);
                        end
                        if labclient.Sync.bothEndsThere(be, target, it.artifact_id)
                            rethrow(ME);   % refused for another reason than a file to wait for
                        end
                    end
                end
                if added; continue; end
                if isempty(roots); roots = be.storageRoots(); end
                id = labclient.Sync.artifactAt(be, it, roots, s);
                if id == ""
                    missing = missing + 1;
                else
                    be.addEventInput(target, id, it.role);
                    byPlace = byPlace + 1;
                end
            end
            if missing > 0
                [state, reason] = labclient.Sync.stillWaiting(since, sprintf("%d input file(s) not in the database yet", missing));
                return
            end
            state = "done";
            reason = "sent";
            if target ~= ev
                reason = reason + "; the event " + ev + " was corrected since: its inputs are recorded with " + target;
            end
            if byPlace > 0
                reason = reason + sprintf("; %d input(s) found by their place and bytes, registered under another id", byPlace);
            end
        end

        function [state, reason] = stillWaiting(since, what)
            %stillWaiting  An edges record waits for WHAT, or is held when it has waited since SINCE for more than WaitLimit days.
            state = "pending";
            reason = "waiting: " + what;
            at = NaT("TimeZone", "local");
            try
                at = datetime(since, "InputFormat", labclient.Bundles.TimeFormat, "TimeZone", "local");
            catch
                % "", the first time: it waits
            end
            if ~isnat(at) && datetime("now", "TimeZone", "local") - at > days(labclient.Sync.WaitLimit)
                state = "held";
                reason = "It has waited more than " + labclient.Sync.WaitLimit + " days: " + what + ...
                    ". Release it to wait again, or discard it if what it waits for will never be recorded.";
            end
        end

        function id = artifactAt(be, it, roots, s)
            %artifactAt  The active artifact row that is item IT's bytes at its place ("" when there is none, or IT has no SHA-256).
            id = "";
            if strlength(it.sha256) ~= 64; return; end
            root = it.root; rel = it.rel;
            if root == ""; [root, rel] = labclient.Roots.locate(it.path, s); end
            rid = roots.root_id(string(roots.name) == root);
            if isempty(rid); return; end
            T = be.artifacts(struct("StorageRootId", rid(1), "RelativePath", rel));
            hit = string(T.checksum) == lower(it.sha256);
            if any(hit); id = string(T.artifact_id(find(hit, 1))); end
        end

        function tf = bothEndsThere(be, eventId, artifactId)
            %bothEndsThere  True when the database has event EVENTID and artifact ARTIFACTID, in any version.
            %   What an edge between them needs of its foreign keys: refused
            %   with both there, it was refused for something else.
            tf = height(be.artifacts(struct("ArtifactId", string(artifactId), "ActiveOnly", false))) > 0 && ...
                height(be.eventRows(struct("EventId", string(eventId), "ActiveOnly", false))) > 0;
        end

        function [state, S, E, why, from, also, Er] = copyOf(be, items, eventId, eventType)
            %copyOf  Whether the raw files ITEMS are, by their SHA-256, the files of one event of EVENTTYPE already in the database.
            %   Only an event of the record's own type can be what it is a
            %   copy of. A behavior session whose file is also a file of a
            %   recording is an event of its own, with its own detail: the
            %   database has both, and one row for the file. A file with no
            %   bytes in it is the same as every other such file, so it
            %   neither makes a record a copy nor keeps it from being one
            %   ("" in FROM).
            %   EVENTID is the id of the record ITEMS are the outputs of: its
            %   own files (a record sent again after its first send was
            %   written, whose files have no id of their own in the record
            %   and so got the database's) are not a copy of anything.
            %   STATE "copy": each is a raw file of event E (session S; FROM
            %   the artifact each copies; ER the event's row): byte for byte
            %   the same raw files are the same recording, wherever they were
            %   copied to. "ambiguous": they are all files of more than one
            %   event (WHY names them). "withdrawn": they are the files of one
            %   event that is not in force -- retracted, or corrected while
            %   these files stayed with it (a withdrawn event's files stay
            %   active rows) -- or that cannot be read; WHY says which, and a
            %   record is never filed under it. "none": not all of them are
            %   files of one event; ALSO lists the events some of them are
            %   files of (a settings file can be the same in two recordings).
            %   "unhashed": a SHA-256 is not known yet.
            state = "none"; S = ""; E = ""; why = ""; from = strings(1, 0); also = strings(1, 0); Er = table();
            eventId = string(eventId);
            if isempty(items); return; end
            items = items(string({items.role}) == "raw");
            if isempty(items); return; end
            n = numel(items);
            evs = cell(1, n); ids = cell(1, n); ses = cell(1, n);   % per file: the events, artifacts, sessions it matches
            hasBytes = true(1, n);
            asked = strings(1, 0); ofType = false(1, 0);            % the events looked at, and whether each is of EVENTTYPE
            for k = 1:n
                sha = lower(string(items(k).sha256));
                if strlength(sha) ~= 64
                    state = "unhashed";
                    return
                end
                evs{k} = strings(1, 0); ids{k} = strings(1, 0); ses{k} = strings(1, 0);
                hasBytes(k) = sha ~= labclient.Sync.EmptySha256;
                if ~hasBytes(k); continue; end
                A = be.artifacts(struct("Checksum", sha, "Role", "raw"));
                if height(A) == 0 || ~all(ismember(["artifact_id" "produced_by_event_id" "session_id"], ...
                        string(A.Properties.VariableNames))); continue; end
                % not the file itself, nor a file of the record's own event (a record sent again)
                keep = string(A.artifact_id) ~= string(items(k).artifact_id);
                if eventId ~= ""; keep = keep & string(A.produced_by_event_id) ~= eventId; end
                for e = reshape(unique(string(A.produced_by_event_id(keep))), 1, [])
                    if any(asked == e); continue; end
                    R = be.eventRows(struct("EventId", e, "ActiveOnly", false));   % every version: a withdrawn one is judged below
                    asked(end + 1) = e; %#ok<AGROW>
                    ofType(end + 1) = labclient.Sync.cellText(R, "event_type") == string(eventType); %#ok<AGROW>
                end
                keep = keep & ismember(string(A.produced_by_event_id), asked(ofType));
                evs{k} = reshape(string(A.produced_by_event_id(keep)), 1, []);
                ids{k} = reshape(string(A.artifact_id(keep)), 1, []);
                ses{k} = reshape(string(A.session_id(keep)), 1, []);
            end
            if ~any(hasBytes); return; end
            one = find(hasBytes, 1);
            common = unique(evs{one});
            for k = find(hasBytes); common = intersect(common, evs{k}); end
            also = unique([strings(1, 0), evs{:}]);
            if isempty(common); return; end
            if numel(common) > 1
                state = "ambiguous";
                why = "Its raw files are, by their SHA-256, the files of each of " + strjoin("event " + common, ", ") + ...
                    " already in the database: one recording recorded twice there. Check those events.";
                return
            end
            % the event they are files of, read from every version: it must be in force
            [cur, st, how, Er] = labclient.Sync.currentEvent(be, common);
            if st ~= "current" || cur ~= common
                state = "withdrawn";
                Er = table();
                if st == "current"; how = how + ", while these files stayed with it"; end
                why = "Its raw files are, by their SHA-256, the files of event " + common + ", which " + how + ...
                    ": a record is not filed under an event that is not in force. Retract those files too, to " + ...
                    "record it as an event of its own, or file them under the event in force; then release it.";
                return
            end
            state = "copy";
            E = common;
            from = strings(1, n);
            for k = find(hasBytes)
                r = find(evs{k} == E, 1);
                from(k) = ids{k}(r);
                if k == one; S = ses{k}(r); end
            end
            if ismissing(S); S = ""; end   % an event of no session (a record of no dataset)
            also = strings(1, 0);
        end

        function d = disagreements(be, b, E)
            %disagreements  Where event record B says something else than event E of the same raw files: a row of texts, empty when they agree.
            %   The time it happened (as an instant) and each Detail column
            %   that both give, compared as the database stores them
            %   (Backend.differences). A column only one of them gives is no
            %   disagreement, and notes are not compared.
            ev = b.record.event;
            detail = ev.detail;
            for f = reshape(string(fieldnames(detail)), 1, [])
                if labclient.Bundles.notMeasured(detail.(f)); detail = rmfield(detail, f); end   % not given
            end
            T = be.differences(E, struct("EventType", ev.event_type, ...
                "OccurredAt", labclient.Sync.parseTime(ev.occurred_at), "Detail", detail));
            d = strings(1, 0);
            for k = 1:height(T)
                d(end + 1) = T.field(k) + " " + T.given(k) + " in this record, " + T.stored(k) + " in the database"; %#ok<AGROW>
            end
        end

        function [state, reason, flags] = sendCopy(be, b, S, E, Er, from, roots, s, decided)
            %sendCopy  Record B as a copy of event E (session S, ER its row): B's files become E's, and its folder takes that session.
            %   B's raw files are byte for byte E's (FROM: the artifact each
            %   of them copies), so B is the same recording and nothing it
            %   names is dropped: every output is registered as a file of E
            %   (a raw one with copied_from, any other with copied_from when
            %   E has a file of its bytes), and its inputs become inputs of E
            %   (an edges record, sent once their files are in the
            %   database). Its notes, and what its Detail has that E's has
            %   not, change nothing there: they stay in the record kept here,
            %   and its note says so. Held, nothing written, when an output is not
            %   under a storage root the database has, when the subject B
            %   is about -- the one it names, or the one its dataset's
            %   session, session file or folder name gives -- is not E's, or
            %   (FLAGS CopyDiffers) when B and E disagree (disagreements): the
            %   database would keep E's values and B's would be lost to it.
            %   With DECIDED, a person's word (FileAsCopy), that does not hold
            %   it, and its note says which values the database does not have.
            flags = strings(1, 0);
            ev = b.record.event;
            items = b.record.outputs;
            [outs, why] = labclient.Sync.outputs(items, roots, s);
            if why ~= ""
                state = "held";
                reason = why;
                return
            end
            % a record must not file its files under another animal's event
            ds = b.record.dataset;
            if string(ds.folder) ~= ""
                [want, whose] = labclient.Sync.datasetSubject(be, b.tool, b.record, roots, s);
            else
                want = string(b.record.subject_id);
                whose = "the subject it names";
            end
            host = labclient.Sync.cellText(Er, "subject_id");
            if want ~= "" && host ~= want
                if host == ""
                    of = "which names no subject";
                else
                    of = "which is subject " + host + "'s";
                end
                state = "held";
                reason = "Its files are, byte for byte, files of " + ev.event_type + " event " + E + ...
                    ", " + of + ", not " + want + "'s (" + whose + "). Check both.";
                return
            end
            differs = labclient.Sync.disagreements(be, b, E);
            if ~isempty(differs) && ~decided
                state = "held";
                flags = labclient.Sync.CopyDiffers;
                reason = "Its files are, byte for byte, files of " + ev.event_type + " event " + E + ...
                    ", which says something else: " + strjoin(differs, "; ") + ". Nothing of it was sent. If the " + ...
                    "database is wrong, correct that event and release this record; if this record is, choose " + ...
                    "File as copy (its files become that event's, whose values stay) or discard it.";
                return
            end
            [ins, unresolved] = labclient.Sync.inputs(be, b.record.inputs, roots, s);
            src = strings(1, numel(outs));   % the file of E each output copies ("" for none)
            src(string({items.role}) == "raw") = from;
            n = 0;
            for k = 1:numel(outs)
                labclient.Sync.beat();
                o = outs(k);
                there = be.artifacts(struct("StorageRootId", o.storage_root_id, "RelativePath", o.relative_path));
                if height(there) > 0 && any(string(there.checksum) == lower(o.checksum)); continue; end   % that file already
                if src(k) == ""
                    % a file of the recording that is not one of its raw files: a copy of E's file of these bytes, if E has one
                    A = be.artifacts(struct("Checksum", lower(o.checksum), "ProducedByEventId", E));
                    if height(A) > 0; A = A(string(A.artifact_id) ~= string(o.artifact_id), :); end
                    if height(A) > 0; src(k) = string(A.artifact_id(1)); end
                end
                attr = o.attributes_json;
                if src(k) ~= ""
                    attr = labclient.Sync.addMember(attr, "copied_from", string(jsonencode(src(k))));
                end
                attr = labclient.Sync.addMember(attr, "copy_of_event", string(jsonencode(E)));
                attr = labclient.Sync.addMember(attr, "copy_recorded_as", string(jsonencode(ev.event_id)));
                % (an output with no id of its own gets the database's; sent again it is found
                % above, by its place and bytes)
                labclient.Sync.addFile(be, struct("ArtifactId", o.artifact_id, "ProducedByEventId", E, ...
                    "StorageRootId", o.storage_root_id, "RelativePath", o.relative_path, "Checksum", o.checksum, ...
                    "SizeBytes", o.size_bytes, "Role", o.role, "Format", o.format, "AttributesJson", attr));
                n = n + 1;
            end
            if ~isempty(ins)
                % what the recording read, as inputs of E (sendEdges waits for a file not there yet)
                late = labclient.Bundles.toItems(ins);
                for k = 1:numel(late)
                    j = find([b.record.inputs.artifact_id] == late(k).artifact_id, 1);
                    if ~isempty(j); late(k) = b.record.inputs(j); end   % with its place and SHA-256 (artifactAt)
                end
                labclient.Outbox.put(labclient.Bundles.edges(Tool=b.tool, EventId=E, Inputs=late, CapturedBy=b.captured_by));
            end
            if string(ds.folder) ~= "" && S ~= ""
                % the folder's session file takes that session (the tool's own file, so its hook);
                % a record of no dataset has none, and an event with no session gives none
                h = labclient.Sync.hooks(b.tool);
                h.copyOfSession(string(ds.folder), string(ds.name), S, ev.event_type, E);
            end
            state = "done";
            if S == ""
                where = "no session";
            else
                where = "session " + S;
            end
            reason = sprintf("a copy of the %s %s (%s), already in the database: %d file(s) registered as its files", ...
                ev.event_type, E, where, n) + "; its notes, and any detail that event does not give, are kept here only";
            if ~isempty(differs)
                reason = reason + "; filed so by a person, the database keeping its own values: " + strjoin(differs, "; ");
            end
            if ~isempty(ins)
                reason = reason + sprintf("; %d input(s) to be added to it (an edges record)", numel(ins));
            end
            if ~isempty(unresolved)
                reason = reason + sprintf("; %d input(s) this computer cannot name, not recorded", numel(unresolved));
            end
        end

        function [state, reason] = sendFiles(be, b)
            %sendFiles  Register the copies of files record B and its dispositions, each once.
            %   Waits while the event that produced the files is not in the
            %   database. A copy whose path holds a character the database
            %   does not take in a name (labclient.Roots.pathProblem) holds
            %   the record before any file is sent. A copy whose SHA-256 is
            %   not its source's is held. A
            %   copy that overwrote a file records that file as replaced. A
            %   file that names the one it Replaces records that one, or the
            %   version of it at the path now, as replaced (replaceFile). A
            %   file already registered with the same bytes at the same place
            %   is that file. A disposition already recorded is not recorded
            %   again. A send cut off half way is finished when it is sent
            %   again (a copy registered before still records what it
            %   overwrote).
            %
            %   A file's item need not carry an id (labclient.Bundles.item
            %   without ArtifactId=): the database then gives the file one,
            %   and sent again the file is found by its place and bytes --
            %   those bytes at that place as a file of this event are the
            %   file a send before registered, so nothing is registered
            %   twice and what that send did not reach is finished.
            %
            %   The event is looked for in every version: one corrected since
            %   gets the files as files of its version in force (the
            %   correction moved its files there too); one retracted (or
            %   whose last correction was) holds the record. One corrected
            %   while its files are being sent is looked for again at the
            %   record's next try (addFile).
            s = labclient.Settings.load();
            ev = b.record.event_id;
            [target, st, how] = labclient.Sync.currentEvent(be, ev);
            if st == "missing"
                state = "pending";
                reason = "waiting: the event that produced these files (" + ev + ") is not in the database yet";
                return
            elseif st ~= "current"
                state = "held";
                reason = "The event that produced these files, " + ev + ", " + how + ": they are not registered " + ...
                    "as files of an event that is not in force. Discard this record, or restore the event by a " + ...
                    "correction and release it.";
                return
            end
            roots = be.storageRoots();
            idOf = containers.Map('KeyType', 'char', 'ValueType', 'char');   % a copy's id -> the row that describes it
            notes = strings(1, 0);
            if target ~= ev
                notes(end + 1) = "the event " + ev + " was corrected since: its files are filed under " + target;
            end
            for k = 1:numel(b.record.outputs)
                % a name the database does not take holds the whole record, before any file is sent
                it = b.record.outputs(k);
                rel = it.rel;
                if it.root == ""; [~, rel] = labclient.Roots.locate(it.path, s); end
                bad = labclient.Roots.pathProblem(rel);
                if bad ~= ""
                    state = "held";
                    reason = "The copy " + it.path + " cannot be recorded: " + bad + ".";
                    return
                end
            end
            for k = 1:numel(b.record.outputs)
                labclient.Sync.beat();
                it = b.record.outputs(k);
                a = jsondecode(char(it.attributes_json));
                overwrote = isfield(a, "overwrote") && isequal(a.overwrote, true);
                if isfield(a, "copied_from_sha256") && strlength(string(a.copied_from_sha256)) == 64 ...
                        && string(a.copied_from_sha256) ~= it.sha256
                    state = "held";
                    reason = "The copy " + it.path + " is not the bytes of the file it copies (SHA-256 " + ...
                        it.sha256 + ", its source " + string(a.copied_from_sha256) + ").";
                    return
                end
                root = it.root; rel = it.rel;
                if root == ""; [root, rel] = labclient.Roots.locate(it.path, s); end
                rid = roots.root_id(string(roots.name) == root);
                if root == "" || isempty(rid)
                    state = "held";
                    reason = "The copy " + it.path + " is not under a storage root the database has: " + ...
                        "map or register its root in the Database window.";
                    return
                end
                % An item made with no ArtifactId= (labclient.Bundles.item's default) has no id
                % to be found by: the database gives its file one, and the file is found by its
                % place and bytes. No id is ever asked for, or sent, as "".
                minted = it.artifact_id ~= "";
                if minted && height(be.artifacts(struct("ArtifactId", it.artifact_id))) > 0
                    idOf(char(it.artifact_id)) = char(it.artifact_id);   % sent before
                    notes = [notes, labclient.Sync.replaceFile(be, it, it.artifact_id, b.captured_at)]; %#ok<AGROW>
                    if overwrote
                        % what it overwrote: the send before may have stopped after the copy was registered
                        there = be.artifacts(struct("StorageRootId", rid(1), "RelativePath", rel));
                        there = there(string(there.artifact_id) ~= it.artifact_id & string(there.checksum) ~= it.sha256, :);
                        labclient.Sync.overwritten(be, there, it.artifact_id, b.captured_at);
                    end
                    continue
                end
                there = be.artifacts(struct("StorageRootId", rid(1), "RelativePath", rel));
                same = there(string(there.checksum) == it.sha256, :);
                if height(same) > 0
                    sameId = string(same.artifact_id(1));
                    if ~minted && labclient.Sync.cellText(same, "produced_by_event_id") == target
                        % These bytes at this place, a file of this event: the file a send before
                        % registered under the database's id. What that send may not have reached
                        % is finished, as for a file found by its own id.
                        notes = [notes, labclient.Sync.replaceFile(be, it, sameId, b.captured_at)]; %#ok<AGROW>
                        if overwrote
                            labclient.Sync.overwritten(be, there(string(there.checksum) ~= it.sha256, :), ...
                                sameId, b.captured_at);
                        end
                        continue
                    end
                    if minted; idOf(char(it.artifact_id)) = char(sameId); end
                    notes(end + 1) = rel + " was registered already"; %#ok<AGROW>
                    continue
                end
                newId = labclient.Sync.addFile(be, struct("ArtifactId", it.artifact_id, "ProducedByEventId", target, ...
                    "StorageRootId", double(rid(1)), "RelativePath", rel, "Checksum", it.sha256, ...
                    "SizeBytes", it.bytes, "Role", it.role, "Format", it.format, ...
                    "AttributesJson", it.attributes_json));   % the item's own id, or the one the database gave
                if minted; idOf(char(it.artifact_id)) = char(newId); end
                notes = [notes, labclient.Sync.replaceFile(be, it, newId, b.captured_at)]; %#ok<AGROW>
                if overwrote
                    labclient.Sync.overwritten(be, there, newId, b.captured_at);
                end
            end
            for k = 1:numel(b.record.dispositions)
                d = b.record.dispositions(k);
                succ = string(d.successor_artifact_id);
                if ismissing(succ); succ = ""; end
                if succ ~= "" && isKey(idOf, char(succ)); succ = string(idOf(char(succ))); end
                D = be.dispositions(d.artifact_id);
                if height(D) > 0
                    was = string(D.successor_artifact_id);
                    was(ismissing(was)) = "";   % no successor: the database gives a NULL, read as a missing string
                    if any(string(D.disposition) == d.disposition & was == succ)
                        continue   % recorded before
                    end
                end
                if height(be.artifacts(struct("ArtifactId", d.artifact_id, "ActiveOnly", false))) == 0   % every version
                    state = "pending";
                    reason = "waiting: the file " + d.artifact_id + " is not in the database yet";
                    return
                end
                be.addDisposition(struct("ArtifactId", d.artifact_id, "Disposition", d.disposition, ...
                    "SuccessorArtifactId", succ, "OccurredAt", labclient.Sync.parseTime(d.occurred_at), ...
                    "Note", d.note, "AttributesJson", d.attributes_json));
            end
            state = "done";
            reason = sprintf("sent: %d file(s), %d disposition(s)", numel(b.record.outputs), numel(b.record.dispositions));
            if ~isempty(notes); reason = reason + "; " + strjoin(notes, "; "); end
        end

        function id = addFile(be, a)
            %addFile  Register file A (Backend.addArtifact) as its event's; the file's id.
            %   The database takes no new file of an event a correction has
            %   replaced. When the event was corrected after the record's
            %   sender looked it up, the refusal is labclient:Sync:Corrected:
            %   the record steps aside (sendClaimed) and its next try finds
            %   the version in force. A refusal with the event still in force
            %   is passed on as it is.
            try
                id = string(be.addArtifact(a));
            catch ME
                if any(labclient.Sync.kindOf(ME) == ["outage" "aside"]); rethrow(ME); end
                [cur, st] = labclient.Sync.currentEvent(be, a.ProducedByEventId);
                if st == "current" && cur == string(a.ProducedByEventId); rethrow(ME); end
                error("labclient:Sync:Corrected", ...
                    "the event %s was corrected while its files were being sent: will try again", a.ProducedByEventId);
            end
        end

        function notes = replaceFile(be, it, newId, capturedAt)
            %replaceFile  Record the file item IT replaces (its "replaces" artifact id) as replaced by NEWID, once.
            %   The new bytes are at the same path as the earlier file's,
            %   which is how a file of an event already sent is replaced
            %   (Bundles.files). An earlier file the database does not have
            %   is noted and left.
            %
            %   An earlier file that is gone already was replaced before (a
            %   toolbox may name the first version every time it saves): its
            %   "replaced" dispositions are followed, successor by successor,
            %   to the version at the path now, and that one is recorded as
            %   replaced. Records can arrive out of order (a record that
            %   failed is sent again later): a replacement that happened
            %   after this file was captured (CAPTUREDAT) means this file is
            %   the earlier version, and it is the one recorded as replaced,
            %   by that successor -- never the newer bytes by the older. A
            %   chain that ends in a file moved or deleted, or in bytes never
            %   registered, is left; so is a version the database does not
            %   show as present at the new file's place, and a replacement
            %   whose time cannot be read (noted). Sent again, nothing is
            %   recorded twice.
            %
            %   A person's correction of the event re-points its files to new
            %   rows that describe the same file, so the row named may be
            %   superseded since: it is followed through its corrections to
            %   the version in force (versionInForce), which is then the
            %   earlier file. A version in force that is retracted, or that a
            %   correction put at another place, is noted and left. Whether a
            %   file is gone is the file's (fileDisposition), whichever of its
            %   rows a disposition was recorded against, as the database's
            %   disposition policy reads it.
            notes = strings(1, 0);
            old = string(it.replaces);
            newId = string(newId);
            if old == "" || old == newId; return; end
            [cur, why] = labclient.Sync.versionInForce(be, old);
            if why ~= ""
                notes = why;
                return
            end
            if cur == newId; return; end
            if cur ~= old
                P = be.artifacts(struct("ArtifactId", cur));
                N = be.artifacts(struct("ArtifactId", newId));
                if ~labclient.Sync.samePlace(P, N)
                    notes = "the replaced file " + old + " was corrected since to a file at another place (" + ...
                        cur + "): not marked replaced";
                    return
                end
                notes = "the replaced file " + old + " was corrected since: its version in force " + cur + ...
                    " is the one replaced";
            end
            notes = [notes, labclient.Sync.replaceVersion(be, cur, newId, capturedAt)];
        end

        function [id, why] = versionInForce(be, id)
            %versionInForce  Artifact row ID followed through its corrections to the version in force; WHY ("" or a sentence) when there is none.
            %   lab.artifact_version's superseded_by is followed, at most
            %   ReplaceHops times. A row the database does not have, or a
            %   version in force that is retracted: WHY says so, and nothing is
            %   to be marked replaced.
            why = "";
            first = id;
            for hop = 0:labclient.Sync.ReplaceHops
                A = be.artifacts(struct("ArtifactId", id, "ActiveOnly", false));   % every version
                if height(A) == 0
                    why = "the replaced file " + first + " is not in the database, not marked replaced";
                    return
                end
                next = "";
                if any(string(A.Properties.VariableNames) == "superseded_by")
                    next = string(A.superseded_by(1));
                    if ismissing(next); next = ""; end
                end
                if next == ""
                    if any(string(A.Properties.VariableNames) == "is_retracted") && isequal(logical(A.is_retracted(1)), true)
                        why = "the replaced file " + first + " is withdrawn (its row " + id + ...
                            " was retracted): not marked replaced";
                    end
                    return
                end
                id = next;
            end
            why = "the replaced file " + first + " was corrected more than " + labclient.Sync.ReplaceHops + ...
                " times: not marked replaced";
        end

        function notes = replaceVersion(be, old, newId, capturedAt)
            %replaceVersion  replaceFile's work once OLD is a version in force: record it (or its present successor) as replaced by NEWID.
            notes = strings(1, 0);
            when = labclient.Sync.parseTime(capturedAt);
            if ~labclient.Sync.disposed(be, old)
                be.addDisposition(struct("ArtifactId", old, "Disposition", "replaced", ...
                    "SuccessorArtifactId", newId, "OccurredAt", when, ...
                    "Note", "replaced by a newer version of the file", "AttributesJson", "{}"));
                return
            end
            % OLD is gone: follow what replaced it to the version at the path now.
            cur = old;
            seen = old;
            atPath = false;
            for hop = 1:labclient.Sync.ReplaceHops
                D = be.fileDisposition(cur);   % the file's newest disposition, whichever row it names
                if height(D) == 0 || string(D.disposition(1)) == "restored"
                    atPath = true;
                    break
                end
                if string(D.disposition(1)) ~= "replaced"; return; end   % moved or deleted: nothing of this chain is at the path
                next = string(D.successor_artifact_id(1));
                if ismissing(next) || next == ""; return; end   % replaced by bytes that were never registered
                [next, why] = labclient.Sync.versionInForce(be, next);   % a successor corrected since: its version in force
                if why ~= ""; return; end                       % withdrawn since: nothing of this chain is at the path
                if next == newId; return; end                   % the chain leads to the new file: recorded before
                if any(seen == next); return; end               % a loop: left
                at = labclient.Sync.whenOf(D);
                if isnat(at) || isnat(when)
                    % which of the two is newer cannot be told: neither is touched
                    notes = "the replaced file " + old + " was replaced before, at a time that could not be read: left";
                    return
                end
                if at > when
                    % NEXT took the place after this file was captured: this record was sent
                    % late, its file is the earlier version, and NEXT replaced it too.
                    N = be.artifacts(struct("ArtifactId", newId, "PresentOnly", true));
                    S = be.artifacts(struct("ArtifactId", next));
                    if labclient.Sync.otherBytesAtTheSamePlace(N, S)
                        be.addDisposition(struct("ArtifactId", newId, "Disposition", "replaced", ...
                            "SuccessorArtifactId", next, "OccurredAt", at, ...
                            "Note", "an earlier version, sent after the one that replaced it", "AttributesJson", "{}"));
                        notes = "a newer version of this file (" + next + ") was sent first: this one is recorded as replaced by it";
                    end
                    return
                end
                seen(end + 1) = next; %#ok<AGROW>
                cur = next;
            end
            if ~atPath
                notes = "the replaced file " + old + " was replaced more than " + labclient.Sync.ReplaceHops + ...
                    " times: its present version was not looked for";
                return
            end
            % Present as the database sees it (by file, not by this row's dispositions), at
            % the new file's place and with other bytes: what its disposition policy asks, so
            % that nothing recorded here is something it refuses.
            P = be.artifacts(struct("ArtifactId", cur, "PresentOnly", true));
            N = be.artifacts(struct("ArtifactId", newId));
            if ~labclient.Sync.otherBytesAtTheSamePlace(P, N); return; end
            be.addDisposition(struct("ArtifactId", cur, "Disposition", "replaced", ...
                "SuccessorArtifactId", newId, "OccurredAt", when, ...
                "Note", "replaced by a newer version of the file", "AttributesJson", "{}"));
            notes = "the replaced file " + old + " was replaced before: its present version " + cur + ...
                " is recorded as replaced";
        end

        function tf = disposed(be, id)
            %disposed  True when artifact ID's file is recorded as gone (replaced, moved or deleted, not restored since).
            %   The file's (root, path, checksum), whichever of its rows the
            %   disposition was recorded against: a correction's new row of a
            %   file shares what became of it, as the database's policy reads it.
            D = be.fileDisposition(id);
            tf = height(D) > 0 && string(D.disposition(1)) ~= "restored";
        end

        function overwritten(be, there, newId, capturedAt)
            %overwritten  Record the files THERE (rows at a copy's place, other bytes) as replaced by the copy NEWID, each once.
            for j = 1:height(there)
                old = string(there.artifact_id(j));
                if labclient.Sync.disposed(be, old); continue; end
                be.addDisposition(struct("ArtifactId", old, "Disposition", "replaced", ...
                    "SuccessorArtifactId", newId, "OccurredAt", labclient.Sync.parseTime(capturedAt), ...
                    "Note", "overwritten by a copy", "AttributesJson", "{}"));
            end
        end

        function [cur, state, how, row] = currentEvent(be, id)
            %currentEvent  Event ID as the database has it now, its corrections followed (as lab.fn_event_current).
            %   STATE "current": CUR is the version in force (ID itself, or
            %   the correction that replaced it last) and ROW its row.
            %   "withdrawn": the version its corrections lead to was
            %   retracted, or they cannot be followed. "missing": the
            %   database has no event ID. HOW says what became of it, in
            %   words ("was retracted"; "" for an event in force as it is).
            %   Every version is read (ActiveOnly=false): a corrected or a
            %   retracted event is not "not in the database yet".
            cur = ""; how = ""; row = table();
            id = string(id);
            at = id;
            seen = at;
            for hop = 1:labclient.Sync.ReplaceHops
                T = be.eventRows(struct("EventId", at, "ActiveOnly", false));
                if height(T) == 0
                    if at == id
                        state = "missing";
                        how = "is not in the database";
                    else
                        state = "withdrawn";
                        how = "was corrected by " + at + ", which is not in the database";
                    end
                    return
                end
                next = labclient.Sync.cellText(T, "superseded_by");
                if next ~= ""
                    if any(seen == next)
                        state = "withdrawn";
                        how = "has corrections that lead back to it";
                        return
                    end
                    seen(end + 1) = next; %#ok<AGROW>
                    at = next;
                    continue
                end
                if labclient.Sync.cellFlag(T, "is_retracted")
                    state = "withdrawn";
                    if at == id
                        how = "was retracted";
                    else
                        how = "was corrected by " + at + ", which was retracted";
                    end
                    return
                end
                cur = at;
                state = "current";
                row = T(1, :);
                if at ~= id; how = "was corrected since (its version in force is " + at + ")"; end
                return
            end
            state = "withdrawn";
            how = "was corrected more than " + labclient.Sync.ReplaceHops + " times: its version in force was not looked for";
        end

        function [subject, whose] = datasetSubject(be, tool, rec, roots, s)
            %datasetSubject  The subject dataset record REC is about, found as resolveSession finds it, nothing written ("" for none).
            %   The subject of its session in the database (the one the
            %   record or the folder's session file names, or the one at the
            %   folder), else the one its session file names, else the one
            %   its folder's name gives. WHOSE says which.
            ds = rec.dataset;
            hooks = labclient.Sync.hooks(tool);
            ses = hooks.readSession(string(ds.folder), string(ds.name));
            for sid = unique([string(ds.session_id), string(ses.session_id)], "stable")
                if sid == ""; continue; end
                T = be.sessions(struct("SessionId", sid));
                if height(T) > 0
                    subject = labclient.Sync.cellText(T, "subject_id");
                    whose = "the subject of its session " + sid;
                    return
                end
            end
            [root, rel] = labclient.Roots.locate(string(ds.folder), s);
            rootId = roots.root_id(string(roots.name) == root);
            if root ~= "" && ~isempty(rootId)
                T = be.sessions(struct("StorageRootId", rootId(1), "RelativePath", rel));
                if height(T) > 0
                    subject = labclient.Sync.cellText(T, "subject_id");
                    whose = "the subject of the session at its folder, " + rel;
                    return
                end
            end
            subject = string(ses.subject_id);
            if ~isscalar(subject) || ismissing(subject); subject = ""; end
            whose = "the subject its session file names";
            if subject == ""
                subject = string(ds.subject_folder_id);
                whose = "the subject its folder's name gives";
            end
        end

        function t = cellText(T, name)
            %cellText  Column NAME of T's first row as text ("" when T has no such column, or it holds nothing).
            t = "";
            if height(T) == 0 || ~any(string(T.Properties.VariableNames) == name); return; end
            x = T.(char(name))(1);
            if iscell(x); x = x{1}; end
            if isempty(x); return; end
            x = string(x);
            if isscalar(x) && ~ismissing(x); t = x; end
        end

        function tf = cellFlag(T, name)
            %cellFlag  Column NAME of T's first row as true or false (false when T has no such column).
            tf = false;
            if height(T) == 0 || ~any(string(T.Properties.VariableNames) == name); return; end
            x = T.(char(name))(1);
            if iscell(x); x = x{1}; end
            if islogical(x) || isnumeric(x)
                tf = isscalar(x) && ~isnan(double(x)) && double(x) ~= 0;
            elseif isstring(x) || ischar(x)
                x = string(x);
                tf = isscalar(x) && any(lower(strtrim(x)) == ["t" "true" "1"]);
            end
        end

        function t = whenOf(D)
            %whenOf  When the newest disposition of D happened, zoned (NaT when it cannot be told).
            %   D is what a backend's dispositions gives, newest first. The
            %   database's driver gives a time with no zone, read in this
            %   computer's (CarasLabDB sets the session's zone to it); a time
            %   that is no datetime is not guessed at.
            t = NaT("TimeZone", "UTC");
            if height(D) == 0 || ~any(string(D.Properties.VariableNames) == "occurred_at"); return; end
            x = D.occurred_at(1);
            if iscell(x); x = x{1}; end
            if ~isdatetime(x) || ~isscalar(x) || isnat(x); return; end
            if isempty(x.TimeZone); x.TimeZone = "local"; end
            t = x;
        end

        function tf = samePlace(A, B)
            %samePlace  True when artifact rows A and B (one row each) are at one root and path.
            tf = height(A) == 1 && height(B) == 1 ...
                && double(A.storage_root_id(1)) == double(B.storage_root_id(1)) ...
                && string(A.relative_path(1)) == string(B.relative_path(1));
        end

        function tf = otherBytesAtTheSamePlace(A, B)
            %otherBytesAtTheSamePlace  True when artifact rows A and B (one row each) are other bytes at one root and path.
            %   What the database asks of a file and the file that replaced it.
            tf = height(A) == 1 && height(B) == 1 ...
                && double(A.storage_root_id(1)) == double(B.storage_root_id(1)) ...
                && string(A.relative_path(1)) == string(B.relative_path(1)) ...
                && string(A.checksum(1)) ~= string(B.checksum(1));
        end

        function [sid, subject, why, need] = resolveSession(be, tool, rec, roots, s)
            %resolveSession  The record's session in the database, created when it is not there yet.
            %   A record of no dataset has no session; when it names a
            %   subject (rec.subject_id) the subject must be in the database,
            %   or the record is held for it (NEED NeedsSubject).
            %
            %   A folder whose recording (the one its session file names,
            %   still waiting here) is byte for byte a recording in the
            %   database takes that recording's session -- unless the
            %   subject the folder is about (datasetSubject) is not that
            %   event's: the record is then held (WHY), as sendCopy holds
            %   the recording's own record, so no later record of the folder
            %   is filed under another animal's session. While that recording
            %   says something else than the event (disagreements), and no
            %   person has decided about it, a later record waits (NEED "wait").
            %
            %   A session of the folder that another MATLAB made between this
            %   one's look and its own try (two records of one new dataset
            %   sent at once) is used: the database's refusal of the second,
            %   a duplicate, is not the record's failure.
            ds = rec.dataset;
            sid = string(ds.session_id);
            subject = "";
            why = "";
            need = "";
            if string(ds.folder) == ""
                sid = "";
                want = string(rec.subject_id);
                if want == ""; return; end   % an analysis of no dataset, or a record that names nobody
                if height(be.subjects(struct("SubjectId", want))) == 0
                    why = "Subject " + want + " is not in the database: create it, or assign this record " + ...
                        "to a subject that is.";
                    need = labclient.Sync.NeedsSubject;
                    return
                end
                subject = want;
                return
            end
            hooks = labclient.Sync.hooks(tool);
            if sid ~= ""
                T = be.sessions(struct("SessionId", sid));
                if height(T) > 0
                    subject = string(T.subject_id(1));
                    return
                end
            end
            here = string(hooks.readSession(string(ds.folder), string(ds.name)).session_id);
            if here ~= "" && here ~= sid
                % the folder's session file names another session: its folder
                % is a copy of that session's recording (the tool's copyOfSession hook)
                T = be.sessions(struct("SessionId", here));
                if height(T) > 0
                    sid = here;
                    subject = string(T.subject_id(1));
                    return
                end
            end
            [root, rel, w] = labclient.Roots.locate(string(ds.folder), s);
            if root == ""
                why = "The dataset folder " + ds.folder + " is not under a storage root mapped here (" + w + ...
                    "): map its root in the Database window.";
                return
            end
            rootId = roots.root_id(string(roots.name) == root);
            if isempty(rootId)
                why = "The storage root " + root + " is not in the database: register it in the Database window.";
                return
            end
            bad = labclient.Roots.pathProblem(rel);
            if bad ~= ""
                why = "The dataset folder " + ds.folder + " cannot be a session: " + bad + ".";
                return
            end
            T = be.sessions(struct("StorageRootId", rootId(1), "RelativePath", rel));
            if height(T) > 0
                if sid == "" || string(T.session_id(1)) == sid
                    sid = string(T.session_id(1));
                    subject = string(T.subject_id(1));
                else
                    why = "The folder " + rel + " is session " + string(T.session_id(1)) + ...
                        " in the database, but its session file says " + sid + ".";
                end
                return
            end
            ses = hooks.readSession(string(ds.folder), string(ds.name));
            if ses.recording_event_id ~= "" && height(be.eventRows(struct("EventId", ses.recording_event_id))) == 0
                % Its recording is not in the database yet: when the record of
                % it is here, it says whether the folder is a second copy of a
                % recording that is (then the folder takes that session).
                [rb, rst] = labclient.Outbox.read(ses.recording_event_id);
                if rst ~= "" && rst ~= "discarded"
                    if ~labclient.Bundles.isSealed(rb)
                        why = "waiting: the SHA-256 of the folder's raw files, to tell whether it is a copy of a recording in the database";
                        need = "wait";
                        return
                    end
                    [cs, S, E, cwhy, ~, ~, Er] = labclient.Sync.copyOf(be, rb.record.outputs, rb.bundle_id, ...
                        rb.record.event.event_type);   % an event record's id is its event's
                    if cs == "ambiguous" || cs == "withdrawn"
                        why = cwhy;
                        return
                    elseif cs == "copy"
                        % The folder must not take the session of another animal's recording:
                        % held as sendCopy holds the recording's own record, and the folder's
                        % session file is left as it is.
                        [want, whose] = labclient.Sync.datasetSubject(be, tool, rec, roots, s);
                        host = labclient.Sync.cellText(Er, "subject_id");
                        if want ~= "" && host ~= want
                            if host == ""
                                of = "which names no subject";
                            else
                                of = "which is subject " + host + "'s";
                            end
                            why = "The raw files of its folder's recording are, byte for byte, files of " + ...
                                string(rb.record.event.event_type) + " event " + E + ", " + of + ", not " + ...
                                want + "'s (" + whose + "). Check both.";
                            return
                        end
                        if rst ~= "done" && ~isempty(labclient.Sync.disagreements(be, rb, E))
                            % whether the folder is that recording's is a person's to say, on the
                            % recording's own record (sendCopy holds it): this one waits for that
                            why = "waiting: the folder's recording has the raw files of " + ...
                                string(rb.record.event.event_type) + " event " + E + ", which says something " + ...
                                "else: decide about its record (" + rb.bundle_id + ") first";
                            need = "wait";
                            return
                        end
                        T = table();
                        if S ~= ""; T = be.sessions(struct("SessionId", S)); end   % an event of no session gives none
                        if height(T) > 0
                            sid = S;
                            subject = string(T.subject_id(1));
                            hooks.copyOfSession(string(ds.folder), string(ds.name), S, "recording", "");
                            return
                        end
                    end
                end
            end
            candidate = ses.subject_id;
            if candidate == ""; candidate = string(ds.subject_folder_id); end
            if candidate == ""
                why = "The folder name of " + ds.name + " gives no subject: assign one.";
                need = labclient.Sync.NeedsSubject;
                return
            end
            if height(be.subjects(struct("SubjectId", candidate))) == 0
                why = "Subject " + candidate + " is not in the database: create it, or assign " + ...
                    ds.name + " to a subject that is.";
                need = labclient.Sync.NeedsSubject;
                return
            end
            given = sid;                      % the id the record came with, "" when it has none
            if sid == ""; sid = labclient.Bundles.newId(); end
            a = struct("SessionId", sid, "SubjectId", candidate, "Label", string(ds.name), ...
                "StorageRootId", rootId(1), "RelativePath", rel, ...
                "StartedAt", labclient.Sync.parseTime(ds.recording_start));
            try
                be.addSession(a);
            catch ME
                % Two MATLABs of one program can send records of the same new dataset at the
                % same moment: both find no session of the folder, both make one, and the
                % database refuses the second as a duplicate. The folder's session is then
                % there, which is all this needed: it is read again and judged as one found
                % at the first look is. An error with no session of the folder behind it (an
                % outage, another refusal) is passed on as it is.
                T = table();
                try
                    T = be.sessions(struct("StorageRootId", rootId(1), "RelativePath", rel));
                catch
                end
                if height(T) == 0
                    rethrow(ME);
                end
                if given ~= "" && string(T.session_id(1)) ~= given
                    sid = given;
                    why = "The folder " + rel + " is session " + string(T.session_id(1)) + ...
                        " in the database, but its session file says " + given + ".";
                    return
                end
                sid = string(T.session_id(1));
                candidate = string(T.subject_id(1));
            end
            subject = candidate;
        end

        function id = performer(be, p, mine)
            %performer  The lab person of performer P; the connection's person for a record of this login (MINE).
            id = string(p.person_id);
            if id ~= ""; return; end
            if string(p.person_email) ~= ""
                T = be.persons(struct("Email", string(p.person_email)));
                if height(T) == 1; id = string(T.person_id(1)); return; end
            end
            if mine
                me = be.person();
                id = string(me.PersonId);
            end
        end

        function [outs, why] = outputs(items, roots, s)
            why = "";
            outs = struct("artifact_id", {}, "storage_root_id", {}, "relative_path", {}, "checksum", {}, ...
                "size_bytes", {}, "role", {}, "format", {}, "attributes_json", {}, "replaces", {});
            for k = 1:numel(items)
                it = items(k);
                root = it.root; rel = it.rel;
                if root == ""
                    [root, rel] = labclient.Roots.locate(it.path, s);   % a root mapped since it was captured
                end
                if root == ""
                    why = "Output " + it.path + " is not under a storage root mapped here: map its root in the Database window.";
                    return
                end
                rid = roots.root_id(string(roots.name) == root);
                if isempty(rid)
                    why = "The storage root " + root + " is not in the database: register it in the Database window.";
                    return
                end
                bad = labclient.Roots.pathProblem(rel);
                if bad ~= ""
                    why = "Output " + it.path + " cannot be recorded: " + bad + ".";
                    return
                end
                outs(end + 1) = struct("artifact_id", it.artifact_id, "storage_root_id", double(rid(1)), ...
                    "relative_path", rel, "checksum", it.sha256, "size_bytes", it.bytes, "role", it.role, ...
                    "format", it.format, "attributes_json", it.attributes_json, "replaces", it.replaces); %#ok<AGROW>
            end
        end

        function [ins, unresolved] = inputs(be, items, roots, s)
            %inputs  The inputs the database can be told of, and those this computer cannot name.
            ins = struct("artifact_id", {}, "role", {});
            unresolved = struct("path", {}, "root", {}, "rel", {}, "bytes", {}, "mtime", {}, "role", {});
            for k = 1:numel(items)
                it = items(k);
                id = it.artifact_id;
                if id == ""; id = labclient.Sync.artifactAt(be, it, roots, s); end
                if id == ""
                    unresolved(end + 1) = struct("path", it.path, "root", it.root, "rel", it.rel, ...
                        "bytes", it.bytes, "mtime", it.mtime, "role", it.role); %#ok<AGROW>
                elseif ~any(string({ins.artifact_id}) == id)
                    ins(end + 1) = struct("artifact_id", id, "role", it.role); %#ok<AGROW>
                end
            end
        end

        function [state, reason] = classify(ME)
            %classify  What a failure means: try again later, hold for a person, or failed.
            %   Tried again later: the server out of reach or not answering, a
            %   broken connection, the database starting up (SQLSTATE 57P03),
            %   and what makes the record's transaction run again
            %   (stepsAside: a deadlock, a serialization failure, a statement
            %   cancelled). Which of these a failure is, is decided by what
            %   kind of error it is (kindOf), before any word of its message:
            %   a statement the database refused fails with its reason
            %   whatever words its message echoes (a value "lost connection
            %   to headstage" in a refused row is not a lost connection).
            id = string(ME.identifier);
            msg = string(ME.message);
            if any(labclient.Sync.kindOf(ME) == ["outage" "aside"])
                state = "pending";
                reason = "will try again: " + msg;
            elseif id == "CarasLabDB:idConflict"
                state = "held";
                reason = "Conflict: " + msg;
            elseif id == "CarasLabDB:colonyInMasterLog"
                state = "held";   % nothing a program records is; until cut-over, a person's to enter elsewhere
                reason = msg;
            else
                state = "failed";
                reason = msg;
            end
        end

        function tf = stepsAside(ME)
            %stepsAside  True for a failure of this record's transaction that the database answered with, to run again later.
            %   A deadlock (SQLSTATE 40P01), a serialization failure (40001) and
            %   a statement cancelled (57014: a statement timeout; 55P03: a
            %   lock timeout). The
            %   connection is fine and the server answers: such a record steps
            %   aside (sendClaimed), so one that fails so every time does not
            %   keep the records behind it waiting. A server out of reach, or
            %   a connection that broke, is not this: nothing is reordered for
            %   it. Nor is CarasLabDB:transactionInterrupted, which says only
            %   that a statement failed under the transaction, a lost
            %   connection among the reasons: it keeps its place and the
            %   connection is opened again, as a toolbox's own tests of a
            %   commit whose answer was lost expect.
            tf = labclient.Sync.kindOf(ME) == "aside";
        end

        function k = kindOf(ME)
            %kindOf  What kind of failure ME is: "outage", "aside", "refused" or "" (none of them known).
            %   Decided by what the error is, and by the words of its message
            %   only where nothing else says:
            %     1. its identifier: ...:Unreachable and the identifiers of
            %        Transient (CarasLabDB:transactionInterrupted,
            %        CarasLabDB:connectionFailed) are an "outage" -- the
            %        record keeps its place and the connection is opened again;
            %     2. its SQLSTATE (sqlState), when it carries one: 40P01,
            %        40001, 57014 and 55P03 step "aside"; class 08 (the
            %        connection), 57P01, 57P02 and 57P03 (the server shutting
            %        down or starting up) are an "outage"; any other code is
            %        the database's refusal of a statement, "refused";
            %     3. any other CarasLabDB: identifier (the class's own check,
            %        or its name for a refusal of the database's:
            %        CarasLabDB:invalidValue, idConflict, fileWithdrawn,
            %        colonyInMasterLog) and
            %        labclient:Refused: "refused";
            %     4. the severity the server's message carries: FATAL or PANIC
            %        ended the session, an "outage"; ERROR answered a
            %        statement -- "aside" when its first line begins as a
            %        deadlock, a serialization failure or a cancelled
            %        statement does, else "refused";
            %     5. nothing of the above (a driver's own message, with no
            %        code and no severity): the words. "deadlock detected",
            %        "could not serialize access" and "canceling statement"
            %        step "aside"; "timeout", "timed out", "connection" and
            %        "the database system is starting up" are an "outage".
            %   So a word that a refused statement echoes from a value (in
            %   its message or its DETAIL) decides nothing: a refusal is
            %   never tried again for ever as if the server were away.
            id = string(ME.identifier);
            msg = string(ME.message);
            low = lower(msg);
            asideWords = ["deadlock detected", "could not serialize access", "canceling statement"];
            k = "";
            if endsWith(id, ":Unreachable") || any(id == labclient.Sync.Transient)
                k = "outage";
                return
            end
            code = labclient.Sync.sqlState(ME);
            if code ~= "" && ~isempty(regexp(char(code), '\d', 'once'))   % a SQLSTATE has a digit; a word does not
                if any(code == ["40P01" "40001" "57014" "55P03"])
                    k = "aside";
                elseif startsWith(code, "08") || any(code == ["57P01" "57P02" "57P03"])
                    k = "outage";
                else
                    k = "refused";
                end
                return
            end
            if startsWith(id, "CarasLabDB:") || id == "labclient:Refused"
                k = "refused";
                return
            end
            tok = regexp(char(msg), '(?<![A-Za-z])(ERROR|FATAL|PANIC):\s*([^\r\n]*)', 'tokens', 'once');
            if ~isempty(tok)
                if string(tok{1}) ~= "ERROR"
                    k = "outage";
                elseif startsWith(lower(string(tok{2})), asideWords)
                    k = "aside";
                else
                    k = "refused";
                end
                return
            end
            if contains(low, asideWords)
                k = "aside";
            elseif contains(low, ["timeout", "timed out", "connection", "the database system is starting up"])
                k = "outage";
            end
        end

        function code = sqlState(ME)
            %sqlState  The SQLSTATE an error carries, as five characters ("" when it carries none that can be read).
            %   Read from the end of its identifier (...:40P01) or from its
            %   message ("SQLSTATE 40P01", "SQL state: 40P01"). kindOf
            %   decides by it before any word of the message.
            code = "";
            id = char(string(ME.identifier));
            tok = regexp(id, ':([0-9A-Z]{5})$', 'tokens', 'once');
            if isempty(tok)
                tok = regexp(char(string(ME.message)), 'sql\s*state\W{0,3}([0-9a-z]{5})(?![0-9a-z])', ...
                    'tokens', 'once', 'ignorecase');
            end
            if ~isempty(tok); code = upper(string(tok{1})); end
        end

        function t = parseTime(txt)
            %parseTime  Zoned text (labclient.Bundles.timeText) as a datetime in UTC (NaT for "").
            txt = string(txt);
            if txt == ""
                t = NaT("TimeZone", "UTC");
                return
            end
            if ~labclient.Bundles.isTimeText(txt)
                % refused, not guessed at: datetime would read "today" or "yesterday" as a date
                error("labclient:Sync:Time", "'%s' is not a time written as labclient.Bundles.timeText writes one.", txt);
            end
            t = datetime(txt, "InputFormat", labclient.Bundles.TimeFormat, "TimeZone", "UTC");
        end

        function txt = addMember(json, name, valueJson)
            %addMember  The JSON object text JSON with member NAME (JSON text VALUEJSON) added, the rest as it was.
            json = strtrim(string(json));
            if ~startsWith(json, "{") || ~endsWith(json, "}")
                error("labclient:Sync:Json", "Not a JSON object: %s", json);
            end
            body = strtrim(extractBetween(json, 2, strlength(json) - 1));
            member = string(jsonencode(char(name))) + ":" + valueJson;
            if body == ""
                txt = "{" + member + "}";
            else
                txt = "{" + body + "," + member + "}";
            end
        end
    end
end
