classdef LabClientTests < matlab.unittest.TestCase
%LABCLIENTTESTS Tests of the shared lab database client, the +labclient package.
%
%   results = runtests("tests/matlab/LabClientTests.m")
%
%   Everything runs against labclient.FakeBackend, in a temporary preference
%   store (labclient.Prefs), a fake password vault, a temporary client folder
%   and no sending timer: no server, no Database Toolbox, nothing of the
%   user's touched.
%
%   Covered: the preference store; labclient.Settings, Secrets, Roots and DB
%   (state, the growing pause while offline, Force); the Database window and
%   the lamp; the SHA-256 vectors; labclient.Bundles (zoned times, ids, the
%   golden bundle testdata/bundle_event_v2.json, its tool a member of the
%   bundle); labclient.Outbox (put and its replacement of a record not
%   sent yet, claims only one process can win, a claim taken back and the old
%   owner left without a claim, stale claims, with or without a heartbeat,
%   given back with their flags); labclient.Hasher; sending
%   (labclient.Sync): an event of no dataset naming its subject, held for a
%   subject the database does not have and re-targeted to another, husbandry
%   events, JSON detail and unresolved inputs sent as captured, a time left
%   empty, a replacement file registered beside the one it replaces (also
%   when it names a version replaced before, and when a later save was sent
%   first), a copy that overwrote a file finished when sent again, a record
%   recorded as a copy of a file already in the database whichever of two
%   tools sent it first (all its files and inputs kept; held when that
%   event is withdrawn or another subject's); one outbox per tool (two tools
%   in one MATLAB stay apart, an unregistered tool's records are not touched
%   or counted, a record of an unknown format is left where it is, a second
%   MATLAB of one program shares the claim protocol, an edges record has the
%   tool of its record); a record whose files carry no ids sent
%   again (never a copy of itself); a record whose transaction fails for now
%   (a deadlock) stepping aside for the others; an edge refused for another
%   reason than a missing file failing its record; a deletion sent again
%   recorded once; a hash of a replaced capture never taken; a path's case
%   kept for what is not on disk; a record the database would refuse
%   (labclient.Bundles.problems) kept held with its reason, and the fake
%   refusing what the database refuses; a write cut short by a full disk
%   leaving the record that was there, and a damaged file shown as needing a
%   person; records waiting for their files holding up none that are new,
%   tried again in turn and held after WaitLimit; records sent never read
%   again; no window opened by the timer; the interface's version
%   (labclient.Api); labclient.SubjectCache; work two programs record
%   (Bundles.event WorkKey=, Bundles.isWorkKey): a record without a key the
%   record it always was, a key that is none holding its record, the second
%   record of a work making no second event and what it names beyond the
%   first added to that event, a work whose event is another subject's or
%   retracted failing its record.
%
%   See also LABSCRATCHDB, CLIENTAPITESTS.

    properties (Constant)
        Tool = "tstool"            % the tool of the records most tests make (registered, with no hooks)
        At = "2026-07-02T10:00:00.000000-04:00"   % when the sessions of most tests happened: records of the same bytes agree on it
        DatasetTool = "tool_x"     % the tool of the records about a dataset folder (registered with hooks by registerTool)
    end

    properties (Access = private)
        Fake
        Restore = {}
        Top = ""
        Calls                      % containers.Map: what the fake tool's hooks were asked
        Sessions                   % containers.Map: the fake tool's session files
    end

    methods (TestMethodSetup)
        function isolate(tc)
            tc.Restore = {labclient.Prefs.useTemporary(), labclient.Secrets.useFake(), ...
                labclient.DB.useTemporary(), labclient.Sync.useManual()};
            tc.Fake = labclient.FakeBackend();
            tc.Fake.Roots = table(1, "nas", "the lab's NAS", 'VariableNames', {'root_id', 'name', 'description'});
            tc.Fake.Subjects = table(["SUBJ-1"; "SUBJ-2"], ["P1"; "P1"], ["mus_musculus"; "mus_musculus"], ["F"; "M"], ...
                'VariableNames', {'subject_id', 'project_id', 'species_code', 'sex'});
            fake = tc.Fake;
            tc.Restore{end + 1} = labclient.DB.useBackend(@() fake);
            tc.Top = string(tempname);
            mkdir(tc.Top);
            s = labclient.Settings.defaults();
            s.Enabled = true;
            s.Server = "labdb.test";
            s.Username = "jdoe";
            s.Roots = struct("Name", "nas", "Path", tc.Top);
            labclient.Settings.save(s);
            labclient.Secrets.setFake(labclient.Settings.load(), fake.Password);
            tc.Calls = containers.Map('KeyType', 'char', 'ValueType', 'any');
            tc.Sessions = containers.Map('KeyType', 'char', 'ValueType', 'any');
            tc.addTeardown(@() tc.cleanUp());
            labclient.Sync.registerTool(LabClientTests.Tool);
        end
    end

    methods (Access = private)
        function cleanUp(tc)
            for tool = labclient.Sync.tools()
                labclient.Sync.unregisterTool(tool);
            end
            for k = numel(tc.Restore):-1:1
                tc.Restore{k} = [];
            end
            if isfolder(tc.Top); rmdir(tc.Top, "s"); end
        end

        function f = file(tc, rel, bytes)
            %file  A file under the mapped root with these bytes; its full path.
            f = string(fullfile(tc.Top, rel));
            if ~isfolder(fileparts(f)); mkdir(fileparts(f)); end
            fid = fopen(f, "w");
            fwrite(fid, bytes, "uint8");
            fclose(fid);
        end

        function registerTool(tc, name)
            %registerTool  A fake program's tool: its session files are entries of a map, every hook call counted.
            arguments
                tc
                name (1,1) string
            end
            S = tc.Sessions; C = tc.Calls;
            labclient.Sync.registerTool(name, struct( ...
                "readSession", @(folder, nm) LabClientTests.readFake(S, C, folder, nm), ...
                "copyOfSession", @(folder, nm, sid, kind, ev) LabClientTests.copyFake(S, C, folder, nm, sid, kind, ev), ...
                "assignSubject", @(folder, nm, subj) LabClientTests.assignFake(S, C, folder, nm, subj)));
        end

        function ids = edgesRecords(tc, state) %#ok<INUSL>
            %edgesRecords  The ids of the edges records in the outbox, in STATE ("" for every state).
            arguments
                tc
                state (1,1) string = ""
            end
            T = labclient.Outbox.list(State=state);
            ids = T.id(T.type == "edges");
        end

        function n = called(tc, hook)
            n = 0;
            if isKey(tc.Calls, char(hook)); n = tc.Calls(char(hook)); end
        end

        function ds = datasetBlock(tc, name, subject)
            folder = string(fullfile(tc.Top, subject, name));
            if ~isfolder(folder); mkdir(folder); end
            ds = struct("name", name, "folder", folder, "session_id", "", "subject_folder_id", subject, ...
                "recording_start", "");
        end

        function b = record(tc, f, opts)
            %record  A sealed behavior record of file F (raw): of no dataset naming a subject, or of a dataset.
            arguments
                tc
                f (1,1) string
                opts.Subject (1,1) string = ""
                opts.Dataset (1,1) struct = labclient.Bundles.noDataset()
                opts.Type (1,1) string = "behavior"
                opts.Id (1,1) string = ""
                opts.Notes (1,1) string = ""
                opts.At (1,1) string = LabClientTests.At
                opts.Detail (1,1) struct = struct("task", "detect", "trials_completed", 12)
                opts.Tool (1,1) string = ""     % default: the tool of datasets for a dataset record, else Tool
            end %#ok<INUSL>
            tool = opts.Tool;
            if tool == ""
                tool = LabClientTests.Tool;
                if string(opts.Dataset.folder) ~= ""; tool = LabClientTests.DatasetTool; end
            end
            id = opts.Id;
            if id == ""; id = labclient.Bundles.newId(); end
            it = labclient.Bundles.item(f, Role="raw", Kind="session", ArtifactId=labclient.Bundles.newId(), ...
                Sha256=labclient.fileSha256(f), Root="nas", Rel=string(strrep(extractAfter(f, strlength(tc.Top) + 1), "\", "/")));
            b = labclient.Bundles.event(Tool=tool, EventId=id, EventType=opts.Type, OccurredAt=opts.At, ...
                Detail=opts.Detail, Attributes=struct("rig", "r1"), ...
                Outputs=it, SubjectId=opts.Subject, Dataset=opts.Dataset, Notes=opts.Notes);
            b = labclient.Bundles.seal(b);
        end

        function b = recording(tc, f, name, subject)
            %recording  A sealed recording record of dataset NAME of SUBJECT, with file F as its raw file.
            %   A recording is a dataset's: the database refuses one without a
            %   session. The dataset's tool must be registered (registerTool).
            it = labclient.Bundles.item(f, Role="raw", Kind="raw", ArtifactId=labclient.Bundles.newId(), ...
                Sha256=labclient.fileSha256(f), Root="nas", Rel=string(strrep(extractAfter(f, strlength(tc.Top) + 1), "\", "/")));
            b = labclient.Bundles.seal(labclient.Bundles.event(Tool=LabClientTests.DatasetTool, EventId=labclient.Bundles.newId(), ...
                EventType="recording", OccurredAt=LabClientTests.At, ...
                Detail=struct("modality", "ephys", "n_channels", 64), Dataset=tc.datasetBlock(name, subject), Outputs=it));
        end

        function [b, fileId] = worked(tc, rel, bytes, opts)
            %worked  A sealed analysis record of no dataset that wrote the file REL (BYTES), its id FILEID, naming its work.
            %   WorkKey "" (the default) is a record that names no work.
            arguments
                tc
                rel (1,1) string
                bytes
                opts.WorkKey (1,1) string = ""
                opts.Subject (1,1) string = "SUBJ-1"
                opts.Tool (1,1) string = LabClientTests.Tool
                opts.Inputs struct = labclient.Bundles.noItems()
                opts.Client (1,1) string = "first"
            end
            f = tc.file(rel, bytes);
            fileId = labclient.Bundles.newId();
            it = labclient.Bundles.item(f, Role="derived", Kind="sorting", ArtifactId=fileId, ...
                Sha256=labclient.fileSha256(f), Root="nas", Rel=rel);
            b = labclient.Bundles.seal(labclient.Bundles.event(Tool=opts.Tool, EventId=labclient.Bundles.newId(), ...
                EventType="analysis", OccurredAt=LabClientTests.At, ...
                Detail=struct("pipeline_name", "review", "status", "succeeded"), ...
                Attributes=struct("client", opts.Client), Inputs=opts.Inputs, Outputs=it, ...
                SubjectId=opts.Subject, WorkKey=opts.WorkKey));
        end

        function b = lateInput(tc, ev, rel)
            %lateInput  An edges record: event record EV read the file REL, by an id nothing in the database has.
            b = labclient.Bundles.edges(Tool=LabClientTests.Tool, EventId=ev.bundle_id, Inputs=labclient.Bundles.item( ...
                fullfile(tc.Top, rel), Role="raw", ArtifactId=labclient.Bundles.newId()));
        end

        function correct(tc, old, new)
            %correct  Event NEW corrects event OLD in the fake, as lab.fn_supersede_event: each file of OLD gets a new row, NEW's, that supersedes it.
            fake = tc.Fake;
            fake.Superseded = [fake.Superseded; table(string(old), string(new), ...
                'VariableNames', {'event_id', 'superseded_by'})];
            A = fake.Artifacts(fake.Artifacts.produced_by_event_id == string(old), :);
            for k = 1:height(A)
                row = A(k, :);
                row.artifact_id = string(labclient.Bundles.newId());
                row.produced_by_event_id = string(new);
                fake.Artifacts = [fake.Artifacts; row];
                fake.SupersededArtifacts = [fake.SupersededArtifacts; table(A.artifact_id(k), row.artifact_id, ...
                    'VariableNames', {'artifact_id', 'superseded_by'})];
            end
        end

        function editNote(tc, id, name, value) %#ok<INUSL>
            %editNote  Set member NAME of the note of pending record ID to VALUE (text): what time alone would do.
            f = fullfile(labclient.Outbox.root(LabClientTests.Tool), "pending", id + ".note.json");
            n = jsondecode(fileread(f));
            n.(name) = char(value);
            fid = fopen(f, "w"); fwrite(fid, jsonencode(n)); fclose(fid);
        end

        function [fb, id] = savedAgain(tc, ev, rel, bytes, replaces, at)
            %savedAgain  A sealed files record: new BYTES at REL, a file of event record EV in place of REPLACES, captured at AT.
            f = tc.file(rel, bytes);
            id = labclient.Bundles.newId();
            it = labclient.Bundles.item(f, Role="raw", Kind="session", ArtifactId=id, Root="nas", Rel=rel, ...
                Sha256=labclient.fileSha256(f), Replaces=replaces);
            fb = labclient.Bundles.files(Tool=LabClientTests.Tool, EventId=ev.bundle_id, Outputs=it);
            fb.captured_at = labclient.Bundles.timeText(at);   % the order of the captures is the test's to set (not in the digest)
        end

        function b = golden(~, tool)
            if nargin < 2; tool = "my_program"; end
            out = labclient.Bundles.item("/data/nas/G-1/s1/s1_spikes.mat", Role="spikes", Kind="threshold_spikes", ...
                ArtifactId="11111111-1111-4111-8111-111111111111", Root="nas", Rel="G-1/s1/s1_spikes.mat", ...
                Sha256=string(repmat('a', 1, 64)), ...
                Snapshot=struct("bytes", 1234, "mtime", "2026-07-02T14:30:00.000-04:00"));
            in = labclient.Bundles.item("/data/nas/G-1/s1/amplifier.dat", Role="raw", Kind="raw", ...
                Root="nas", Rel="G-1/s1/amplifier.dat", ...
                Snapshot=struct("bytes", 5000000000, "mtime", "2026-07-02T14:12:10.000-04:00"));
            detail = struct("pipeline_name", "my_program/spikes", "code_version", "abc1234", ...
                "parameters_json", '{"file":"s1_spikes.mat"}', "environment_json", "{}", ...
                "started_at", "2026-07-02T14:29:00.000000-04:00", ...
                "finished_at", "2026-07-02T14:30:00.000000-04:00", "status", "succeeded");
            ds = struct("name", "s1", "folder", "/data/nas/G-1/s1", ...
                "session_id", "33333333-3333-4333-8333-333333333333", "subject_folder_id", "G-1", ...
                "recording_start", "2026-07-02T14:12:10.000000-04:00");
            by = struct("host", "RIG2", "os_user", "jdoe", "db_username", "jdoe", "person_id", "", ...
                "person_email", "");
            b = labclient.Bundles.event(Tool=tool, EventId="22222222-2222-4222-8222-222222222222", EventType="analysis", ...
                OccurredAt="2026-07-02T14:29:00.000000-04:00", Detail=detail, ...
                Attributes=struct("step", "spikes"), Dataset=ds, Inputs=in, Outputs=out, ...
                CapturedAt="2026-07-02T14:30:01.000000-04:00", CapturedBy=by);
        end
    end

    methods (Static, Access = private)
        function ses = readFake(S, C, folder, nm)
            LabClientTests.count(C, "readSession");
            key = char(string(folder) + "|" + string(nm));
            if isKey(S, key)
                ses = S(key);
            else
                ses = struct("session_id", "", "subject_id", "", "recording_event_id", "");
            end
        end

        function copyFake(S, C, folder, nm, sid, kind, ev) %#ok<INUSD>
            LabClientTests.count(C, "copyOfSession");
            key = char(string(folder) + "|" + string(nm));
            ses = struct("session_id", string(sid), "subject_id", "", "recording_event_id", "");
            S(key) = ses;
        end

        function assignFake(S, C, folder, nm, subj)
            LabClientTests.count(C, "assignSubject");
            key = char(string(folder) + "|" + string(nm));
            ses = struct("session_id", "", "subject_id", string(subj), "recording_event_id", "");
            if isKey(S, key); ses = S(key); ses.subject_id = string(subj); end
            S(key) = ses;
        end

        function n = shortWrite(fid, bytes, only)
            %shortWrite  As fwrite on a full disk: a text that holds ONLY is written without its last 5 bytes, and the count says so.
            if contains(char(bytes), only); bytes = bytes(1:end - 5); end
            n = fwrite(fid, bytes, "uint8");
        end

        function txt = countedRead(C, file)
            %countedRead  fileread, counting the files read of the "done" folders ("done") and all others ("other").
            [~, state] = fileparts(string(fileparts(file)));
            name = "other";
            if state == "done"; name = "done"; end
            LabClientTests.count(C, name);
            txt = fileread(file);
        end

        function count(C, name)
            n = 0;
            if isKey(C, char(name)); n = C(char(name)); end
            C(char(name)) = n + 1;
        end
    end

    methods (Test)
        % ---- preferences, settings, vault, roots, connection ----------------------------------------

        function prefsStoreAndNeverCreates(tc)
            tc.verifyFalse(labclient.Prefs.ispref("X"));
            tc.verifyError(@() labclient.Prefs.getpref("X"), "labclient:Prefs:NoPreference");
            labclient.Prefs.setpref("X", struct("a", 1));
            tc.verifyTrue(labclient.Prefs.ispref("X"));
            tc.verifyEqual(labclient.Prefs.getpref("X").a, 1);
            labclient.Prefs.rmpref("X");
            tc.verifyFalse(labclient.Prefs.ispref("X"));
            labclient.Prefs.rmpref("X");   % not there: nothing happens
            tc.verifyNotEqual(labclient.Prefs.storeFile(), "", "tests keep it in a file");
            tc.verifyFalse(ispref(char(labclient.Prefs.Group), 'X'), "MATLAB's own preferences untouched");
        end

        function settingsRoundTrip(tc)
            labclient.Prefs.rmpref(labclient.Settings.Name);
            s = labclient.Settings.load();
            tc.verifyEqual(s, labclient.Settings.defaults(), "nothing saved: the defaults");
            tc.verifyFalse(labclient.Settings.isConfigured(s));
            s.Enabled = true;
            s.Server = "  labdb.example.edu ";
            s.Username = "jdoe";
            s.Roots = struct("Name", "nas-main", "Path", tempdir);
            s.ConnectTimeout = 0.5;
            labclient.Settings.save(s);
            t = labclient.Settings.load();
            tc.verifyEqual(t.Server, "labdb.example.edu", "trimmed");
            tc.verifyEqual(t.ConnectTimeout, 2, "libpq's smallest connect timeout");
            tc.verifyEqual(t.Roots.Name, "nas-main");
            tc.verifyTrue(labclient.Settings.isConfigured(t));

            bad = t; bad.Port = 70000;
            tc.verifyError(@() labclient.Settings.save(bad), "labclient:Settings:Invalid");
            bad = t; bad.LabTimeZone = "Mars/Olympus";
            tc.verifyError(@() labclient.Settings.save(bad), "labclient:Settings:Invalid");
            bad = t; bad.Roots = struct("Name", {"a", "a"}, "Path", {tempdir, tempdir});
            tc.verifyError(@() labclient.Settings.save(bad), "labclient:Settings:Invalid", "a root listed twice");
            bad = t; bad.PersonId = "not-a-uuid";
            tc.verifyError(@() labclient.Settings.save(bad), "labclient:Settings:Invalid");

            stored = labclient.Prefs.getpref(labclient.Settings.Name);
            stored.Port = "five";       % written by something else
            labclient.Prefs.setpref(labclient.Settings.Name, stored);
            tc.verifyEqual(labclient.Settings.load().Port, 5432, "a stored value of the wrong kind: the default");
            tc.verifyEqual(labclient.Settings.load().Server, "labdb.example.edu", "the other fields kept");
        end

        function fakeVault(tc)
            s = labclient.Settings.load();
            labclient.Secrets.remove(s);
            tc.verifyFalse(labclient.Secrets.has(s));
            tc.verifyError(@() labclient.Secrets.get(s), "labclient:Secrets:None");
            labclient.Secrets.setFake(s, "secret");
            tc.verifyTrue(labclient.Secrets.has(s));
            tc.verifyEqual(labclient.Secrets.get(s), "secret");
            tc.verifyEqual(labclient.Secrets.secretName(s), "CarasLabDB:jdoe@labdb.test:5432/lab");
            labclient.Secrets.remove(s);
            tc.verifyFalse(labclient.Secrets.has(s));
        end

        function rootsLocateAndResolve(tc)
            top = string(tempname);
            mkdir(fullfile(top, "nas", "G-1", "s1"));
            mkdir(fullfile(top, "nas", "inner"));
            tc.addTeardown(@() rmdir(top, "s"));
            s = labclient.Settings.defaults();
            s.Roots = struct("Name", {"nas", "inner"}, ...
                "Path", {fullfile(top, "nas"), fullfile(top, "nas", "inner")});
            file = string(fullfile(top, "nas", "G-1", "s1", "a.mat"));
            [root, rel, why] = labclient.Roots.locate(file, s);
            tc.verifyEqual([root, rel, why], ["nas", "G-1/s1/a.mat", ""]);
            [root, rel] = labclient.Roots.locate(string(fullfile(top, "nas", "inner", "b.mat")), s);
            tc.verifyEqual([root, rel], ["inner", "b.mat"], "the longest root wins");
            [root, ~, why] = labclient.Roots.locate(string(fullfile(tempdir, "elsewhere.mat")), s);
            tc.verifyEqual(root, "");
            tc.verifySubstring(why, "none of the mapped");
            [root, ~, why] = labclient.Roots.locate(string(fullfile(top, "nas")), s);
            tc.verifyEqual(root, "");
            tc.verifySubstring(why, "root folder itself");
            tc.verifyEqual(labclient.Roots.resolve("nas", "G-1/s1/a.mat", s), file);
            tc.verifyEqual(labclient.Roots.resolve("other", "a.mat", s), "");

            labclient.Roots.writeMarker(fullfile(top, "nas"), "nas-old", 7);   % a marker naming another root: refused
            [root, ~, why] = labclient.Roots.locate(file, s);
            tc.verifyEqual(root, "");
            tc.verifySubstring(why, "nas-old");
            labclient.Roots.writeMarker(fullfile(top, "nas"), "nas", 7);
            tc.verifyEqual(labclient.Roots.locate(file, s), "nas", "its own marker: accepted");
        end

        function rootsLocateKeepsTheCaseOfWhatIsNotOnDisk(tc)
            % the database compares paths with their case: a file (or folder) that is not on disk
            % (any more) is cut from the path as it was given, never lower-cased
            top = string(tempname);
            mkdir(fullfile(top, "nas", "Rig"));
            tc.addTeardown(@() rmdir(top, "s"));
            s = labclient.Settings.defaults();
            s.Roots = struct("Name", "nas", "Path", fullfile(top, "nas"));
            [root, rel, why] = labclient.Roots.locate(string(fullfile(top, "nas", "Rig", "Session1.mat")), s);
            tc.verifyEqual([root, rel, why], ["nas", "Rig/Session1.mat", ""], "a file that is not there keeps its case");
            [~, rel] = labclient.Roots.locate(string(fullfile(top, "nas", "Gone", "Sub", "A.mat")), s);
            tc.verifyEqual(rel, "Gone/Sub/A.mat", "and so do folders that are not");
            [~, rel] = labclient.Roots.locate(string(fullfile(top, "nas", "Rig", "Late")) + filesep, s);
            tc.verifyEqual(rel, "Rig/Late", "a trailing separator: the same path");
            if labclient.caseBlind()
                % Windows and macOS: what is on disk is spelled as it is there, the rest as
                % given; the root's folder may be written in any case
                [~, rel] = labclient.Roots.locate(string(fullfile(top, "nas", "rig", "Session1.mat")), s);
                tc.verifyEqual(rel, "Rig/Session1.mat");
                s.Roots.Path = upper(string(fullfile(top, "nas")));
                [root, rel] = labclient.Roots.locate(string(fullfile(top, "nas", "Rig", "Session1.mat")), s);
                tc.verifyEqual([root, rel], ["nas", "Rig/Session1.mat"]);
            else
                % Linux: another spelling is another path, kept as given
                [~, rel] = labclient.Roots.locate(string(fullfile(top, "nas", "rig", "Session1.mat")), s);
                tc.verifyEqual(rel, "rig/Session1.mat");
                s.Roots.Path = upper(string(fullfile(top, "nas")));
                root = labclient.Roots.locate(string(fullfile(top, "nas", "Rig", "Session1.mat")), s);
                tc.verifyEqual(root, "", "the root's folder in other letters is another folder");
            end
        end

        function pathsIgnoreCaseOnWindowsAndMacOS(tc)
            tc.verifyEqual(labclient.caseBlind(), ispc || ismac);
            k = labclient.pathKey(["A\B/" "a/b"]);
            if labclient.caseBlind()
                tc.verifyEqual(k, ["a/b" "a/b"], "one key for two spellings");
            else
                tc.verifyEqual(k, ["A/B" "a/b"], "two keys");
            end
        end

        function theClientFolderFollowsEachPlatform(tc)
            env = struct("LOCALAPPDATA", "C:\Users\jdoe\AppData\Local\", "HOME", "/Users/jdoe/", ...
                "XDG_DATA_HOME", "");
            tc.verifyEqual(labclient.DB.folderFor("windows", env), "C:\Users\jdoe\AppData\Local\caraslabdb\client");
            tc.verifyEqual(labclient.DB.folderFor("mac", env), "/Users/jdoe/Library/Application Support/caraslabdb/client");
            tc.verifyEqual(labclient.DB.folderFor("linux", env), "/Users/jdoe/.local/share/caraslabdb/client");
            env.XDG_DATA_HOME = "/data/jdoe/share";
            tc.verifyEqual(labclient.DB.folderFor("linux", env), "/data/jdoe/share/caraslabdb/client", "XDG_DATA_HOME first");
            env.XDG_DATA_HOME = "relative/share";
            tc.verifyEqual(labclient.DB.folderFor("linux", env), "/Users/jdoe/.local/share/caraslabdb/client", ...
                "a relative XDG_DATA_HOME is not used");
            none = struct("LOCALAPPDATA", "", "HOME", "", "XDG_DATA_HOME", "");
            for platform = ["windows" "mac" "linux"]
                tc.verifyEqual(labclient.DB.folderFor(platform, none), "", platform + ": nothing given");
                tc.verifyEqual(labclient.DB.folderFor(platform, struct()), "", platform + ": no variable at all");
            end
            tc.verifyEqual(labclient.DB.folderFor("windows", struct("HOME", "/Users/jdoe")), "", "Windows asks LOCALAPPDATA only");
        end

        function thisComputerHasAName(tc)
            h = labclient.Bundles.host();
            tc.verifyClass(h, "string");
            tc.verifyTrue(isscalar(h) && strlength(h) > 0, "the host a record names");
            tc.verifyEqual(labclient.Bundles.capturedBy().host, h);
        end

        function offUntilSetUp(tc)
            s = labclient.Settings.load();
            s.Enabled = false;
            labclient.Settings.save(s);
            labclient.DB.disconnect();
            tc.verifyEmpty(labclient.DB.connect());
            tc.verifyEqual(labclient.DB.status().State, "off");
            tc.verifySubstring(labclient.DB.status().Message, "turned off");
            tc.verifyEmpty(tc.Fake.Calls, "nothing is tried while the database is off");
            tc.verifyFalse(labclient.Sync.enabled());
            tc.verifyEqual(labclient.Sync.flush().message, "The lab database is turned off on this computer.");
        end

        function connectsAndReportsState(tc)
            b = labclient.DB.connect();
            tc.verifyNotEmpty(b);
            tc.verifyEqual(labclient.DB.status().State, "connected");
            tc.verifyFalse(isnat(labclient.DB.status().Since));
            tc.verifyEqual(tc.Fake.Calls(1:2), ["probe"; "open"], "probed before opening");
            tc.verifyEqual(b.person().PersonId, tc.Fake.PersonId);
            n = tc.Fake.Opens;
            labclient.DB.connect();
            tc.verifyEqual(tc.Fake.Opens, n, "an open connection is reused");
            labclient.DB.disconnect();
            tc.verifyNotEqual(labclient.DB.status().State, "connected");
        end

        function offlineWaitsBeforeTryingAgain(tc)
            tc.Fake.Reachable = false;
            t0 = tic;
            tc.verifyEmpty(labclient.DB.connect());
            tc.verifyLessThan(toc(t0), 2, "an unreachable server costs no wait here");
            st = labclient.DB.status();
            tc.verifyEqual(st.State, "offline");
            tc.verifySubstring(st.Message, "keep working");
            tc.verifyGreaterThan(st.NextTry, datetime("now", "TimeZone", "local"));
            probes = nnz(tc.Fake.Calls == "probe");
            tc.verifyEmpty(labclient.DB.connect());
            tc.verifyEqual(nnz(tc.Fake.Calls == "probe"), probes, "no new try before NextTry");
            tc.Fake.Reachable = true;
            tc.verifyNotEmpty(labclient.DB.connect(Force=true), "Force tries at once");
            tc.verifyEqual(labclient.DB.status().State, "connected");
        end

        function attentionWhenSomethingHereIsWrong(tc)
            s = labclient.Settings.load();
            labclient.Secrets.remove(s);
            tc.verifyEmpty(labclient.DB.connect(Force=true));
            tc.verifyEqual(labclient.DB.status().State, "attention");
            tc.verifySubstring(labclient.DB.status().Message, "No password");
            labclient.Secrets.setFake(s, "wrong");
            tc.verifyEmpty(labclient.DB.connect(Force=true));
            tc.verifyEqual(labclient.DB.status().State, "attention");
            tc.verifySubstring(labclient.DB.status().Message, "refused");
        end

        function folderIsTemporary(tc)
            d = labclient.DB.folder();
            tc.verifyTrue(isfolder(d));
            tc.verifyEqual(d, string(getenv(labclient.DB.EnvVar)), "useTemporary's folder");
        end

        function manualSendingPutsTheTimerBack(tc)
            running = @() ~isempty(timerfindall("Name", "labclient.Sync"));
            tc.Restore(4) = [];                       % this test's own useManual ends: there was no timer before it
            tc.verifyFalse(running());
            labclient.Sync.start();
            tc.addTeardown(@() labclient.Sync.stop());
            tc.assertTrue(running());
            manual = labclient.Sync.useManual();
            tc.verifyFalse(running());
            busy = labclient.Sync.suspend();
            clear manual
            tc.verifyTrue(running(), "the timer that ran before runs again");
            tc.verifyTrue(labclient.Sync.suspended(), "a run that holds sending still does");
            clear busy
            tc.verifyFalse(labclient.Sync.suspended());
        end

        function panelSavesTestsAndMapsRoots(tc)
            s = labclient.Settings.load();
            p = labclient.Panel.open(Visible=false);
            tc.addTeardown(@() p.close());
            p.Ctl.Server.Value = 'labdb.other';
            tc.verifyTrue(p.save());
            tc.verifyEqual(labclient.Settings.load().Server, "labdb.other");
            p.Ctl.Server.Value = char(s.Server);
            p.testConnection();
            tc.verifyEqual(labclient.DB.status().State, "connected");
            tc.verifyEqual(labclient.Settings.load().PersonId, tc.Fake.PersonId, "the person id is kept");

            folder = string(tempname);
            mkdir(folder);
            tc.addTeardown(@() rmdir(folder, "s"));
            labclient.Roots.writeMarker(folder, "someone-else", 3);
            p.addRoot("ws-test-d", folder);
            tc.verifyFalse(any(string({p.Roots.Name}) == "ws-test-d"), "a folder marked as another root is refused");
            delete(fullfile(folder, labclient.Roots.MarkerFile));
            p.addRoot("ws-test-d", folder);
            tc.verifyTrue(any(string({p.Roots.Name}) == "ws-test-d"));
            p.registerRoot("ws-test-d");
            tc.verifyTrue(any(tc.Fake.Roots.name == "ws-test-d"), "registered in the database");
            tc.verifyTrue(isfile(fullfile(folder, labclient.Roots.MarkerFile)), "and its folder marked");
            tc.verifyTrue(p.save());
            tc.verifyTrue(any(string({labclient.Settings.load().Roots.Name}) == "ws-test-d"));
        end

        function lampFollowsTheState(tc)
            f = uifigure("Visible", "off");
            tc.addTeardown(@() delete(f));
            g = uigridlayout(f, [1 2]);
            labclient.DB.disconnect();
            lamp = labclient.Lamp(g, Row=1, Column=2, Parent=f);
            tc.verifySubstring(string(lamp.Button.Text), "Database: offline");
            labclient.DB.connect(Force=true);
            tc.verifySubstring(string(lamp.Button.Text), "Database: connected");
            tc.Fake.Reachable = false;
            labclient.DB.disconnect();
            labclient.DB.connect(Force=true);
            tc.verifySubstring(string(lamp.Button.Text), "Database: offline");
            tc.verifySubstring(string(lamp.Button.Tooltip), "out of reach");
            labclient.Outbox.put(tc.record(tc.file("l.mat", 1:9), Subject="SUBJ-1"));
            lamp.refresh();
            tc.verifySubstring(string(lamp.Button.Text), "1 to send");
        end

        function theInterfaceHasAVersion(tc)
            % what a toolbox asks before it uses the package (labclient.Api)
            tc.verifyEqual(exist("labclient.Api", "class"), 8);
            v = labclient.Api.Version;
            tc.verifyTrue(isnumeric(v) && isscalar(v) && v == fix(v) && v >= 3, "a whole number, 3 or later");
            [ok, why] = labclient.Api.atLeast(v);
            tc.verifyTrue(ok);
            tc.verifyEqual(why, "");
            tc.verifyTrue(labclient.Api.atLeast(1));
            [ok, why] = labclient.Api.atLeast(v + 1);
            tc.verifyFalse(ok, "a toolbox that needs a later version is told so");
            tc.verifySubstring(why, "version " + (v + 1));
            tc.verifySubstring(why, "Update the submodule external/CarasLabDB-client");
            tc.verifyGreaterThanOrEqual(v, 10, "this contract is version 10");
        end

        function theClientHasACodeVersion(tc)
            % two digits of the year and a capital letter, the same as the
            % file VERSION of the repository (tools/code_version.py)
            v = CarasLabDB.ClientVersion;
            tc.verifyClass(v, "string");
            tc.verifyTrue(isscalar(v) && ~isempty(regexp(v, "^[0-9]{2}[A-Z]$", "once")), ...
                "like 27A: " + v);
            file = fullfile(fileparts(fileparts(fileparts(mfilename("fullpath")))), "VERSION");
            tc.assumeTrue(isfile(file), "the tests run in a checkout of the repository");
            tc.verifyEqual(v, strtrim(string(fileread(file))));
        end

        % ---- SHA-256, bundles ---------------------------------------------------------------------

        function sha256KnownVectors(tc)
            tc.verifyEqual(labclient.fileSha256("", Text=true), ...
                "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855");
            tc.verifyEqual(labclient.fileSha256("abc", Text=true), ...
                "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
            f = tc.file("abc.txt", uint8('abc'));
            tc.verifyEqual(labclient.fileSha256(f), labclient.fileSha256("abc", Text=true), "a file and its bytes as text");
            tc.verifyError(@() labclient.fileSha256(fullfile(tc.Top, "none.bin")), "labclient:fileSha256:CannotRead");
        end

        function timesAndIds(tc)
            t = labclient.Bundles.timeText(datetime(2026, 7, 2, 14, 30, 0.5, "TimeZone", "America/New_York"));
            tc.verifyEqual(t, "2026-07-02T14:30:00.500000-04:00");
            tc.verifyEqual(labclient.Bundles.timeText(NaT("TimeZone", "UTC")), "");
            tc.verifyError(@() labclient.Bundles.timeText(datetime(2026, 7, 2)), "labclient:Bundles:Unzoned");
        end

        function idsAreV4AndLeaveTheGlobalStreamAlone(tc)
            state = rng;
            ids = strings(1, 200);
            for k = 1:200; ids(k) = labclient.Bundles.newId(); end
            tc.verifyEqual(rng, state, "MATLAB's global random stream is not touched");
            tc.verifyEqual(numel(unique(ids)), 200);
            tc.verifyTrue(all(~cellfun(@isempty, regexp(ids, ...
                '^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$', 'once'))));
        end

        function goldenBundleIsTheFormat(tc)
            golden = strtrim(string(fileread(fullfile(fileparts(mfilename("fullpath")), ...
                "testdata", "bundle_event_v2.json"))));
            b = labclient.Bundles.seal(tc.golden());
            txt = labclient.Bundles.encode(b);
            tc.verifyEqual(txt, golden, "labclient.Bundles.encode is the documented format, byte for byte. Got: " + txt);
            tc.verifyEqual(b.digest, labclient.fileSha256(labclient.Bundles.encodeRecord(b.record), Text=true));
            d = labclient.Bundles.decode(golden);
            tc.verifyEqual(labclient.Bundles.encode(d), golden, "decoded and encoded again: the same text");
            tc.verifyEqual(labclient.Bundles.seal(d).digest, b.digest, "the same digest from the file");
            tc.verifyEqual(d.record.outputs(1).bytes, 1234);
            tc.verifyEqual(d.record.inputs(1).bytes, 5000000000);
            tc.verifyEqual(d.record.subject_id, "", "written, empty");
            tc.verifyEqual(d.format, "caraslabdb-bundle/2");
            tc.verifyEqual(labclient.Bundles.toolOf(d), "my_program", "the tool is a member of the bundle itself");
            tc.verifySubstring(txt, '"format":"caraslabdb-bundle/2","tool":"my_program","bundle_id"');
            tc.verifyFalse(contains(extractAfter(txt, '"record"'), '"tool"'), "not in the record, nor its dataset block");
            tc.verifySubstring(txt, '"outputs":[{', "a list of one is still a list");
            u = tc.golden();
            u.record.outputs(1).sha256 = "";
            tc.verifyFalse(labclient.Bundles.isSealed(labclient.Bundles.seal(u)), "an output without its hash: not sealed");
        end

        function optionalMembersOnlyWhenGiven(tc)
            f = tc.file("o.mat", 1:5);
            b = tc.record(f, Subject="SUBJ-1");
            txt = labclient.Bundles.encode(b);
            tc.verifySubstring(txt, '"subject_id":"SUBJ-1"');
            tc.verifyEqual(labclient.Bundles.toolOf(b), LabClientTests.Tool);
            ds = tc.datasetBlock("n1", "SUBJ-1");
            b2 = tc.record(f, Dataset=ds);
            txt2 = labclient.Bundles.encode(b2);
            tc.verifySubstring(txt2, '"tool":"tool_x"');
            tc.verifySubstring(txt2, '"subject_id":""', "written, empty");
            tc.verifyEqual(labclient.Bundles.toolOf(labclient.Bundles.decode(txt2)), "tool_x");
            tc.verifyError(@() labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=labclient.Bundles.newId(), EventType="behavior", ...
                OccurredAt=labclient.Bundles.now(), Dataset=ds, SubjectId="SUBJ-2"), "labclient:Bundles:SubjectAndDataset");
        end

        function aRecordNamesItsWorkOnlyWhenGiven(tc)
            % Work another program may record too has a key (Bundles.event, WorkKey=). A record
            % without one is the record it always was: no member, the same text, the same digest.
            work = "curation:0b7e4c1a:2026-07-02T15:30:00.000+00:00";
            id = labclient.Bundles.newId();
            cap = "2026-07-02T14:30:01.000000-04:00";
            by = struct("host", "RIG2", "os_user", "jdoe", "db_username", "jdoe", "person_id", "", ...
                "person_email", "");
            plain = labclient.Bundles.seal(labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=id, ...
                EventType="analysis", OccurredAt=LabClientTests.At, Detail=struct("pipeline_name", "review"), ...
                SubjectId="SUBJ-1", CapturedAt=cap, CapturedBy=by));
            none = labclient.Bundles.seal(labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=id, ...
                EventType="analysis", OccurredAt=LabClientTests.At, Detail=struct("pipeline_name", "review"), ...
                SubjectId="SUBJ-1", CapturedAt=cap, CapturedBy=by, WorkKey=""));
            keyed = labclient.Bundles.seal(labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=id, ...
                EventType="analysis", OccurredAt=LabClientTests.At, Detail=struct("pipeline_name", "review"), ...
                SubjectId="SUBJ-1", CapturedAt=cap, CapturedBy=by, WorkKey=work));
            tc.verifyFalse(isfield(plain.record.event, "work_key"), "no key given: no member");
            tc.verifyFalse(isfield(none.record.event, "work_key"), "an empty key is no key");
            tc.verifyEqual(labclient.Bundles.encode(none), labclient.Bundles.encode(plain), ...
                "a record without a key has the text it always had");
            tc.verifyEqual(none.digest, plain.digest, "and the digest");
            tc.verifyFalse(contains(labclient.Bundles.encode(plain), "work_key"));

            tc.verifyEqual(keyed.record.event.work_key, work);
            tc.verifyEqual(string(fieldnames(keyed.record.event)).', ...
                [string(fieldnames(plain.record.event)).', "work_key"], "the event's last member");
            tc.verifyEqual(rmfield(keyed.record.event, "work_key"), plain.record.event, "nothing else of the event differs");
            tc.verifyNotEqual(keyed.digest, plain.digest, "the key is part of what the record says");
            tc.verifySubstring(labclient.Bundles.encode(keyed), sprintf('"work_key":"%s"', work));
            tc.verifyEmpty(labclient.Bundles.problems(keyed));

            % read back from its file it is text, and the record is the same record
            g = tc.golden();
            g.record.event.work_key = work;   % as Bundles.event adds it
            g = labclient.Bundles.seal(g);
            txt = labclient.Bundles.encode(g);
            d = labclient.Bundles.decode(txt);
            tc.verifyClass(d.record.event.work_key, "string");
            tc.verifyEqual(d.record.event.work_key, work);
            tc.verifyEqual(labclient.Bundles.encode(d), txt, "decoded and encoded again: the same text");
            tc.verifyEqual(labclient.Bundles.seal(d).digest, g.digest, "the same digest from the file");
            tc.verifyNotEqual(g.digest, labclient.Bundles.seal(tc.golden()).digest);
            % the golden bundle names no work: the format without a key is byte for byte what it was
            golden = string(fileread(fullfile(fileparts(mfilename("fullpath")), "testdata", "bundle_event_v2.json")));
            tc.verifyFalse(contains(golden, "work_key"));
        end

        function aWorkKeyIsPrintableAsciiWithoutASpace(tc)
            yes = {"a:b", 'curation:run-1', "!~", string(repmat('k', 1, 200)), ...
                "curation:0b7e4c1a-6c1b-4c1e-9d0e-3a1b2c3d4e01:2026-07-02T15:30:00.000+00:00"};
            for k = 1:numel(yes)
                tc.verifyTrue(labclient.Bundles.isWorkKey(yes{k}), "a key, case " + k);
            end
            no = {"", '', "two words", " lead", "trail ", string(repmat('k', 1, 201)), "caf" + char(233), ...
                "tab" + char(9) + "x", "line" + newline, string(missing), 7, ["a" "b"], {'a'}, [], ...
                struct("k", "a"), true};
            for k = 1:numel(no)
                tc.verifyFalse(labclient.Bundles.isWorkKey(no{k}), "no key, case " + k);
            end
        end

        % ---- the outbox ---------------------------------------------------------------------------

        function outboxStatesAndClaims(tc)
            b = labclient.Bundles.seal(tc.golden(LabClientTests.Tool));
            tc.verifyEqual(labclient.Outbox.put(b), "added");
            tc.verifyEqual(labclient.Outbox.put(b), "unchanged");
            c = labclient.Outbox.counts();
            tc.verifyEqual(c.pending, 1);
            [r, st] = labclient.Outbox.read(b.bundle_id);
            tc.verifyEqual(st, "pending");
            tc.verifyEqual(labclient.Bundles.encode(r), labclient.Bundles.encode(b));
            T = labclient.Outbox.list();
            tc.verifyEqual(T.id, b.bundle_id);
            tc.verifyTrue(T.sealed);

            claim = labclient.Outbox.claim(b.bundle_id);
            tc.verifyNotEmpty(claim);
            tc.verifyEmpty(labclient.Outbox.claim(b.bundle_id), "only one can win a claim");
            labclient.Outbox.finish(claim, "held", Reason="a subject to assign");
            T = labclient.Outbox.list(State="held");
            tc.verifyEqual(T.note, "a subject to assign");
            labclient.Outbox.move(b.bundle_id, "pending");
            claim = labclient.Outbox.claim(b.bundle_id);
            tc.verifyEqual(labclient.Outbox.recoverStale(MaxAge=60), 0, "a live claim is kept");
            pause(1.2);
            tc.verifyEqual(labclient.Outbox.recoverStale(MaxAge=1), 1, "a claim whose MATLAB stopped is given back");
            [~, st] = labclient.Outbox.read(b.bundle_id);
            tc.verifyEqual(st, "pending");
            claim = labclient.Outbox.claim(b.bundle_id);
            labclient.Outbox.finish(claim, "done");
            c = labclient.Outbox.counts();
            tc.verifyEqual([c.pending c.claimed c.held c.failed c.done], [0 0 0 0 1]);
        end

        function aClaimGivenBackIsNotTheOldOwnersAnymore(tc)
            % two processes over one outbox: the first stalls, the second takes its claim back and claims
            b = tc.record(tc.file("c.mat", 1:9), Subject="SUBJ-1");
            labclient.Outbox.put(b);
            id = b.bundle_id;
            c1 = labclient.Outbox.claim(id);
            pause(1.2);
            tc.verifyEqual(labclient.Outbox.recoverStale(MaxAge=1), 1);
            c2 = labclient.Outbox.claim(id);
            tc.verifyNotEmpty(c2);
            tc.verifyNotEqual(c1.claimed_at, c2.claimed_at);
            tc.verifyFalse(labclient.Outbox.finish(c1, "done"), "the old owner no longer holds it");
            tc.verifyEqual(labclient.Outbox.stateOf(id), "claimed", "and changed nothing");
            labclient.Outbox.heartbeat(c1);   % writes nothing either
            hb = jsondecode(fileread(fullfile(labclient.Outbox.root(LabClientTests.Tool), "claimed", id + ".claim.json")));
            tc.verifyEqual(string(hb.claimed_at), c2.claimed_at, "the claim file is still the new owner's");
            tc.verifyTrue(labclient.Outbox.finish(c2, "done"));
            tc.verifyEqual(labclient.Outbox.stateOf(id), "done");
        end

        function aClaimWithNoHeartbeatIsNobodysAndGoesBackWithItsFlags(tc)
            % a MATLAB that stopped between the rename and its heartbeat; what a person decided stays
            b = tc.record(tc.file("c3.mat", 1:9), Subject="SUBJ-1");
            labclient.Outbox.put(b);
            id = b.bundle_id;
            labclient.Outbox.move(id, "pending", Reason="released", Flags=labclient.Sync.OnBehalf);
            pause(1.2);   % the bundle file is older than MaxAge before it is claimed (a rename keeps its time)
            c = labclient.Outbox.claim(id);
            hbFile = fullfile(labclient.Outbox.root(LabClientTests.Tool), "claimed", id + ".claim.json");
            tc.assertTrue(labclient.Outbox.owns(c));
            delete(hbFile);
            tc.verifyFalse(labclient.Outbox.owns(c), "a claim with no heartbeat is nobody's");
            tc.verifyEqual(labclient.Outbox.recoverStale(MaxAge=1), 0, ...
                "aged from when it was first seen with no heartbeat, not by the bundle file's time");
            pause(1.2);
            tc.verifyEqual(labclient.Outbox.recoverStale(MaxAge=1), 1);
            tc.verifyEqual(labclient.Outbox.stateOf(id), "pending");
            tc.verifyTrue(any(labclient.Outbox.note(id, "pending").flags == labclient.Sync.OnBehalf), ...
                "the flags a person set go back with it");
            tc.verifyFalse(labclient.Outbox.finish(c, "done"), "its old owner ends nothing");
            tc.verifyEqual(labclient.Outbox.stateOf(id), "pending");

            % with a heartbeat that went stale: given back with its flags, the heartbeat with it
            c2 = labclient.Outbox.claim(id);
            pause(1.2);
            tc.verifyEqual(labclient.Outbox.recoverStale(MaxAge=1), 1);
            tc.verifyFalse(isfile(hbFile));
            tc.verifyTrue(any(labclient.Outbox.note(id, "pending").flags == labclient.Sync.OnBehalf));
            c3 = labclient.Outbox.claim(id);
            tc.verifyFalse(labclient.Outbox.owns(c2));
            tc.verifyTrue(labclient.Outbox.owns(c3), "the new owner's heartbeat is its own");
            tc.verifyTrue(labclient.Outbox.finish(c3, "done"));
        end

        function putReplacesARecordThatWasNotSentYet(tc)
            f = tc.file("p.mat", 1:9);
            b1 = tc.record(f, Subject="SUBJ-1", Notes="version 1");
            id = b1.bundle_id;
            tc.verifyEqual(labclient.Outbox.put(b1), "added");
            tc.verifyEqual(labclient.Outbox.put(b1), "unchanged");

            b2 = b1; b2.record.event.notes = "version 2"; b2.captured_at = labclient.Bundles.now();
            b2 = labclient.Bundles.seal(b2);
            tc.verifyEqual(labclient.Outbox.put(b2), "replaced");
            [r, st] = labclient.Outbox.read(id);
            tc.verifyEqual([st, r.record.event.notes], ["pending", "version 2"]);
            tc.verifySubstring(labclient.Outbox.note(id, "pending").reason, "replaced");
            tc.verifyEqual(labclient.Outbox.counts().pending, 1, "one record, not two");

            % held (with a flag) and failed ones are replaced too, back to pending with no flags
            labclient.Outbox.move(id, "held", Reason="a subject", Flags=labclient.Sync.NeedsSubject);
            b3 = b2; b3.record.event.notes = "version 3"; b3.captured_at = labclient.Bundles.now();
            b3 = labclient.Bundles.seal(b3);
            tc.verifyEqual(labclient.Outbox.put(b3), "replaced");
            tc.verifyEqual(labclient.Outbox.stateOf(id), "pending");
            tc.verifyEmpty(labclient.Outbox.note(id, "pending").flags);
            labclient.Outbox.move(id, "failed", Reason="refused");
            b4 = b3; b4.record.event.notes = "version 4"; b4.captured_at = labclient.Bundles.now();
            b4 = labclient.Bundles.seal(b4);
            tc.verifyEqual(labclient.Outbox.put(b4), "replaced");
            tc.verifyEqual(labclient.Outbox.read(id).record.event.notes, "version 4");

            % the hashes a replaced record had started do not stay
            d = fullfile(labclient.DB.folder(), "tools", LabClientTests.Tool, "hashing");
            mkdir(d);
            writelines("x", fullfile(d, id + "_1.job.json"));
            b5 = b4; b5.record.event.notes = "version 5"; b5.captured_at = labclient.Bundles.now();
            b5 = labclient.Bundles.seal(b5);
            labclient.Outbox.put(b5);
            tc.verifyFalse(isfile(fullfile(d, id + "_1.job.json")));

            % a hash taken of the old capture does not overwrite the new one
            tc.verifyFalse(labclient.Outbox.update(b4), "its capture was replaced");
            tc.verifyEqual(labclient.Outbox.read(id).record.event.notes, "version 5");

            % being sent now, sent, discarded: not replaced, and the caller is told
            claim = labclient.Outbox.claim(id);
            b6 = b5; b6.record.event.notes = "version 6"; b6.captured_at = labclient.Bundles.now();
            b6 = labclient.Bundles.seal(b6);
            tc.verifyError(@() labclient.Outbox.put(b6), "labclient:Outbox:Claimed");
            labclient.Outbox.finish(claim, "done");
            tc.verifyError(@() labclient.Outbox.put(b6), "labclient:Outbox:Sent");
            tc.verifyEqual(labclient.Outbox.put(b5), "unchanged", "the very record that was sent is no error");
            other = tc.record(tc.file("p2.mat", 1:3), Subject="SUBJ-1");
            labclient.Outbox.put(other);
            labclient.Outbox.move(other.bundle_id, "discarded", Reason="no");
            other.record.event.notes = "again";
            tc.verifyError(@() labclient.Outbox.put(other), "labclient:Outbox:Discarded");
        end

        function aWriteThatComesUpShortLeavesTheRecordThatWasThere(tc)
            % fwrite and fclose raise nothing on a full disk: the short file must never take the
            % place of the whole one, nor be called a record that was kept
            b1 = tc.record(tc.file("full.mat", 1:9), Subject="SUBJ-1", Notes="version 1");
            id = b1.bundle_id;
            full = labclient.DB.useFiles(Write=@(fid, bytes) LabClientTests.shortWrite(fid, bytes, '"captured_at"'));
            tc.verifyError(@() labclient.Outbox.put(b1), "labclient:writeJsonFile:CannotWrite");
            tc.verifyEqual(labclient.Outbox.stateOf(id), "", "not said to be kept, and nothing cut short is left");
            folder = fullfile(labclient.Outbox.root(LabClientTests.Tool), "pending");
            tc.verifyEmpty(dir(fullfile(folder, "*.partial")));
            clear full
            tc.assertEqual(labclient.Outbox.put(b1), "added");
            labclient.Outbox.move(id, "held", Reason="a subject", Flags=labclient.Sync.NeedsSubject);
            f = labclient.Outbox.file(id, "held", LabClientTests.Tool);
            before = string(fileread(f));

            b2 = b1; b2.record.event.notes = "version 2"; b2.captured_at = labclient.Bundles.now();
            b2 = labclient.Bundles.seal(b2);
            cases = { ...
                @(fid, bytes) LabClientTests.shortWrite(fid, bytes, '"captured_at"'), "the bundle"; ...
                @(fid, bytes) LabClientTests.shortWrite(fid, bytes, '"claimed_at"'), "the claim's heartbeat"; ...
                @(fid, bytes) fwrite(fid, bytes(1:end - 5), "uint8") + 5, "a write that says it was whole"};
            for k = 1:size(cases, 1)
                full = labclient.DB.useFiles(Write=cases{k, 1});
                tc.verifyError(@() labclient.Outbox.put(b2), "labclient:writeJsonFile:CannotWrite", cases{k, 2});
                clear full
                tc.assertEqual(labclient.Outbox.stateOf(id), "held", "where it was: " + cases{k, 2});
                tc.verifyEqual(string(fileread(f)), before, "as it was: " + cases{k, 2});
                n = labclient.Outbox.note(id, "held");
                tc.verifyEqual(n.reason, "a subject", cases{k, 2});
                tc.verifyEqual(n.flags, labclient.Sync.NeedsSubject, cases{k, 2});
            end
            full = labclient.DB.useFiles(Write=cases{1, 1});
            b1.record.event.notes = "a hash added";
            tc.verifyError(@() labclient.Outbox.update(b1), "labclient:writeJsonFile:CannotWrite");
            clear full
            tc.verifyEqual(string(fileread(f)), before);
            tc.verifyEqual(labclient.Outbox.put(b2), "replaced", "with room again");

            % sent, and the note that says so cannot be written: the claim stays, and it is written once
            full = labclient.DB.useFiles(Write=@(fid, bytes) LabClientTests.shortWrite(fid, bytes, '"waiting_since"'));
            r = labclient.Sync.flush(Budget=10);
            clear full
            tc.verifySubstring(r.message, "Sending stopped");
            tc.verifyEqual(labclient.Outbox.stateOf(id), "claimed");
            pause(1.2);
            tc.verifyEqual(labclient.Outbox.recoverStale(MaxAge=1), 1);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(id), "done");
            tc.verifyEqual(numel(tc.Fake.Events), 1);
        end

        function aDamagedFileInTheOutboxNeedsAPerson(tc)
            % a file cut short is no record of any format: nothing will ever read it, so it is not "to send"
            good = tc.record(tc.file("dmg.mat", 1:9), Subject="SUBJ-1");
            labclient.Outbox.put(good);
            whole = labclient.Outbox.file(good.bundle_id, "pending", LabClientTests.Tool);
            txt = fileread(whole);
            folder = fileparts(whole);
            cut = fullfile(folder, labclient.Bundles.newId() + ".json");
            fid = fopen(cut, "w"); fwrite(fid, txt(1:floor(end / 2))); fclose(fid);
            empty = fullfile(folder, "not an id.json");
            fid = fopen(empty, "w"); fclose(fid);
            c = labclient.Outbox.counts();
            tc.verifyEqual([c.pending, c.unreadable], [1, 2]);
            tc.verifyEqual(labclient.Outbox.list().id, good.bundle_id, "list has records only");
            T = labclient.Outbox.unreadable();
            [~, names] = fileparts(T.file);
            [~, stem] = fileparts(string(cut));
            tc.verifyEqual(sort(names), sort([stem; "not an id"]));
            tc.verifyEqual(T.state, ["pending"; "pending"]);
            tc.verifySubstring(T.note(1), T.file(1), "the note names the file");
            files = reshape(T.file, 1, []);
            [t, need] = labclient.Lamp.outboxText();
            tc.verifyTrue(need);
            tc.verifySubstring(t, "2 need you");

            p = labclient.Panel.open(Visible=false);
            tc.addTeardown(@() p.close());
            p.refreshOutbox();
            tc.verifyEqual(size(p.Ctl.Outbox.Data, 1), 3, "each is a row, with the record");
            tc.verifyTrue(all(ismember(files, p.OutboxIds)));
            tc.verifySubstring(string(p.Ctl.OutboxPanel.Title), "2 unreadable");
            p.hold(files);        % no record: nothing to hold, retry or release
            p.release(files);
            tc.verifyTrue(isfile(cut) && isfile(empty));
            tc.verifySubstring(p.details(cut), extractBefore(string(txt), 40));
            r = labclient.Sync.flush(Budget=10);
            tc.verifyEqual([r.sent, r.pending, r.unreadable], [1, 0, 2]);
            tc.verifyTrue(isfile(cut), "never changed, moved or deleted by the sender");

            p.discard(files, Confirm=false);
            c = labclient.Outbox.counts();
            tc.verifyEqual([c.unreadable, c.discarded], [0, 2]);
            there = fullfile(fileparts(folder), "discarded", stem + ".json");
            tc.verifyEqual(string(fileread(there)), string(txt(1:floor(end / 2))), "kept as it was");
            tc.verifyError(@() labclient.Outbox.setAside(labclient.Outbox.file(good.bundle_id, "done", LabClientTests.Tool)), ...
                "labclient:Outbox:State", "a record is no damaged file");
        end

        function aRecordSentIsNotReadAgain(tc)
            % every record ever sent stays in "done": a pass of the timer, and the Database window at
            % every change, must not read them
            b = tc.record(tc.file("sent.mat", 1:9), Subject="SUBJ-1");
            labclient.Outbox.put(b);
            labclient.Sync.flush(Budget=10);
            f = labclient.Outbox.file(b.bundle_id, "done", LabClientTests.Tool);
            tc.assertTrue(isfile(f));
            for k = 1:300
                copyfile(f, fullfile(fileparts(f), labclient.Bundles.newId() + ".json"));
            end
            next = tc.record(tc.file("next.mat", 1:10), Subject="SUBJ-1");
            next.after = b.bundle_id;   % after one sent long ago
            labclient.Outbox.put(next);
            C = containers.Map('KeyType', 'char', 'ValueType', 'any');
            counting = labclient.DB.useFiles(Read=@(file) LabClientTests.countedRead(C, file));
            tc.Fake.Reachable = false;
            labclient.Sync.tick();
            tc.verifyEqual(labclient.Outbox.stateOf(next.bundle_id), "pending");
            p = labclient.Panel.open(Visible=false);
            tc.addTeardown(@() p.close());
            p.refreshOutbox();
            tc.verifySubstring(string(p.Ctl.OutboxPanel.Title), "(301 sent)");
            tc.Fake.Reachable = true;
            labclient.DB.connect(Force=true);
            labclient.Sync.tick();
            clear counting
            tc.verifyEqual(labclient.Outbox.stateOf(next.bundle_id), "done");
            tc.verifyTrue(isKey(C, 'other'), "the reads are counted");
            tc.verifyFalse(isKey(C, 'done'), "none of a record sent");
        end

        function hasherInMatlabAndChangedFiles(tc)
            f = tc.file("small.bin", uint8(1:200));
            it = labclient.Bundles.item(f, ArtifactId=labclient.Bundles.newId());
            [h, why] = labclient.Hasher.hashNow(it);
            tc.verifyEqual([h, why], [labclient.fileSha256(f), ""]);

            b = tc.golden(LabClientTests.Tool);
            b.bundle_id = labclient.Bundles.newId();
            b.record.event.event_id = b.bundle_id;
            b.record.outputs = it;
            labclient.Outbox.put(b);
            tc.verifyEqual(labclient.Hasher.work(), 1, "hashed and sealed");
            r = labclient.Outbox.read(b.bundle_id);
            tc.verifyTrue(labclient.Bundles.isSealed(r));
            tc.verifyEqual(r.record.outputs.sha256, labclient.fileSha256(f));

            g = tc.file("changes.bin", uint8(1:100));
            it2 = labclient.Bundles.item(g, ArtifactId=labclient.Bundles.newId());
            pause(1.1);
            tc.file("changes.bin", uint8(1:150));   % rewritten after it was captured
            tc.verifySubstring(labclient.Hasher.changed(it2), "changed after it was captured");
            b2 = b;
            b2.bundle_id = labclient.Bundles.newId();
            b2.record.event.event_id = b2.bundle_id;
            b2.record.outputs = it2;
            labclient.Outbox.put(b2);
            labclient.Hasher.work();
            [~, st] = labclient.Outbox.read(b2.bundle_id);
            tc.verifyEqual(st, "held", "no hash of bytes that were not captured");
            T = labclient.Outbox.list(State="held");
            tc.verifySubstring(T.note, "changed after it was captured");
        end

        function hasherOutOfProcess(tc)
            s = labclient.Settings.load();
            s.HashInProcessMB = 1e-4;   % about 100 bytes: everything bigger goes out of process
            labclient.Settings.save(s);
            f = tc.file("large.bin", uint8(mod(0:99999, 256)));
            b = tc.golden(LabClientTests.Tool);
            b.record.outputs = labclient.Bundles.item(f, ArtifactId=labclient.Bundles.newId());
            labclient.Outbox.put(b);
            labclient.Hasher.work();   % starts the job
            t0 = tic;
            while toc(t0) < 90 && ~labclient.Bundles.isSealed(labclient.Outbox.read(b.bundle_id))
                pause(0.5);
                labclient.Hasher.work();
            end
            r = labclient.Outbox.read(b.bundle_id);
            tc.verifyTrue(labclient.Bundles.isSealed(r), "the separate process hashed it");
            tc.verifyEqual(r.record.outputs.sha256, labclient.fileSha256(f));
        end

        function aHashOfAReplacedCaptureIsNeverTaken(tc)
            % a capture replaced while its file was hashed out of process: that process may still
            % finish after the job was cleared, and its result is not the new capture's
            s = labclient.Settings.load();
            s.HashInProcessMB = 1e-4;   % about 100 bytes: everything bigger goes out of process
            labclient.Settings.save(s);
            f = tc.file("first.bin", uint8(mod(0:99999, 256)));
            g = tc.file("second.bin", uint8(mod(1:100000, 251)));
            b = tc.golden(LabClientTests.Tool);
            b.record.outputs = labclient.Bundles.item(f, ArtifactId=labclient.Bundles.newId());
            labclient.Outbox.put(b);
            labclient.Hasher.work();   % starts the first capture's job
            d = fullfile(labclient.DB.folder(), "tools", LabClientTests.Tool, "hashing");
            key = b.bundle_id + "_1";
            job1 = jsondecode(fileread(fullfile(d, key + ".job.json")));
            tc.assertTrue(isfield(job1, "token"), "a job names the start that runs it");

            b2 = b;
            b2.record.outputs = labclient.Bundles.item(g, ArtifactId=labclient.Bundles.newId());
            b2.captured_at = labclient.Bundles.now();
            tc.assertEqual(labclient.Outbox.put(b2), "replaced");
            labclient.Hasher.work();   % the new capture's job
            job2 = jsondecode(fileread(fullfile(d, key + ".job.json")));
            tc.assertNotEqual(string(job2.token), string(job1.token), "another start, another token");
            % the first capture's process finishes now, after its job was cleared
            writelines(labclient.fileSha256(f), fullfile(d, key + "." + string(job1.token) + ".sha256"));
            t0 = tic;
            while toc(t0) < 90 && ~labclient.Bundles.isSealed(labclient.Outbox.read(b.bundle_id))
                pause(0.5);
                labclient.Hasher.work();
            end
            r = labclient.Outbox.read(b.bundle_id);
            tc.assertTrue(labclient.Bundles.isSealed(r), "the new capture's job hashed it");
            tc.verifyEqual(r.record.outputs.sha256, labclient.fileSha256(g), ...
                "the hash of the bytes captured, never the replaced capture's");
        end

        % ---- a record the database would refuse: said where it is made, kept, held ---------------------

        function problemsSaysWhatTheDatabaseWouldRefuse(tc)
            ok = tc.record(tc.file("rig/p0.mat", 1:10), Subject="SUBJ-1");
            tc.verifyEmpty(labclient.Bundles.problems(ok));
            tc.verifyEmpty(labclient.Bundles.problems(tc.golden()), "the golden record");
            at = labclient.Bundles.now();
            said = @(type, detail, when) strjoin(labclient.Bundles.problems(labclient.Bundles.event(Tool=LabClientTests.Tool,  ...
                EventId=labclient.Bundles.newId(), EventType=type, OccurredAt=when, Detail=detail, ...
                SubjectId="SUBJ-1")), "; ");
            % no time, and a time that is not written as timeText writes one
            tc.verifySubstring(said("behavior", struct("task", "t"), ""), "when it happened");
            tc.verifySubstring(said("behavior", struct("task", "t"), "2026-11-18 09:00"), "timeText");
            % a word that datetime would read as a date is not a time either
            tc.verifySubstring(said("behavior", struct("task", "t"), "today"), "timeText");
            tc.verifyFalse(labclient.Bundles.isTimeText("yesterday"));
            tc.verifyFalse(labclient.Bundles.isTimeText("now"));
            tc.verifyTrue(labclient.Bundles.isTimeText(at));
            tc.verifyTrue(labclient.Bundles.isTimeText("2026-07-02T14:29:00.000000-04:00"));
            % a field that is not a column of that type of event
            p = labclient.Bundles.problems(labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=labclient.Bundles.newId(), ...
                EventType="behavior", OccurredAt=at, Detail=struct("task", "t", "trials", 12), SubjectId="SUBJ-1"));
            tc.verifyNumElements(p, 1);
            tc.verifySubstring(p, "Detail field trials ");
            tc.verifySubstring(p, "trials_completed", "it names the columns there are");
            tc.verifySubstring(said("recording", struct("task", "t"), at), "Detail field task", "a behavior column on a recording");
            % a JSON column goes under <name>_json: parameters, environment and hardware_config, and no other
            tc.verifyEmpty(labclient.Bundles.problems(labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=labclient.Bundles.newId(), ...
                EventType="analysis", OccurredAt=at, Detail=struct("pipeline_name", "p", "parameters_json", "{}", ...
                "environment_json", "{}", "started_at", "", "finished_at", at, "status", "succeeded"))));
            tc.verifyEmpty(labclient.Bundles.problems(labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=labclient.Bundles.newId(), ...
                EventType="recording", OccurredAt=at, SubjectId="SUBJ-1", ...
                Detail=struct("acquisition_system_code", "intan_rhx", "hardware_config_json", "{}"))));
            tc.verifySubstring(said("recording", struct("probe_id_json", "{}"), at), "probe_id_json");
            tc.verifySubstring(said("analysis", struct("hardware_config_json", "{}"), at), ...
                "hardware_config_json", "a recording's column on an analysis");
            % an analysis event's times and status; a time or a status left empty is not given
            tc.verifySubstring(said("analysis", struct("finished_at", "yesterday"), at), "finished_at");
            tc.verifySubstring(said("analysis", struct("status", "done"), at), "status");
            tc.verifySubstring(said("analysis", struct("status", 3), at), "status", "a number is refused as CarasLabDB refuses it");
            tc.verifySubstring(said("analysis", struct("status", true), at), "status");
            tc.verifySubstring(said("analysis", struct("status", ""), at), "status", "text left empty is sent, and refused");
            tc.verifyEmpty(labclient.Bundles.problems(labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=labclient.Bundles.newId(), ...
                EventType="analysis", OccurredAt=at, Detail=struct("started_at", [], "finished_at", [], "status", NaN))));
            tc.verifyEmpty(labclient.Bundles.problems(labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=labclient.Bundles.newId(), ...
                EventType="analysis", OccurredAt=at, Detail=struct("status", []))));
            % a dataset's recording_start, the start of the session the record makes
            dsAt = @(start) struct("name", "s1", "folder", fullfile(tc.Top, "SUBJ-1", "s1"), "session_id", "", ...
                "subject_folder_id", "SUBJ-1", "recording_start", start, "tool", "tool_x");
            onDataset = @(start) labclient.Bundles.problems(labclient.Bundles.event(Tool=LabClientTests.Tool,  ...
                EventId=labclient.Bundles.newId(), EventType="recording", OccurredAt=at, Dataset=dsAt(start)));
            tc.verifySubstring(strjoin(onDataset("yesterday"), "; "), "recording_start");
            tc.verifySubstring(strjoin(onDataset("2026-07-02 14:12"), "; "), "recording_start");
            tc.verifyEmpty(onDataset(""), "none given: the session has no start");
            tc.verifyEmpty(onDataset(at));
            % husbandry: what was not measured is not sent, so its name is not judged; the measure is needed
            tc.verifyEmpty(labclient.Bundles.problems(labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=labclient.Bundles.newId(), ...
                EventType="husbandry", OccurredAt=at, SubjectId="SUBJ-1", Detail=struct("measure", "weight", ...
                "weight_g", 20, "water_ml", NaN, "health_status", "", "not_a_column", []))));
            tc.verifySubstring(said("husbandry", struct("measure", "weight", "grams", 20), at), "Detail field grams");
            tc.verifySubstring(said("husbandry", struct("weight_g", 20), at), "what was measured");
            % nothing to say about a files record, and nothing in the record is changed by asking
            tc.verifyEmpty(labclient.Bundles.problems(labclient.Bundles.files(Tool=LabClientTests.Tool, EventId=ok.bundle_id)));
            before = labclient.Bundles.encode(ok);
            labclient.Bundles.problems(ok);
            tc.verifyEqual(labclient.Bundles.encode(ok), before);
        end

        function aNameTheDatabaseDoesNotTakeHoldsItsRecord(tc)
            % printable ASCII only, none of < > : " | ? *, as lab's path CHECKs: judged where the
            % record is made when its output is placed under a root, else when it is sent; such a
            % record is kept held, never sent and never renamed
            tc.verifyEqual(labclient.Roots.pathProblem("SUBJ-1/s1/a b-c_(1)[2]{3}~!#$%&'+,;=@^`.mat"), "");
            tc.verifyEqual(labclient.Roots.pathProblem("SUBJ-1\s1\a.mat"), "", "a backslash is a separator");
            tc.verifyEqual(labclient.Roots.pathProblem("SUBJ-1/a.mat" + char(9)), "", ...
                "white space at an end: the database removes it");
            for x = ["SUBJ-1/caf" + char(233) + ".mat", "SUBJ-1/cafe" + char(769) + ".mat", ...
                     "SUBJ-1/a" + char(160) + "b.mat", "SUBJ-1/a" + char(9) + "b.mat", ...
                     "SUBJ-1/a" + char(127) + "b.mat", "SUBJ-1/a?.mat", "SUBJ-1/a:b.mat", ...
                     "SUBJ-1/a<b>.mat", "SUBJ-1/a|b.mat", "SUBJ-1/a*.mat", "SUBJ-1/a""b.mat"]
                tc.verifyNotEqual(labclient.Roots.pathProblem(x), "", x);
            end
            tc.verifySubstring(labclient.Roots.pathProblem("SUBJ-1/caf" + char(233) + ".mat"), "U+00E9");
            tc.verifySubstring(labclient.Roots.pathProblem("SUBJ-1/a?.mat"), "?");

            % placed under a root when it is made: problems says so, and Outbox.put keeps it held
            bad = tc.record(tc.file("rig/caf" + char(233) + ".mat", 1:10), Subject="SUBJ-1");
            tc.verifySubstring(strjoin(labclient.Bundles.problems(bad), "; "), "U+00E9");
            [status, why] = labclient.Outbox.put(bad);
            tc.verifyEqual(status, "added", "it is kept");
            tc.verifySubstring(strjoin(why, "; "), "printable ASCII");
            tc.verifyEqual(labclient.Outbox.stateOf(bad.bundle_id), "held");
            tc.verifyTrue(any(labclient.Outbox.note(bad.bundle_id, "held").flags == labclient.Outbox.NotSendable));

            % placed under a root only when it is sent: the sender holds it
            f = tc.file("rig/na" + char(239) + "ve.mat", 11:20);
            it = labclient.Bundles.item(f, Role="raw", Kind="session", ArtifactId=labclient.Bundles.newId(), ...
                Sha256=labclient.fileSha256(f));
            later = labclient.Bundles.seal(labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=labclient.Bundles.newId(), ...
                EventType="behavior", OccurredAt=labclient.Bundles.now(), ...
                Detail=struct("task", "detect", "trials_completed", 12), Outputs=it, SubjectId="SUBJ-1"));
            tc.verifyEmpty(labclient.Bundles.problems(later), "not under a root yet: judged when it is sent");
            tc.verifyEqual(labclient.Outbox.put(later), "added");
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(later.bundle_id), "held");
            tc.verifySubstring(labclient.Outbox.note(later.bundle_id, "held").reason, "U+00EF");
            tc.verifyEmpty(tc.Fake.Events, "neither was sent");
            tc.verifyEqual(labclient.Outbox.read(bad.bundle_id).record.outputs.rel, ...
                "rig/caf" + char(233) + ".mat", "the record is as it was made");
        end

        function aNameThatEndsInAPeriodOrASpaceIsNotTaken(tc)
            % Windows drops a period or a space at the end of a name, so "REV-1." and "REV-1" are one
            % folder there: the database's path CHECKs refuse such a name ([. ](/|$), on the path as
            % it writes it), and the client judges it the same way, where the record is made
            for x = ["SUBJ-1/REV-1./a.mat", "SUBJ-1/s1/a.mat.", "SUBJ-1/run 2 /a.mat", "SUBJ-1\REV-1.\a.mat", ...
                     "SUBJ-1/s1/a .", "SUBJ-1/../a.mat", "SUBJ-1/s1/a.mat ./b"]
                why = labclient.Roots.pathProblem(x);
                tc.verifySubstring(why, "ends in a period or a space", x);
                tc.verifySubstring(why, "rename", x);
            end
            tc.verifySubstring(labclient.Roots.pathProblem("SUBJ-1/REV-1./run 2 /a.mat"), "REV-1.");
            tc.verifySubstring(labclient.Roots.pathProblem("SUBJ-1/REV-1./run 2 /a.mat"), "run 2 ");
            % judged on the path as the database writes it: what it removes is no name
            for x = ["SUBJ-1/s1/a.mat", "./SUBJ-1/s1/a.mat", "SUBJ-1/./s1/a.mat", "SUBJ-1/s1/.", "SUBJ-1/s1/", ...
                     "SUBJ-1//s1/a.mat", "SUBJ-1/s1/a.mat ", " SUBJ-1/s1/a.mat", "SUBJ-1/.hidden/a b.mat", ...
                     "SUBJ-1/s1/v1.2.mat", "SUBJ-1/s1/..a"]
                tc.verifyEqual(labclient.Roots.pathProblem(x), "", x);
            end
            % both said, when a path breaks both rules
            both = labclient.Roots.pathProblem("SUBJ-1/REV-1./a?.mat");
            tc.verifySubstring(both, "printable ASCII");
            tc.verifySubstring(both, "ends in a period or a space");

            % a record naming such a file is kept, held, never sent and never renamed
            f = tc.file("rig/ends.mat", 1:10);
            it = labclient.Bundles.item(f, Role="raw", Kind="session", ArtifactId=labclient.Bundles.newId(), ...
                Sha256=labclient.fileSha256(f), Root="nas", Rel="rig/REV-1./ends.mat");
            bad = labclient.Bundles.seal(labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=labclient.Bundles.newId(), ...
                EventType="behavior", OccurredAt=labclient.Bundles.now(), ...
                Detail=struct("task", "detect", "trials_completed", 12), Outputs=it, SubjectId="SUBJ-1"));
            tc.verifySubstring(strjoin(labclient.Bundles.problems(bad), "; "), "ends in a period or a space");
            [status, why] = labclient.Outbox.put(bad);
            tc.verifyEqual(status, "added", "it is kept");
            tc.verifySubstring(strjoin(why, "; "), "REV-1.");
            tc.verifyEqual(labclient.Outbox.stateOf(bad.bundle_id), "held");
            tc.verifyTrue(any(labclient.Outbox.note(bad.bundle_id, "held").flags == labclient.Outbox.NotSendable));
            labclient.Sync.flush(Budget=10);
            tc.verifyEmpty(tc.Fake.Events, "not sent");
            tc.verifyEqual(labclient.Outbox.read(bad.bundle_id).record.outputs.rel, "rig/REV-1./ends.mat", ...
                "the record is as it was made");
            % the fake backend refuses what the database's CHECK refuses
            be = labclient.DB.connect();
            tc.verifyError(@() be.addSession(struct("SessionId", labclient.Bundles.newId(), "SubjectId", "SUBJ-1", ...
                "Label", "s", "StorageRootId", 1, "RelativePath", "SUBJ-1/run 2 ./s1")), "labclient:Refused");
        end

        function theDetailColumnsAreTheOnesRecordEventTakes(tc)
            % labclient keeps a copy of the list (a record is made with no database at hand):
            % it must be CarasLabDB's own, name for name
            for type = ["analysis" "recording" "behavior" "husbandry"]
                tc.verifyEqual(sort(labclient.Bundles.detailColumns(type)), sort(CarasLabDB.recordEventColumns(type)), type);
            end
            tc.verifyTrue(all(ismember(labclient.Bundles.JsonDetail, [CarasLabDB.recordEventColumns("analysis"), ...
                CarasLabDB.recordEventColumns("recording")])), "a JSON column is a column");
            tc.verifyError(@() labclient.Bundles.detailColumns("surgery"), "labclient:Bundles:EventType");
        end

        function aRecordTheDatabaseWouldRefuseIsKeptHeld(tc)
            id = labclient.Bundles.newId();
            bad = labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=id, EventType="behavior", OccurredAt=labclient.Bundles.now(), ...
                Detail=struct("task", "detect", "trials", 12), SubjectId="SUBJ-1");   % trials: not a column
            bad = labclient.Bundles.seal(bad);
            [status, why] = labclient.Outbox.put(bad);
            tc.verifyEqual(status, "added", "it is kept: nothing a toolbox recorded is dropped");
            tc.verifySubstring(strjoin(why, "; "), "Detail field trials ");
            tc.verifyEqual(labclient.Outbox.stateOf(id), "held", "and held, where it is seen at once");
            n = labclient.Outbox.note(id, "held");
            tc.verifySubstring(n.reason, "Detail field trials ");
            tc.verifyTrue(any(n.flags == labclient.Outbox.NotSendable));
            tc.verifyEqual(labclient.Outbox.read(id).record.event.detail.trials, 12, "as it was recorded");
            r = labclient.Sync.flush(Budget=10);
            tc.verifyEqual(r.sent, 0, "not sent");
            tc.verifyEmpty(tc.Fake.Events);
            tc.verifyEqual(labclient.Outbox.counts().held, 1);

            % the same record again changes nothing; a corrected one under the same id replaces it and is sent
            tc.verifyEqual(labclient.Outbox.put(bad), "unchanged");
            good = labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=id, EventType="behavior", OccurredAt=bad.record.event.occurred_at, ...
                Detail=struct("task", "detect", "trials_completed", 12), SubjectId="SUBJ-1");
            [status, why] = labclient.Outbox.put(labclient.Bundles.seal(good));
            tc.verifyEqual(status, "replaced");
            tc.verifyEmpty(why);
            tc.verifyEqual(labclient.Outbox.stateOf(id), "pending");
            tc.verifyEmpty(labclient.Outbox.note(id, "pending").flags, "no flag left on it");
            r = labclient.Sync.flush(Budget=10);
            tc.verifyEqual(r.sent, 1, r.message);
            tc.verifyEqual(tc.Fake.Events(1).detail.trials_completed, 12);

            % a waiting record replaced by one the database would refuse is held too
            id2 = labclient.Bundles.newId();
            fine = labclient.Bundles.seal(labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=id2, EventType="husbandry", ...
                OccurredAt=labclient.Bundles.now(), SubjectId="SUBJ-1", Detail=struct("measure", "weight", "weight_g", 21)));
            tc.verifyEqual(labclient.Outbox.put(fine), "added");
            tc.verifyEqual(labclient.Outbox.stateOf(id2), "pending");
            worse = labclient.Bundles.seal(labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=id2, EventType="husbandry", ...
                OccurredAt="", SubjectId="SUBJ-1", Detail=struct("measure", "weight", "weight_g", 22)));
            [status, why] = labclient.Outbox.put(worse);
            tc.verifyEqual(status, "replaced");
            tc.verifySubstring(strjoin(why, "; "), "when it happened");
            tc.verifyEqual(labclient.Outbox.stateOf(id2), "held");
            tc.verifyTrue(any(labclient.Outbox.note(id2, "held").flags == labclient.Outbox.NotSendable));
        end

        function aWorkKeyThatIsNoneHoldsItsRecord(tc)
            % as any record the database would refuse: kept, held with its reason, never sent
            id = labclient.Bundles.newId();
            mk = @(key) labclient.Bundles.seal(labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=id, ...
                EventType="analysis", OccurredAt=LabClientTests.At, Detail=struct("pipeline_name", "review"), ...
                SubjectId="SUBJ-1", WorkKey=key));
            good = mk("curation:run-1");
            tc.verifyEmpty(labclient.Bundles.problems(good), "a key that is one");
            bad = mk("two words");
            p = labclient.Bundles.problems(bad);
            tc.verifyNumElements(p, 1);
            tc.verifySubstring(p, "work key");
            [status, why] = labclient.Outbox.put(bad);
            tc.verifyEqual(status, "added", "it is kept: nothing a toolbox recorded is dropped");
            tc.verifySubstring(strjoin(why, "; "), "work key");
            tc.verifyEqual(labclient.Outbox.stateOf(id), "held");
            n = labclient.Outbox.note(id, "held");
            tc.verifySubstring(n.reason, "work key");
            tc.verifyTrue(any(n.flags == labclient.Outbox.NotSendable));
            tc.verifyEqual(labclient.Outbox.read(id).record.event.work_key, "two words", "as it was recorded");
            r = labclient.Sync.flush(Budget=10);
            tc.verifyEqual(r.sent, 0, "not sent");
            tc.verifyEmpty(tc.Fake.Events);

            % released by a person, it fails as the database says: the fake refuses what the database refuses
            labclient.Outbox.move(id, "pending", Reason="released by a person");
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(id), "failed");
            tc.verifySubstring(labclient.Outbox.note(id, "failed").reason, "work_key");
            tc.verifyEmpty(tc.Fake.Events);

            % the record made again with a key that is one replaces it and is sent
            [status, why] = labclient.Outbox.put(good);
            tc.verifyEqual(status, "replaced");
            tc.verifyEmpty(why);
            r = labclient.Sync.flush(Budget=10);
            tc.verifyEqual(r.sent, 1, r.message);
            tc.verifyEqual(tc.Fake.Events(1).work_key, "curation:run-1");
        end

        function aHeldRecordReleasedByAPersonFailsAsTheDatabaseSays(tc)
            % the fake refuses what the database refuses, so a toolbox's tests see it too
            id = labclient.Bundles.newId();
            bad = labclient.Bundles.seal(labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=id, EventType="behavior", ...
                OccurredAt=labclient.Bundles.now(), Detail=struct("trials", 12), SubjectId="SUBJ-1"));
            labclient.Outbox.put(bad);
            labclient.Outbox.move(id, "pending", Reason="released by a person");   % flags kept, as the window does
            r = labclient.Sync.flush(Budget=10);
            tc.verifyEqual(r.sent, 0);
            tc.verifyEqual(labclient.Outbox.stateOf(id), "failed");
            n = labclient.Outbox.note(id, "failed");
            tc.verifySubstring(n.reason, "Detail cannot set trials");
            tc.verifyFalse(any(n.flags == labclient.Outbox.NotSendable), "the flag was the hold's, not the record's");
            tc.verifyEmpty(tc.Fake.Events);
            % directly, for each type the fake used not to look at
            be = labclient.DB.connect();
            req = struct("EventType", "recording", "EventId", labclient.Bundles.newId(), "Digest", repmat('a', 1, 64), ...
                "OccurredAt", datetime("now", "TimeZone", "UTC"), "SubjectId", "SUBJ-1", "SessionId", "", "Notes", "", ...
                "AttributesJson", "{}", "RecordedBy", "", "Detail", struct("task", "t"), ...
                "Inputs", struct("artifact_id", {}, "role", {}), "Outputs", struct("artifact_id", {}));
            tc.verifyError(@() be.recordEvent(req), "CarasLabDB:invalidValue");
            req.EventType = "analysis";
            req.Detail = struct("status", "done");
            tc.verifyError(@() be.recordEvent(req), "CarasLabDB:invalidValue");
            req.Detail = struct("status", 3);   % refused by CarasLabDB too, not only text
            tc.verifyError(@() be.recordEvent(req), "CarasLabDB:invalidValue");
            tc.verifyEmpty(tc.Fake.Events);
            unset = req;
            unset.EventId = labclient.Bundles.newId();
            unset.Detail = struct("status", NaN);   % not given: the column is left NULL
            tc.verifyEqual(string(be.recordEvent(unset).Outcome), "inserted");
            req.Detail = struct("status", "succeeded");
            req.OccurredAt = NaT("TimeZone", "UTC");
            tc.verifyError(@() be.recordEvent(req), "labclient:Refused");
        end

        % ---- sending: records of no dataset ---------------------------------------------------------

        function aRecordOfNoDatasetIsSentForItsSubject(tc)
            f = tc.file("rig/s1.mat", 1:64);
            b = tc.record(f, Subject="SUBJ-1");
            labclient.Outbox.put(b);
            r = labclient.Sync.flush(Budget=10);
            tc.verifyEqual(r.sent, 1, r.message);
            tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "done");
            e = tc.Fake.Events(1);
            tc.verifyEqual([e.event_type, e.subject_id, e.session_id], ["behavior", "SUBJ-1", ""], "a subject, no session");
            tc.verifyEmpty(tc.Fake.Sessions, "a behavior record needs no lab.session");
            A = tc.Fake.Artifacts;
            tc.verifyEqual([A.produced_by_event_id, A.relative_path, A.checksum], ...
                [b.bundle_id, "rig/s1.mat", labclient.fileSha256(f)]);
            tc.verifyEqual(e.recorded_by, tc.Fake.PersonId);
        end

        function aSubjectTheDatabaseDoesNotHaveHoldsTheRecord(tc)
            f = tc.file("rig/s9.mat", 1:64);
            b = tc.record(f, Subject="SUBJ-9");
            labclient.Outbox.put(b);
            labclient.Sync.flush(Budget=10);
            id = b.bundle_id;
            tc.verifyEqual(labclient.Outbox.stateOf(id), "held");
            tc.verifySubstring(labclient.Outbox.note(id, "held").reason, "SUBJ-9 is not in the database");
            tc.verifyTrue(any(labclient.Outbox.note(id, "held").flags == labclient.Sync.NeedsSubject));
            tc.verifyEmpty(tc.Fake.Events);
            T = labclient.Sync.subjectHolds();
            tc.verifyEqual([T.folder_id, T.folder, T.tool, T.bundle_id], ["SUBJ-9", "", LabClientTests.Tool, id]);
            tc.verifySubstring(T.name, "behavior");

            % assign it to another subject: the record is re-targeted, sealed again, sent
            labclient.Sync.release("SUBJ-9", "SUBJ-2", T);
            [r, st] = labclient.Outbox.read(id);
            tc.verifyEqual(st, "pending");
            tc.verifyEqual(r.record.subject_id, "SUBJ-2");
            tc.verifyTrue(labclient.Bundles.isSealed(r));
            tc.verifyNotEqual(r.digest, b.digest, "another record: another digest");
            tc.verifySubstring(r.record.event.attributes_json, "subject_assigned_from");
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(tc.Fake.Events(1).subject_id, "SUBJ-2");
            tc.verifyEqual(labclient.Outbox.stateOf(id), "done");
        end

        function theDialogAssignsARecordOfNoDataset(tc)
            f = tc.file("rig/s7.mat", 1:64);
            b = tc.record(f, Subject="SUBJ-10");   % a typo for SUBJ-1
            labclient.Outbox.put(b);
            labclient.Sync.flush(Budget=10);
            dlg = labclient.SubjectAssignDialog.open(FolderId="SUBJ-10", Visible=false);
            tc.addTeardown(@() dlg.cancel());
            items = string(dlg.Ctl.List.Items);
            tc.verifyEqual(items(1), "SUBJ-1", "the nearest subject first");
            dlg.pick("SUBJ-1");
            dlg.ok();
            tc.verifyEqual(dlg.Result, "SUBJ-1");
            tc.verifyEqual(labclient.Outbox.read(b.bundle_id).record.subject_id, "SUBJ-1");
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(tc.Fake.Events(1).subject_id, "SUBJ-1");
            tc.verifyEqual(tc.called("assignSubject"), 0, "no dataset: no session file to note it in");
        end

        function theSubjectWindowChoosesNothingByItself(tc)
            % OK (Enter) in a window just opened neither creates a subject nor assigns one
            a = tc.record(tc.file("rig/n1.mat", 1:64), Subject="SUBJ-10");
            b = tc.record(tc.file("rig/n2.mat", 1:65), Subject="SUBJ-20");
            labclient.Outbox.put(a);
            labclient.Outbox.put(b);
            labclient.Sync.flush(Budget=10);
            first = labclient.SubjectAssignDialog.open(FolderId="SUBJ-10", Visible=false);
            tc.addTeardown(@() first.cancel());
            tc.verifyFalse(first.Ctl.Create.Value);
            tc.verifyTrue(first.Ctl.Existing.Value, "assigning to a subject there is comes first");
            first.ok();
            tc.verifyEqual(first.Result, "");
            tc.verifySubstring(string(first.Ctl.Message.Text), "Choose the subject");
            first.choose("create");
            first.ok();
            tc.verifyEqual(first.Result, "");
            tc.verifySubstring(string(first.Ctl.Message.Text), "project", "no project is chosen for a new subject");
            tc.verifyEqual(height(tc.Fake.Subjects), 2, "nothing was created");
            tc.verifyEqual(labclient.Outbox.stateOf(a.bundle_id), "held");

            % every subject records wait for can be reached
            second = first.next();
            tc.addTeardown(@() second.cancel());
            tc.verifyEqual(second.FolderId, "SUBJ-20");
            tc.verifyEqual(labclient.Outbox.stateOf(a.bundle_id), "held", "left as it was");
            again = second.next();
            tc.addTeardown(@() again.cancel());
            tc.verifyEqual(again.FolderId, "SUBJ-10", "round to the first");
            again.choose("create");
            again.Ctl.Project.Value = 'P1';
            again.ok();
            tc.verifyEqual(again.Result, "SUBJ-10");
            tc.verifyTrue(any(tc.Fake.Subjects.subject_id == "SUBJ-10"), "created once a person chose it");
        end

        function untilCutOverTheSubjectWindowCreatesNoSubject(tc)
            % new animals are entered in the master log: the window says so and does not offer to
            % create one, also when that became so after it was opened; the record stays held
            a = tc.record(tc.file("rig/cut.mat", 1:64), Subject="SUBJ-30");
            labclient.Outbox.put(a);
            labclient.Sync.flush(Budget=10);
            open_ = labclient.SubjectAssignDialog.open(FolderId="SUBJ-30", Visible=false);
            tc.addTeardown(@() open_.cancel());
            tc.verifyFalse(contains(string(open_.Ctl.Head.Text), "master log"));
            open_.choose("create");
            open_.Ctl.Project.Value = 'P1';
            tc.Fake.ColonyEntry = "master_log";
            open_.ok();
            tc.verifyEqual(open_.Result, "");
            tc.verifySubstring(string(open_.Ctl.Message.Text), "entered in the master log until cut-over");

            dlg = labclient.SubjectAssignDialog.open(FolderId="SUBJ-30", Visible=false);
            tc.addTeardown(@() dlg.cancel());
            tc.verifySubstring(string(dlg.Ctl.Head.Text), "entered in the master log until cut-over");
            tc.verifyFalse(logical(dlg.Ctl.Create.Enable));
            dlg.choose("create");
            tc.verifyFalse(dlg.Ctl.Create.Value);
            tc.verifyTrue(dlg.Ctl.Existing.Value, "assigning to a subject there is still offered");
            tc.verifyEqual(height(tc.Fake.Subjects), 2, "nothing was created");
            tc.verifyEqual(labclient.Outbox.stateOf(a.bundle_id), "held");
            tc.verifyTrue(any(labclient.Outbox.note(a.bundle_id, "held").flags == labclient.Sync.NeedsSubject));

            % the next copy of the master log brings the animal: released, the record is sent
            tc.Fake.Subjects = [tc.Fake.Subjects; table("SUBJ-30", "P1", "meriones_unguiculatus", "F", ...
                'VariableNames', tc.Fake.Subjects.Properties.VariableNames)];
            labclient.Outbox.move(a.bundle_id, "pending", Reason="released");
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(a.bundle_id), "done");
        end

        function theTimerOpensNoWindow(tc)
            % a record held for its subject shows on the lamp; no window is put over the program's
            tc.Restore(4) = [];                       % this test's own useManual ends, so the window can be given
            f = uifigure("Visible", "off");
            tc.addTeardown(@() delete(f));
            tc.addTeardown(@() labclient.Sync.stop());
            labclient.Sync.start(Parent=f);
            labclient.Sync.stop();                    % the passes below are the test's own
            tc.addTeardown(@() delete(findall(groot, "Tag", "SubjectAssignDialog")));
            b = tc.record(tc.file("rig/w9.mat", 1:64), Subject="SUBJ-9");
            labclient.Outbox.put(b);
            labclient.Sync.tick();
            labclient.Sync.tick();
            tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "held");
            tc.verifyEmpty(findall(groot, "Tag", "SubjectAssignDialog"));
            tc.verifySubstring(labclient.Lamp.outboxText(), "1 need you");
            tc.verifyEqual(labclient.Sync.subjectHolds().folder_id, "SUBJ-9", "the Database window offers it");
        end

        function aNonAnalysisRecordWithNoSubjectIsHeld(tc)
            b = labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=labclient.Bundles.newId(), EventType="husbandry", ...
                OccurredAt=labclient.Bundles.now(), Detail=struct("measure", "weight", "weight_g", 20));
            labclient.Outbox.put(labclient.Bundles.seal(b));
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "held");
            tc.verifySubstring(labclient.Outbox.note(b.bundle_id, "held").reason, "names no subject");
        end

        function husbandryEventsAreSent(tc)
            id = labclient.Bundles.newId();
            at = labclient.Bundles.timeText(datetime(2026, 11, 17, 9, 0, 0, "TimeZone", "America/New_York"));
            b = labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=id, EventType="husbandry", OccurredAt=at, SubjectId="SUBJ-1", ...
                Detail=struct("measure", "weight", "weight_g", 24.5, "water_ml", NaN, "health_status", ""), ...
                Notes="after the session");
            labclient.Outbox.put(labclient.Bundles.seal(b));
            r = labclient.Sync.flush(Budget=10);
            tc.verifyEqual(r.sent, 1, r.message);
            e = tc.Fake.Events(1);
            tc.verifyEqual([e.event_type, e.subject_id], ["husbandry", "SUBJ-1"]);
            tc.verifyEqual(sort(string(fieldnames(e.detail))).', sort(["measure"; "weight_g"]).', ...
                "a column not measured is not sent");
            tc.verifyEqual(e.detail.weight_g, 24.5);
            tc.verifyEqual(e.notes, "after the session");
            % the fake refuses what the database would
            req = struct("EventType", "husbandry", "EventId", labclient.Bundles.newId(), "Digest", repmat('a', 1, 64), ...
                "OccurredAt", datetime(2026, 1, 1, "TimeZone", "UTC"), "SubjectId", "SUBJ-1", "SessionId", "", ...
                "Notes", "", "AttributesJson", "{}", "RecordedBy", tc.Fake.PersonId, ...
                "Detail", struct("weight_g", 20), "Inputs", struct("artifact_id", {}, "role", {}), ...
                "Outputs", struct("artifact_id", {}, "storage_root_id", {}, "relative_path", {}, "checksum", {}, ...
                "size_bytes", {}, "role", {}, "format", {}, "attributes_json", {}, "replaces", {}));
            be = labclient.DB.connect();
            tc.verifyError(@() be.recordEvent(req), "labclient:Refused", "a measure is needed");
            req.Detail = struct("measure", "weight", "bogus", 1);
            tc.verifyError(@() be.recordEvent(req), "CarasLabDB:invalidValue");
        end

        % ---- sending: what a record carries goes as it was captured ---------------------------------

        function aRecordingsHardwareConfigIsSentAsCaptured(tc)
            % a JSON column given as a value is encoded once, when the record is made: a bundle is decoded
            % and encoded again before it is sent, which would make a null [] and a list of one its member
            hw = struct("gains", {{5}}, "ref", NaN, "ports", {{struct("name", "A")}});
            txt = string(jsonencode(hw));
            f = tc.file("rig/hw.dat", 1:30);
            it = labclient.Bundles.item(f, Role="raw", Kind="raw", ArtifactId=labclient.Bundles.newId(), ...
                Sha256=labclient.fileSha256(f), Root="nas", Rel="rig/hw.dat");
            tc.registerTool(LabClientTests.DatasetTool);   % a recording is a dataset's: it has a session
            b = labclient.Bundles.seal(labclient.Bundles.event(Tool=LabClientTests.DatasetTool, EventId=labclient.Bundles.newId(), EventType="recording", ...
                OccurredAt=labclient.Bundles.now(), Dataset=tc.datasetBlock("hw", "SUBJ-1"), Outputs=it, ...
                Detail=struct("acquisition_system_code", "intan_rhx", "hardware_config", hw)));
            tc.verifyFalse(isfield(b.record.event.detail, "hardware_config"));
            tc.assertTrue(isfield(b.record.event.detail, "hardware_config_json"), "kept as its JSON text");
            tc.verifyEqual(b.record.event.detail.hardware_config_json, txt);
            tc.verifyEmpty(labclient.Bundles.problems(b));
            labclient.Outbox.put(b);
            tc.verifyEqual(labclient.Outbox.read(b.bundle_id).record.event.detail.hardware_config_json, txt, ...
                "read back from its file: the same text");
            r = labclient.Sync.flush(Budget=10);
            tc.verifyEqual(r.sent, 1, r.message);
            tc.verifyEqual(tc.Fake.Events(1).detail.hardware_config_json, txt, "sent as it was captured");
            % JSON text given under <name>_json is kept as it was written
            given = '{"gains": [5], "ref": null}';
            b2 = labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=labclient.Bundles.newId(), EventType="recording", ...
                OccurredAt=labclient.Bundles.now(), SubjectId="SUBJ-1", Detail=struct("hardware_config_json", given));
            tc.verifyEqual(string(b2.record.event.detail.hardware_config_json), string(given));
        end

        function aNumberInARecordKeepsEveryDigit(tc)
            % jsonencode writes a double with 15 significant digits, so 2/3 would reach the database
            % as 0.666666666666667: another number than CarasLabDB.recordEvent and the Python and R
            % clients store. A record keeps the shortest decimal that reads back as the same double.
            third = 2 / 3;
            sum3 = 0.1 + 0.2;
            tc.assertNotEqual(str2double(sprintf("%.15g", third)), third, "15 digits do not write 2/3");
            f = tc.file("rig/digits.mat", 1:33);
            it = labclient.Bundles.item(f, Role="raw", Kind="session", ArtifactId=labclient.Bundles.newId(), ...
                Sha256=labclient.fileSha256(f), Root="nas", Rel="rig/digits.mat", Attributes=struct("gain", sum3));
            b = labclient.Bundles.seal(labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=labclient.Bundles.newId(), ...
                EventType="behavior", OccurredAt=labclient.Bundles.now(), SubjectId="SUBJ-1", ...
                Detail=struct("task", "detect", "trials_completed", 12, "performance", third), ...
                Attributes=struct("threshold", sum3, "levels", [third 0.5 sum3], "grid", [third 1; 2 sum3], ...
                "whole", 72, "half", 0.5), Outputs=it));

            % in the bundle's text: every digit of the Detail number, and of those in the JSON texts
            txt = labclient.Bundles.encode(b);
            tc.verifySubstring(txt, """performance"":0.6666666666666666");
            tc.verifyFalse(contains(txt, "0.666666666666667"), "nowhere rounded to 15 digits: " + txt);
            tc.verifyEmpty(regexp(char(txt), 'CLBn+\d{7}E', 'once'), "no marker is left in the text");
            attr = b.record.event.attributes_json;
            tc.verifySubstring(attr, """threshold"":0.30000000000000004");
            tc.verifySubstring(attr, """levels"":[0.6666666666666666,0.5,0.30000000000000004]");
            tc.verifySubstring(attr, """grid"":[[0.6666666666666666,1],[2,0.30000000000000004]]");
            tc.verifySubstring(attr, """whole"":72,""half"":0.5", "what 15 digits write exactly is as jsonencode writes it");
            tc.verifyEqual(it.attributes_json, "{""kind"":""session"",""gain"":0.30000000000000004}");
            a = jsondecode(char(attr));
            tc.verifyEqual(sprintf("%.17g", a.threshold), sprintf("%.17g", sum3));
            tc.verifyEqual(reshape(a.levels, 1, []), [third 0.5 sum3], "read back: the same doubles");
            tc.verifyEqual(a.grid, [third 1; 2 sum3]);

            % a value 15 digits write exactly is jsonencode's text, byte for byte
            plain = struct("a", 71.9, "n", 5000000000, "v", [0.25 1e-7 123456.789], "s", "x", "c", {{1, "y"}});
            c = labclient.Bundles.item(f, Attributes=plain, Kind="k");
            tc.verifyEqual(c.attributes_json, string(jsonencode(struct("kind", "k", "a", 71.9, "n", 5000000000, ...
                "v", [0.25 1e-7 123456.789], "s", "x", "c", {{1, "y"}}))));

            % read from its file, it is the same record: the same doubles, text and digest
            d = labclient.Bundles.decode(txt);
            tc.verifyEqual(d.record.event.detail.performance, third, "the double it was captured with");
            tc.verifyEqual(labclient.Bundles.encode(d), txt, "decoded and encoded again: the same text");
            tc.verifyEqual(labclient.Bundles.seal(d).digest, b.digest, "the same digest from the file");

            % and sent, the backend is given that double and those texts
            labclient.Outbox.put(b);
            labclient.Sync.flush(Budget=10);
            st = labclient.Outbox.stateOf(b.bundle_id);
            tc.assertEqual(st, "done", labclient.Outbox.note(b.bundle_id, st).reason);
            e = tc.Fake.Events(end);
            tc.verifyEqual(sprintf("%.17g", e.detail.performance), sprintf("%.17g", third));
            tc.verifyEqual(e.detail.performance, third);
            tc.verifySubstring(e.attributes, """threshold"":0.30000000000000004");
            tc.verifySubstring(tc.Fake.Artifacts.attributes(end), """gain"":0.30000000000000004");
        end

        function anInputThisComputerCannotNameIsListed(tc)
            % attributes.unresolved_inputs is a list, also of one
            in = labclient.Bundles.item("/elsewhere/amplifier.dat", Role="raw", Kind="raw", ...
                Snapshot=struct("bytes", 5000, "mtime", "2026-07-02T14:12:10.000-04:00"));
            b = labclient.Bundles.seal(labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=labclient.Bundles.newId(), EventType="analysis", ...
                OccurredAt=labclient.Bundles.now(), Detail=struct("pipeline_name", "p", "status", "succeeded"), ...
                Inputs=in));
            labclient.Outbox.put(b);
            r = labclient.Sync.flush(Budget=10);
            tc.verifyEqual(r.sent, 1, r.message);
            attr = tc.Fake.Events(1).attributes;
            tc.verifySubstring(attr, '"unresolved_inputs":[{', "a list of one is still a list");
            a = jsondecode(char(attr));
            tc.verifyEqual(string(a.unresolved_inputs.path), "/elsewhere/amplifier.dat");
        end

        function aTimeLeftEmptyIsNotSent(tc)
            % a started_at of [] (a null in the bundle) is a time not given, as "" is, not one to refuse
            b = labclient.Bundles.seal(labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=labclient.Bundles.newId(), EventType="analysis", ...
                OccurredAt=labclient.Bundles.now(), Detail=struct("pipeline_name", "p", "started_at", [], ...
                "finished_at", labclient.Bundles.now(), "status", "succeeded")));
            tc.verifyEmpty(labclient.Bundles.problems(b));
            labclient.Outbox.put(b);
            r = labclient.Sync.flush(Budget=10);
            tc.verifyEqual(r.sent, 1, r.message);
            tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "done");
            d = tc.Fake.Events(1).detail;
            tc.verifyFalse(isfield(d, "started_at"), "not sent");
            tc.verifyClass(d.finished_at, "datetime");
        end

        % ---- sending: a file replaced by new bytes at the same path -----------------------------------

        function aReplacementFileOfAnEventAlreadySent(tc)
            f = tc.file("rig/session.mat", 1:50);
            ev = tc.record(f, Subject="SUBJ-1");
            labclient.Outbox.put(ev);
            labclient.Sync.flush(Budget=10);
            old = tc.Fake.Artifacts(1, :);
            tc.verifyEqual(labclient.Outbox.stateOf(ev.bundle_id), "done");

            pause(1.1);
            tc.file("rig/session.mat", 1:80);   % the same path, new bytes
            it = labclient.Bundles.item(f, Role="raw", Kind="session", ArtifactId=labclient.Bundles.newId(), ...
                Root="nas", Rel="rig/session.mat", Replaces=old.artifact_id);
            fb = labclient.Bundles.files(Tool=LabClientTests.Tool, EventId=ev.bundle_id, Outputs=it, After=strings(1, 0));
            tc.verifyFalse(labclient.Bundles.isSealed(fb), "the hash is not known yet");
            labclient.Outbox.put(fb);
            tc.verifyEqual(labclient.Hasher.work(), 1);
            r = labclient.Sync.flush(Budget=10);
            tc.verifyEqual(r.sent, 1, r.message);
            A = tc.Fake.Artifacts;
            tc.verifyEqual(height(A), 2);
            tc.verifyEqual(numel(unique(A.relative_path)), 1, "one path");
            tc.verifyNotEqual(A.checksum(1), A.checksum(2));
            tc.verifyEqual(A.produced_by_event_id(2), ev.bundle_id, "a file of the same event");
            D = tc.Fake.Dispositions;
            tc.verifyEqual([D.artifact_id, D.disposition, D.successor_artifact_id], ...
                [old.artifact_id, "replaced", A.artifact_id(2)]);
            be = labclient.DB.connect();
            P = be.artifacts(struct("PresentOnly", true));
            tc.verifyEqual(P.artifact_id, A.artifact_id(2), "only the new bytes are present");

            labclient.Outbox.move(fb.bundle_id, "pending");   % sent again: nothing twice
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(height(tc.Fake.Artifacts), 2);
            tc.verifyEqual(height(tc.Fake.Dispositions), 1);

            % an earlier file the database does not have: noted, not an error
            it2 = labclient.Bundles.item(f, Role="raw", Kind="session", ArtifactId=labclient.Bundles.newId(), ...
                Root="nas", Rel="rig/other.mat", Replaces=labclient.Bundles.newId(), Sha256=repmat('b', 1, 64));
            fb2 = labclient.Bundles.files(Tool=LabClientTests.Tool, EventId=ev.bundle_id, Outputs=it2);
            labclient.Outbox.put(fb2);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(fb2.bundle_id), "done");
            tc.verifySubstring(labclient.Outbox.note(fb2.bundle_id, "done").reason, "not marked replaced");
        end

        function aFileSavedAgainAndAgainNamingItsFirstVersion(tc)
            % a toolbox that names the FIRST version as the one replaced, every time it saves
            rel = "rig/again.mat";
            ev = tc.record(tc.file(rel, 1:50), Subject="SUBJ-1");
            labclient.Outbox.put(ev);
            labclient.Sync.flush(Budget=10);
            a0 = tc.Fake.Artifacts.artifact_id(1);
            t0 = datetime(2026, 11, 18, 9, 0, 0, "TimeZone", "America/New_York");
            be = labclient.DB.connect();
            here = struct("StorageRootId", 1, "RelativePath", rel, "PresentOnly", true);

            [fb1, a1] = tc.savedAgain(ev, rel, 1:60, a0, t0 + minutes(1));
            labclient.Outbox.put(fb1);
            labclient.Sync.flush(Budget=10);
            [fb2, a2] = tc.savedAgain(ev, rel, 1:70, a0, t0 + minutes(2));   % still names the first
            labclient.Outbox.put(fb2);
            r = labclient.Sync.flush(Budget=10);
            tc.verifyEqual(r.sent, 1, r.message);
            tc.verifyEqual(labclient.Outbox.stateOf(fb2.bundle_id), "done");
            D = tc.Fake.Dispositions;
            tc.verifyEqual([D.artifact_id, D.disposition, D.successor_artifact_id], ...
                [a0, "replaced", a1; a1, "replaced", a2], "each version replaced by the next, and nothing else");
            tc.verifyEqual(be.artifacts(here).artifact_id, a2, "one present file at the path: the newest");
            tc.verifySubstring(labclient.Outbox.note(fb2.bundle_id, "done").reason, "its present version " + a1);

            for id = [fb1.bundle_id, fb2.bundle_id]   % sent again, either one: nothing twice
                labclient.Outbox.move(id, "pending");
                labclient.Sync.flush(Budget=10);
            end
            tc.verifyEqual(height(tc.Fake.Artifacts), 3);
            tc.verifyEqual(height(tc.Fake.Dispositions), 2);

            [fb3, a3] = tc.savedAgain(ev, rel, 1:80, a0, t0 + minutes(3));   % followed over two replacements
            labclient.Outbox.put(fb3);
            labclient.Sync.flush(Budget=10);
            D = tc.Fake.Dispositions;
            tc.verifyEqual(height(D), 3);
            tc.verifyEqual([D.artifact_id(3), D.disposition(3), D.successor_artifact_id(3)], [a2, "replaced", a3]);
            tc.verifyEqual(be.artifacts(here).artifact_id, a3);

            % the version at the path was deleted since: nothing of the chain is there to replace
            be.addDisposition(struct("ArtifactId", a3, "Disposition", "deleted", "SuccessorArtifactId", "", ...
                "OccurredAt", t0 + minutes(4), "Note", "cleaned up", "AttributesJson", "{}"));
            [fb4, a4] = tc.savedAgain(ev, rel, 1:90, a0, t0 + minutes(5));
            labclient.Outbox.put(fb4);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(fb4.bundle_id), "done", "left alone, not an error");
            tc.verifyEqual(height(tc.Fake.Dispositions), 4, "nothing recorded for a chain that ends in a deleted file");
            tc.verifyEqual(be.artifacts(here).artifact_id, a4, "the deleted file is not present; the new one is");
        end

        function aReplacementSentAfterANewerOneIsTheOneReplaced(tc)
            % three saves of one path, each naming the first version; the third is sent before the second
            rel = "rig/late.mat";
            ev = tc.record(tc.file(rel, 1:50), Subject="SUBJ-1");
            labclient.Outbox.put(ev);
            labclient.Sync.flush(Budget=10);
            a0 = tc.Fake.Artifacts.artifact_id(1);
            t0 = datetime(2026, 11, 18, 9, 0, 0, "TimeZone", "America/New_York");
            be = labclient.DB.connect();
            here = struct("StorageRootId", 1, "RelativePath", rel, "PresentOnly", true);
            [fb2, a1] = tc.savedAgain(ev, rel, 1:60, a0, t0 + minutes(1));   % captured, and kept back
            [fb3, a2] = tc.savedAgain(ev, rel, 1:70, a0, t0 + minutes(2));   % the bytes on disk now
            labclient.Outbox.put(fb3);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(be.artifacts(here).artifact_id, a2);

            labclient.Outbox.put(fb2);   % the earlier save arrives late
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(fb2.bundle_id), "done");
            D = tc.Fake.Dispositions;
            tc.verifyEqual([D.artifact_id, D.disposition, D.successor_artifact_id], ...
                [a0, "replaced", a2; a1, "replaced", a2], "the late, earlier version is the one replaced");
            tc.verifyTrue(D.occurred_at(2) == t0 + minutes(2), "when the newer version took the place");
            tc.verifyEqual(be.artifacts(here).artifact_id, a2, "the newest bytes stay the present file");
            tc.verifySubstring(labclient.Outbox.note(fb2.bundle_id, "done").reason, "was sent first");

            for id = [fb2.bundle_id, fb3.bundle_id]   % sent again, either one: nothing twice
                labclient.Outbox.move(id, "pending");
                labclient.Sync.flush(Budget=10);
            end
            tc.verifyEqual(height(tc.Fake.Artifacts), 3);
            tc.verifyEqual(height(tc.Fake.Dispositions), 2);

            [fb4, a3] = tc.savedAgain(ev, rel, 1:80, a0, t0 + minutes(3));   % in order again: replaces the newest
            labclient.Outbox.put(fb4);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(be.artifacts(here).artifact_id, a3);
            tc.verifyEqual(height(tc.Fake.Dispositions), 3);
        end

        function aReplacementWhoseTimeCannotBeReadIsLeft(tc)
            % the order of two versions is told by when each took the place; from a backend
            % that does not say when, neither is touched
            rel = "rig/untimed.mat";
            ev = tc.record(tc.file(rel, 1:50), Subject="SUBJ-1");
            labclient.Outbox.put(ev);
            labclient.Sync.flush(Budget=10);
            a0 = tc.Fake.Artifacts.artifact_id(1);
            t0 = datetime(2026, 11, 18, 9, 0, 0, "TimeZone", "America/New_York");
            [fb1, a1] = tc.savedAgain(ev, rel, 1:60, a0, t0 + minutes(1));
            labclient.Outbox.put(fb1);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(height(tc.Fake.Dispositions), 1, "the first replaced by the second, as ever");
            tc.Fake.DispositionTimes = false;
            [fb2, a2] = tc.savedAgain(ev, rel, 1:70, a0, t0 + minutes(2));
            labclient.Outbox.put(fb2);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(fb2.bundle_id), "done", "left, not an error");
            tc.verifyEqual(height(tc.Fake.Dispositions), 1, "nothing recorded when the order cannot be told");
            tc.verifySubstring(labclient.Outbox.note(fb2.bundle_id, "done").reason, "could not be read");
            be = labclient.DB.connect();
            P = be.artifacts(struct("StorageRootId", 1, "RelativePath", rel, "PresentOnly", true));
            tc.verifyEqual(sort(P.artifact_id), sort([a1; a2]), "both stay present, as before this rule: reported, not guessed");
        end

        function aFilesRecordWaitsForItsEventAndHoldsAWrongCopy(tc)
            f = tc.file("rig/w.mat", 1:50);
            ev = tc.record(tc.file("rig/w0.mat", 1:20), Subject="SUBJ-1");
            it = labclient.Bundles.item(f, Role="derived", Kind="x", ArtifactId=labclient.Bundles.newId(), ...
                Root="nas", Rel="rig/w.mat", Sha256=labclient.fileSha256(f), ...
                Attributes=struct("copied_from_sha256", repmat('c', 1, 64)));
            fb = labclient.Bundles.files(Tool=LabClientTests.Tool, EventId=ev.bundle_id, Artifacts=it);
            labclient.Outbox.put(fb);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(fb.bundle_id), "pending", "its event is not in the database yet");
            tc.verifySubstring(labclient.Outbox.note(fb.bundle_id, "pending").reason, "waiting");
            labclient.Outbox.put(ev);
            labclient.Sync.flush(Budget=10);   % the event goes, then the files record is looked at again
            labclient.Outbox.move(fb.bundle_id, "pending");
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(fb.bundle_id), "held", "a copy that is not its source's bytes");
            tc.verifySubstring(labclient.Outbox.note(fb.bundle_id, "held").reason, "not the bytes of the file it copies");
        end

        function aCopyThatOverwroteAFileIsFinishedWhenSentAgain(tc)
            % the send stopped after the copy was registered and before what it overwrote was marked replaced
            rel = "rig/ov.mat";
            ev = tc.record(tc.file(rel, 1:50), Subject="SUBJ-1");
            labclient.Outbox.put(ev);
            labclient.Sync.flush(Budget=10);
            a0 = tc.Fake.Artifacts.artifact_id(1);
            f = tc.file(rel, 1:70);   % a copy written over it
            id = labclient.Bundles.newId();
            it = labclient.Bundles.item(f, Role="raw", Kind="session", ArtifactId=id, Root="nas", Rel=rel, ...
                Sha256=labclient.fileSha256(f), Attributes=struct("overwrote", true));
            fb = labclient.Bundles.files(Tool=LabClientTests.Tool, EventId=ev.bundle_id, Outputs=it);
            labclient.Outbox.put(fb);
            tc.Fake.Fail = struct("Method", "addDisposition", "Identifier", "labclient:Refused", ...
                "Message", "cut off (fake)", "AfterWrite", false);
            labclient.Sync.flush(Budget=10);
            tc.assertEqual(labclient.Outbox.stateOf(fb.bundle_id), "failed");
            tc.assertEqual(height(tc.Fake.Artifacts), 2, "the copy was registered");
            tc.assertEqual(height(tc.Fake.Dispositions), 0, "what it overwrote was not marked");

            labclient.Outbox.move(fb.bundle_id, "pending", Reason="tried again by the test");
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(fb.bundle_id), "done");
            D = tc.Fake.Dispositions;
            tc.verifyEqual([D.artifact_id, D.disposition, D.successor_artifact_id], [a0, "replaced", id], ...
                "finished when sent again");
            be = labclient.DB.connect();
            P = be.artifacts(struct("StorageRootId", 1, "RelativePath", rel, "PresentOnly", true));
            tc.verifyEqual(P.artifact_id, id, "one present file at the path");
            labclient.Outbox.move(fb.bundle_id, "pending");   % and again: nothing twice
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(height(tc.Fake.Dispositions), 1);
        end

        function aFilesRecordWithoutFileIdsIsFinishedWhenSentAgain(tc)
            % An item made without ArtifactId= has no id: its file gets the backend's, as the
            % database gives one. The send stopped after the file was registered and before what it
            % overwrote was marked replaced: sent again, the file is found by its place and bytes
            % (never registered twice) and what was left is finished.
            rel = "rig/noid-ov.mat";
            ev = tc.record(tc.file(rel, 1:50), Subject="SUBJ-1");
            labclient.Outbox.put(ev);
            labclient.Sync.flush(Budget=10);
            a0 = tc.Fake.Artifacts.artifact_id(1);
            f = tc.file(rel, 1:70);   % a copy written over it
            it = labclient.Bundles.item(f, Role="raw", Kind="session", Root="nas", Rel=rel, ...
                Sha256=labclient.fileSha256(f), Attributes=struct("overwrote", true));
            tc.assertEqual(it.artifact_id, "", "no id minted for the file");
            fb = labclient.Bundles.files(Tool=LabClientTests.Tool, EventId=ev.bundle_id, Outputs=it);
            labclient.Outbox.put(fb);
            tc.Fake.Fail = struct("Method", "addDisposition", "Identifier", "labclient:Refused", ...
                "Message", "cut off (fake)", "AfterWrite", false);
            labclient.Sync.flush(Budget=10);
            tc.assertEqual(labclient.Outbox.stateOf(fb.bundle_id), "failed");
            tc.assertEqual(height(tc.Fake.Artifacts), 2, "the copy was registered");
            id = tc.Fake.Artifacts.artifact_id(2);
            tc.verifyGreaterThan(strlength(id), 0, "under an id the backend gave it");
            tc.verifyEqual(tc.Fake.Artifacts.produced_by_event_id(2), ev.bundle_id);
            tc.assertEqual(height(tc.Fake.Dispositions), 0, "what it overwrote was not marked");

            labclient.Outbox.move(fb.bundle_id, "pending", Reason="tried again by the test");
            labclient.Sync.flush(Budget=10);
            st = labclient.Outbox.stateOf(fb.bundle_id);
            tc.verifyEqual(st, "done", labclient.Outbox.note(fb.bundle_id, st).reason);
            tc.verifyEqual(height(tc.Fake.Artifacts), 2, "no second row for the file");
            D = tc.Fake.Dispositions;
            tc.verifyEqual([D.artifact_id, D.disposition, D.successor_artifact_id], [a0, "replaced", id], ...
                "finished when sent again");
            labclient.Outbox.move(fb.bundle_id, "pending");   % and again: nothing twice
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(fb.bundle_id), "done");
            tc.verifyEqual(height(tc.Fake.Artifacts), 2);
            tc.verifyEqual(height(tc.Fake.Dispositions), 1);

            % the fake backend takes "" for an id as the database does: none to look for, one to give
            be = labclient.DB.connect();
            tc.verifyError(@() be.artifacts(struct("ArtifactId", "")), "labclient:Refused");
            tc.verifyEqual(height(be.artifacts(struct("ArtifactId", id))), 1);
        end

        function aSessionAnotherMatlabMadeFirstIsUsed(tc)
            % Two MATLABs send records of one new dataset at once: both find no session of the
            % folder and both make one. The second is refused as a duplicate, with the session
            % there; its record is sent under that session, not failed.
            tc.registerTool(LabClientTests.DatasetTool);
            f = tc.file("sessions/race/beh.mat", 101:190);
            b = tc.record(f, Dataset=tc.datasetBlock("race", "SUBJ-1"));
            labclient.Outbox.put(b);
            tc.Fake.Fail = struct("Method", "addSession", "Identifier", "labclient:Refused", ...
                "Message", "ERROR: duplicate key value violates unique constraint (fake)", ...
                "AfterWrite", true);
            r = labclient.Sync.flush(Budget=10);
            tc.verifyEqual(r.sent, 1, r.message);
            tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "done");
            tc.verifyEmpty(tc.Fake.Fail, "the refusal was met");
            tc.verifyEqual(height(tc.Fake.Sessions), 1, "one session, the one made first");
            tc.verifyEqual(string(tc.Fake.Events(1).session_id), tc.Fake.Sessions.session_id(1), ...
                "the record is under that session");

            % A refusal with no session of the folder behind it is the record's failure, as before.
            f2 = tc.file("sessions/race2/beh.mat", 201:290);
            b2 = tc.record(f2, Dataset=tc.datasetBlock("race2", "SUBJ-1"));
            labclient.Outbox.put(b2);
            tc.Fake.Fail = struct("Method", "addSession", "Identifier", "labclient:Refused", ...
                "Message", "ERROR: permission denied for table session (fake)", "AfterWrite", false);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(b2.bundle_id), "failed");
            tc.verifyEqual(height(tc.Fake.Sessions), 1, "no session was made for it");
        end

        % ---- sending: copies of a file already in the database, from either toolbox --------------------

        function aNoDatasetRecordOfAFileAlreadyThereIsACopyOfItsEvent(tc)
            % a dataset record of one toolbox first, then another toolbox's record of no dataset, of the same bytes
            tc.registerTool("tool_x");
            f1 = tc.file("sessions/a/beh.mat", 1:90);
            ds = tc.datasetBlock("a", "SUBJ-1");
            b1 = tc.record(f1, Dataset=ds);
            labclient.Outbox.put(b1);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(b1.bundle_id), "done");
            S = tc.Fake.Sessions.session_id;
            tc.verifyEqual(height(tc.Fake.Sessions), 1, "the dataset record made its session");

            f2 = tc.file("rig/beh_copy.mat", 1:90);   % byte for byte the same file
            b2 = tc.record(f2, Subject="SUBJ-1");
            labclient.Outbox.put(b2);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(b2.bundle_id), "done");
            tc.verifySubstring(labclient.Outbox.note(b2.bundle_id, "done").reason, "a copy of the behavior");
            tc.verifyEqual(sum(string({tc.Fake.Events.event_type}) == "behavior"), 1, "no second behavior event");
            A = tc.Fake.Artifacts;
            tc.verifyEqual(height(A), 2);
            tc.verifyTrue(all(A.produced_by_event_id == b1.bundle_id), "both are files of the first event");
            tc.verifyTrue(all(A.session_id == S));
            a = jsondecode(char(A.attributes(2)));
            tc.verifyEqual(string(a.copied_from), A.artifact_id(1));
            tc.verifyEqual(string(a.copy_recorded_as), b2.bundle_id);

            % a record of the same bytes naming another subject is not filed under this one's event
            f3 = tc.file("rig/beh_copy2.mat", 1:90);
            b3 = tc.record(f3, Subject="SUBJ-2");
            labclient.Outbox.put(b3);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(b3.bundle_id), "held");
            tc.verifySubstring(labclient.Outbox.note(b3.bundle_id, "held").reason, "subject SUBJ-1");
        end

        function aDatasetRecordOfAFileAlreadyThereIsACopyOfAnEventWithNoSession(tc)
            % a record of no dataset first, then another toolbox's dataset record of the same bytes
            tc.registerTool("tool_x");
            f1 = tc.file("rig/e1.mat", 1:90);
            b1 = tc.record(f1, Subject="SUBJ-1");
            labclient.Outbox.put(b1);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(b1.bundle_id), "done");
            tc.verifyEmpty(tc.Fake.Sessions);

            f2 = tc.file("sessions/b/beh.mat", 1:90);
            ds = tc.datasetBlock("b", "SUBJ-1");
            b2 = tc.record(f2, Dataset=ds);
            labclient.Outbox.put(b2);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(b2.bundle_id), "done");
            tc.verifySubstring(labclient.Outbox.note(b2.bundle_id, "done").reason, "a copy of the behavior");
            tc.verifyEqual(sum(string({tc.Fake.Events.event_type}) == "behavior"), 1, "no second behavior event");
            A = tc.Fake.Artifacts;
            tc.verifyTrue(all(A.produced_by_event_id == b1.bundle_id));
            tc.verifyEqual(tc.called("copyOfSession"), 0, "an event with no session gives the folder none");
        end

        function aRecordOfTheFilesOfAWithdrawnEventIsHeld(tc)
            % an event entered in error is retracted and its files stay active rows: the same recording,
            % recorded again for the right subject, is not absorbed as a "copy" of the withdrawn event
            b1 = tc.record(tc.file("rig/wrong.mat", 1:77), Subject="SUBJ-1");
            labclient.Outbox.put(b1);
            labclient.Sync.flush(Budget=10);
            tc.assertEqual(labclient.Outbox.stateOf(b1.bundle_id), "done");
            tc.Fake.Retracted(end + 1, 1) = b1.bundle_id;
            b2 = tc.record(tc.file("rig/right.mat", 1:77), Subject="SUBJ-2");   % the same bytes
            labclient.Outbox.put(b2);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(b2.bundle_id), "held");
            tc.verifySubstring(labclient.Outbox.note(b2.bundle_id, "held").reason, ...
                "event " + b1.bundle_id + ", which was retracted");
            tc.verifyEqual(height(tc.Fake.Artifacts), 1, "nothing filed under the withdrawn event");
            tc.verifyEqual(numel(tc.Fake.Events), 1, "nor recorded beside it");

            % corrected while its files stayed with it: held as well
            b3 = tc.record(tc.file("rig/first.mat", 1:78), Subject="SUBJ-1");
            b4 = tc.record(tc.file("rig/fixed.mat", 1:79), Subject="SUBJ-1");   % stands for its correction
            labclient.Outbox.put(b3);
            labclient.Outbox.put(b4);
            labclient.Sync.flush(Budget=10);
            tc.assertEqual(numel(tc.Fake.Events), 3);
            tc.Fake.Superseded = [tc.Fake.Superseded; table(b3.bundle_id, b4.bundle_id, ...
                'VariableNames', {'event_id', 'superseded_by'})];
            b5 = tc.record(tc.file("rig/again.mat", 1:78), Subject="SUBJ-1");
            labclient.Outbox.put(b5);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(b5.bundle_id), "held");
            tc.verifySubstring(labclient.Outbox.note(b5.bundle_id, "held").reason, ...
                "its version in force is " + b4.bundle_id);
            tc.verifyFalse(any(tc.Fake.Artifacts.artifact_id == b5.record.outputs(1).artifact_id));
        end

        function aCopyKeepsItsOtherFilesAndItsInputs(tc)
            % a copy of a recording is that recording: nothing it names is dropped -- its other files become
            % the event's files too, and what it read becomes the event's inputs
            p = tc.record(tc.file("rig/protocol.mat", 1:21), Subject="SUBJ-1");
            b1 = tc.record(tc.file("rig/k.mat", 1:91), Subject="SUBJ-1");
            labclient.Outbox.put(p);
            labclient.Outbox.put(b1);
            labclient.Sync.flush(Budget=10);
            tc.assertEqual([labclient.Outbox.stateOf(p.bundle_id), labclient.Outbox.stateOf(b1.bundle_id)], ["done", "done"]);
            pid = p.record.outputs(1).artifact_id;
            raw = tc.file("copy/k.mat", 1:91);   % byte for byte b1's raw file
            summary = tc.file("copy/k_summary.csv", uint8('trials,12'));
            outs = [labclient.Bundles.item(raw, Role="raw", Kind="session", ArtifactId=labclient.Bundles.newId(), ...
                    Sha256=labclient.fileSha256(raw), Root="nas", Rel="copy/k.mat"), ...
                labclient.Bundles.item(summary, Role="derived", Kind="summary", ArtifactId=labclient.Bundles.newId(), ...
                    Sha256=labclient.fileSha256(summary), Root="nas", Rel="copy/k_summary.csv")];
            in = labclient.Bundles.item(fullfile(tc.Top, "rig", "protocol.mat"), Role="protocol", ArtifactId=pid);
            b2 = labclient.Bundles.seal(labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=labclient.Bundles.newId(), EventType="behavior", ...
                OccurredAt=LabClientTests.At, SubjectId="SUBJ-1", Detail=struct("task", "detect"), ...
                Outputs=outs, Inputs=in));
            labclient.Outbox.put(b2);
            labclient.Sync.flush(Budget=10);
            st = labclient.Outbox.stateOf(b2.bundle_id);
            tc.assertEqual(st, "done", labclient.Outbox.note(b2.bundle_id, st).reason);
            tc.verifySubstring(labclient.Outbox.note(b2.bundle_id, "done").reason, "a copy of the behavior");
            A = tc.Fake.Artifacts;
            mine = A(ismember(A.artifact_id, [outs.artifact_id]), :);
            tc.verifyEqual(height(mine), 2, "both of its files are registered");
            tc.verifyTrue(all(mine.produced_by_event_id == b1.bundle_id), "as files of the event it is a copy of");
            s = jsondecode(char(mine.attributes(mine.artifact_id == outs(2).artifact_id)));
            tc.verifyEqual(string(s.copy_of_event), b1.bundle_id);
            tc.verifyEqual(string(s.copy_recorded_as), b2.bundle_id);
            tc.verifyFalse(isfield(s, "copied_from"), "bytes the event has no file of: no source named");
            tc.verifyEqual(numel(tc.Fake.Events), 2, "no third event");
            I = tc.Fake.Inputs;
            tc.verifyEqual([I.event_id, I.artifact_id, I.role], [b1.bundle_id, pid, "protocol"], ...
                "what it read is an input of that event");
        end

        function aDatasetRecordOfAnotherSubjectIsNotFiledAsACopy(tc)
            % the folder of SUBJ-2 holds byte for byte SUBJ-1's file: not filed under SUBJ-1's event,
            % and the folder's session file is not given SUBJ-1's session
            tc.registerTool("tool_x");
            b1 = tc.record(tc.file("sessions/s1/beh.mat", 1:66), Dataset=tc.datasetBlock("s1", "SUBJ-1"));
            labclient.Outbox.put(b1);
            labclient.Sync.flush(Budget=10);
            tc.assertEqual(labclient.Outbox.stateOf(b1.bundle_id), "done");
            b2 = tc.record(tc.file("sessions/s2/beh.mat", 1:66), Dataset=tc.datasetBlock("s2", "SUBJ-2"));
            labclient.Outbox.put(b2);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(b2.bundle_id), "held");
            why = labclient.Outbox.note(b2.bundle_id, "held").reason;
            tc.verifySubstring(why, "which is subject SUBJ-1's, not SUBJ-2's");
            tc.verifySubstring(why, "its folder's name");
            tc.verifyEqual(tc.called("copyOfSession"), 0, "the folder's session file is left as it was");
            tc.verifyEqual(height(tc.Fake.Artifacts), 1);
        end

        function aFolderWhoseRecordingIsAnotherSubjectsDoesNotTakeItsSession(tc)
            % SUBJ-2's folder holds a recording that is byte for byte SUBJ-1's. The recording's own
            % record is held (not filed as a copy), and so is a later record of the folder: it is
            % never filed under SUBJ-1's session, and the folder's session file is left as it is.
            tc.registerTool("tool_x");
            rec = @(f, ds) labclient.Bundles.seal(labclient.Bundles.event(Tool=LabClientTests.DatasetTool, ...
                EventId=labclient.Bundles.newId(), EventType="recording", OccurredAt=labclient.Bundles.now(), ...
                Detail=struct("modality", "ephys", "n_channels", 64), Dataset=ds, ...
                Outputs=labclient.Bundles.item(f, Role="raw", Kind="raw", ArtifactId=labclient.Bundles.newId(), ...
                Sha256=labclient.fileSha256(f), Root="nas", ...
                Rel=string(strrep(extractAfter(f, strlength(tc.Top) + 1), "\", "/")))));
            r1 = rec(tc.file("sessions/t1/rec.dat", 1:67), tc.datasetBlock("t1", "SUBJ-1"));
            labclient.Outbox.put(r1);
            labclient.Sync.flush(Budget=10);
            st = labclient.Outbox.stateOf(r1.bundle_id);
            tc.assertEqual(st, "done", labclient.Outbox.note(r1.bundle_id, st).reason);
            tc.assertEqual(height(tc.Fake.Sessions), 1, "SUBJ-1's recording made its session");
            s1 = tc.Fake.Sessions.session_id(1);

            ds2 = tc.datasetBlock("t2", "SUBJ-2");
            r2 = rec(tc.file("sessions/t2/rec.dat", 1:67), ds2);   % byte for byte SUBJ-1's recording
            labclient.Outbox.put(r2);
            labclient.Sync.flush(Budget=10);
            tc.assertEqual(labclient.Outbox.stateOf(r2.bundle_id), "held", "the recording's own record is held");
            tc.verifySubstring(labclient.Outbox.note(r2.bundle_id, "held").reason, "which is subject SUBJ-1's, not SUBJ-2's");

            % the folder's session file names its recording, whose record waits here
            tc.Sessions(char(ds2.folder + "|" + ds2.name)) = struct("session_id", "", "subject_id", "", ...
                "recording_event_id", r2.bundle_id);
            later = tc.record(tc.file("sessions/t2/beh.mat", 1:31), Dataset=ds2);   % a later record of the folder
            labclient.Outbox.put(later);
            labclient.Sync.flush(Budget=10);
            st = labclient.Outbox.stateOf(later.bundle_id);
            tc.assertEqual(st, "held", labclient.Outbox.note(later.bundle_id, st).reason);
            why = labclient.Outbox.note(later.bundle_id, "held").reason;
            tc.verifySubstring(why, "recording event " + r1.bundle_id);
            tc.verifySubstring(why, "which is subject SUBJ-1's, not SUBJ-2's");
            tc.verifySubstring(why, "its folder's name");
            tc.verifyEqual(tc.called("copyOfSession"), 0, "the folder's session file is left as it was");
            tc.verifyEqual(tc.Fake.Sessions.session_id, s1, "no session made, and SUBJ-1's not taken");
            tc.verifyEqual(string({tc.Fake.Events.event_id}), r1.bundle_id, "nothing filed under another animal's session");
            tc.verifyEqual(height(tc.Fake.Artifacts), 1);
        end

        function aCopyThatSaysSomethingElseIsHeldForAPerson(tc)
            % byte for byte the file of an event, with another time or another value of a column both
            % give: the database would keep the first sender's and the second's would be lost to it.
            % Nothing is sent, the reason has both values, and a person decides.
            first = tc.record(tc.file("rig/d.mat", 1:55), Subject="SUBJ-1");
            labclient.Outbox.put(first);
            labclient.Sync.flush(Budget=10);
            other = tc.record(tc.file("server/d.mat", 1:55), Subject="SUBJ-1", At="2026-07-02T10:05:00.000000-04:00", ...
                Detail=struct("task", "detect", "trials_completed", 14, "stage", "3"));
            labclient.Outbox.put(other);
            labclient.Sync.flush(Budget=10);
            id = other.bundle_id;
            tc.assertEqual(labclient.Outbox.stateOf(id), "held");
            n = labclient.Outbox.note(id, "held");
            tc.verifyEqual(n.flags, labclient.Sync.CopyDiffers);
            tc.verifySubstring(n.reason, "behavior event " + first.bundle_id);
            tc.verifySubstring(n.reason, "time 2026-07-02T");
            tc.verifySubstring(n.reason, "trials_completed 14 in this record, 12 in the database");
            tc.verifyFalse(contains(n.reason, "stage"), "a column only one of them gives is no disagreement");
            tc.verifyFalse(contains(n.reason, "task"), "nor is one with the same value");
            tc.verifyEqual(height(tc.Fake.Artifacts), 1, "nothing of it was sent");
            tc.verifyEqual(labclient.Outbox.counts().held, 1, "it needs a person: the lamp counts it");

            % released as it is, it is compared again, and held again
            p = labclient.Panel.open(Visible=false);
            tc.addTeardown(@() p.close());
            p.release(id);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(id), "held");
            tc.verifyEqual(height(tc.Fake.Artifacts), 1);

            % "File as copy" is for such a record only
            nobody = tc.record(tc.file("rig/nobody.mat", 1:56), Subject="SUBJ-9");
            labclient.Outbox.put(nobody);
            labclient.Sync.flush(Budget=10);
            p.release([nobody.bundle_id, id], AsCopy=true);
            tc.verifyEqual(labclient.Outbox.stateOf(nobody.bundle_id), "held", "held for its subject: left");
            tc.verifySubstring(string(p.Ctl.Message.Text), "1 record(s) left held");
            tc.verifyEqual(labclient.Outbox.stateOf(id), "pending");
            labclient.Sync.flush(Budget=10);
            tc.assertEqual(labclient.Outbox.stateOf(id), "done");
            n = labclient.Outbox.note(id, "done");
            tc.verifySubstring(n.reason, "a copy of the behavior " + first.bundle_id);
            tc.verifySubstring(n.reason, "trials_completed 14 in this record, 12 in the database", ...
                "the note says which values the database does not hold");
            tc.verifyEqual(tc.Fake.Artifacts.produced_by_event_id, [first.bundle_id; first.bundle_id]);
            tc.verifyEqual(tc.Fake.Events(1).detail.trials_completed, 12, "the event keeps its own values");
            tc.verifyEqual(numel(tc.Fake.Events), 1);
        end

        function aLaterRecordWaitsWhileItsFoldersRecordingIsUndecided(tc)
            % the folder's recording has another recording's files and says something else: a later record
            % of the folder neither takes that session nor makes one before a person decided
            tc.registerTool("tool_x");
            r1 = tc.recording(tc.file("SUBJ-1/u1/rec.dat", 1:61), "u1", "SUBJ-1");
            labclient.Outbox.put(r1);
            labclient.Sync.flush(Budget=10);
            tc.assertEqual(labclient.Outbox.stateOf(r1.bundle_id), "done");
            r2 = tc.recording(tc.file("SUBJ-1/u2/rec.dat", 1:61), "u2", "SUBJ-1");
            r2.record.event.detail.n_channels = 32;
            r2.digest = "";
            r2 = labclient.Bundles.seal(r2);
            ds2 = r2.record.dataset;
            tc.Sessions(char(ds2.folder + "|" + ds2.name)) = struct("session_id", "", "subject_id", "", ...
                "recording_event_id", r2.bundle_id);
            later = tc.record(tc.file("SUBJ-1/u2/beh.mat", 1:62), Dataset=ds2);
            labclient.Outbox.put(r2);
            labclient.Outbox.put(later);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(r2.bundle_id), "held");
            tc.assertEqual(labclient.Outbox.stateOf(later.bundle_id), "pending");
            tc.verifySubstring(labclient.Outbox.note(later.bundle_id, "pending").reason, "waiting: the folder's recording");
            tc.verifyEqual(tc.called("copyOfSession"), 0);
            tc.verifyEqual(height(tc.Fake.Sessions), 1);

            % decided: the folder takes the recording's session, and the record that waited goes to it
            labclient.Outbox.move(r2.bundle_id, "pending", Reason="decided", Flags=labclient.Sync.FileAsCopy);
            labclient.Sync.flush(Budget=10);
            tc.assertEqual(labclient.Outbox.stateOf(r2.bundle_id), "done");
            labclient.Sync.flush(Budget=10);
            st = labclient.Outbox.stateOf(later.bundle_id);
            tc.assertEqual(st, "done", labclient.Outbox.note(later.bundle_id, st).reason);
            tc.verifyEqual(tc.Fake.Events(end).session_id, tc.Fake.Sessions.session_id(1));
        end

        function aBehaviorRecordOfARecordingsFileIsAnEventOfItsOwn(tc)
            % one file that a recording and a behavior session both name: the behavior record is no
            % copy of the recording, and its detail reaches the database
            tc.registerTool(LabClientTests.DatasetTool);
            f = tc.file("rig/both.mat", 1:88);
            r = tc.recording(f, "both", "SUBJ-1");
            b = tc.record(f, Subject="SUBJ-1", Notes="worked well");
            labclient.Outbox.put(r);
            labclient.Outbox.put(b);
            labclient.Sync.flush(Budget=10);
            st = labclient.Outbox.stateOf(b.bundle_id);
            tc.assertEqual(st, "done", labclient.Outbox.note(b.bundle_id, st).reason);
            tc.verifyFalse(contains(labclient.Outbox.note(b.bundle_id, "done").reason, "a copy of"));
            tc.assertEqual(string({tc.Fake.Events.event_type}), ["recording", "behavior"]);
            e = tc.Fake.Events(2);
            tc.verifyEqual([e.event_id, e.notes], [b.bundle_id, "worked well"]);
            tc.verifyEqual(e.detail.trials_completed, 12);
            tc.verifyEqual(height(tc.Fake.Artifacts), 1, "one row for the one file");

            % at another place: its own event too, with a file of its own
            c = tc.record(tc.file("rig/both_behavior.mat", 1:88), Subject="SUBJ-1");
            labclient.Outbox.put(c);
            labclient.Sync.flush(Budget=10);
            tc.assertEqual(numel(tc.Fake.Events), 3);
            tc.verifyEqual(tc.Fake.Artifacts.produced_by_event_id(2), c.bundle_id);
        end

        function anEmptyFileMakesNoRecordACopy(tc)
            % every file with no bytes has the same SHA-256
            a = tc.record(tc.file("rig/empty1.mat", []), Subject="SUBJ-1");
            b = tc.record(tc.file("rig/empty2.mat", []), Subject="SUBJ-1");
            tc.assertEqual(a.record.outputs.sha256, labclient.Sync.EmptySha256);
            labclient.Outbox.put(a);
            labclient.Outbox.put(b);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(string({tc.Fake.Events.event_id}), [a.bundle_id, b.bundle_id], "two sessions, two events");
            tc.verifyEqual(tc.Fake.Artifacts.produced_by_event_id, [a.bundle_id; b.bundle_id]);

            % beside a file that has bytes it does not keep a copy from being found
            two = @(folder) [tc.record(tc.file(folder + "/x.dat", 1:71), Subject="SUBJ-1").record.outputs, ...
                tc.record(tc.file(folder + "/log.txt", []), Subject="SUBJ-1").record.outputs];
            made = @(items) labclient.Bundles.seal(labclient.Bundles.event(Tool=LabClientTests.Tool, ...
                EventId=labclient.Bundles.newId(), EventType="behavior", OccurredAt=LabClientTests.At, ...
                Detail=struct("task", "detect"), Outputs=items, SubjectId="SUBJ-1"));
            c = made(two("one"));
            d = made(two("two"));
            labclient.Outbox.put(c);
            labclient.Outbox.put(d);
            labclient.Sync.flush(Budget=10);
            tc.assertEqual(labclient.Outbox.stateOf(d.bundle_id), "done");
            tc.verifySubstring(labclient.Outbox.note(d.bundle_id, "done").reason, "a copy of the behavior " + c.bundle_id);
            tc.verifyEqual(sum(tc.Fake.Artifacts.produced_by_event_id == c.bundle_id), 4);
        end

        % ---- tools: one outbox per program, and a MATLAB looks only at the tools registered in it ------------

        function aRecordOfAToolNotRegisteredHereIsNeitherTouchedNorCounted(tc)
            % another program's records wait in its own outbox: this MATLAB does not look at, count or send them
            ghost = tc.record(tc.file("rig/g.mat", 1:40), Subject="SUBJ-1", Tool="ghost_tool");
            mine = tc.record(tc.file("rig/n.mat", 1:41), Subject="SUBJ-2");
            labclient.Outbox.put(ghost);
            labclient.Outbox.put(mine);
            gf = labclient.Outbox.file(ghost.bundle_id, "pending", "ghost_tool");
            tc.verifyTrue(isfile(gf), "in the folder of its own tool");
            tc.verifySubstring(gf, fullfile("tools", "ghost_tool", "outbox", "pending"));
            tc.verifyFalse(labclient.Sync.hasTool("ghost_tool"));
            tc.verifyEqual(labclient.Outbox.counts().pending, 1, "the other program's record is not counted");
            tc.verifyEqual(labclient.Outbox.list().id, mine.bundle_id);
            tc.verifyEqual(labclient.Outbox.stateOf(ghost.bundle_id), "", "not found among the registered tools");
            tc.verifyEmpty(labclient.Outbox.read(ghost.bundle_id));
            before = fileread(gf);
            r = labclient.Sync.flush(Budget=10);
            tc.verifyEqual(r.sent, 1, "only this MATLAB's own record is sent");
            tc.verifyEqual(labclient.Outbox.stateOf(mine.bundle_id), "done");
            tc.verifyTrue(isfile(gf), "untouched: not claimed, not failed");
            tc.verifyEqual(string(fileread(gf)), string(before));
            tc.verifyFalse(isfile(strrep(gf, ".json", ".note.json")), "not even a note");
            be = labclient.DB.connect();
            tc.verifyEqual(labclient.Sync.sendNext(be).outcome, "none");
            tc.verifyEqual(labclient.Outbox.counts().claimed, 0);
            tc.verifyEqual(labclient.Outbox.counts(Tool="ghost_tool").pending, 1, "a tool can be asked for by name");
            tc.verifyEqual(labclient.Outbox.stateOf(ghost.bundle_id, Tool="ghost_tool"), "pending");

            labclient.Sync.registerTool("ghost_tool");   % a MATLAB of that program
            tc.verifyEqual(labclient.Outbox.counts().pending, 1);
            r = labclient.Sync.flush(Budget=10);
            tc.verifyEqual(r.sent, 1);
            tc.verifyEqual(labclient.Outbox.stateOf(ghost.bundle_id), "done");
        end

        function twoToolsInOneMatlabStayApart(tc)
            tc.registerTool("tool_x");
            labclient.Sync.registerTool("other_tool");
            bx = tc.record(tc.file("sessions/a/beh.mat", 1:50), Dataset=tc.datasetBlock("a", "SUBJ-1"));
            bo = tc.record(tc.file("rig/o.mat", 1:51), Subject="SUBJ-2", Tool="other_tool");
            bd = tc.record(tc.file("rig/d.mat", 1:52), Subject="SUBJ-1");   % the default tool
            for b = [bx bo bd]; labclient.Outbox.put(b); end
            T = labclient.Outbox.list();
            tc.verifyEqual(sort(unique(T.tool)).', sort(["other_tool" "tool_x" LabClientTests.Tool]));
            tc.verifyEqual(T.tool(T.id == bx.bundle_id), "tool_x");
            tc.verifyEqual(labclient.Outbox.list(Tool="other_tool").id, bo.bundle_id);
            tc.verifyEqual(labclient.Outbox.counts(Tool="tool_x").pending, 1);
            tc.verifyEqual(labclient.Outbox.counts().pending, 3);
            for b = [bx bo bd]
                tc.verifyEqual(labclient.Outbox.read(b.bundle_id).tool, string(b.tool), "found among the registered tools");
            end
            tc.verifyTrue(isfile(labclient.Outbox.file(bo.bundle_id, "pending", "other_tool")));
            tc.verifyFalse(isfile(labclient.Outbox.file(bo.bundle_id, "pending", "tool_x")));
            % the hash jobs have a folder per tool as well
            tc.verifyNotEqual(labclient.Outbox.root("tool_x"), labclient.Outbox.root("other_tool"));

            labclient.Outbox.move(bo.bundle_id, "held");
            tc.verifyEqual(labclient.Outbox.stateOf(bo.bundle_id), "held");
            tc.verifyEqual(labclient.Outbox.counts(Tool="other_tool").held, 1);
            tc.verifyEqual(labclient.Outbox.counts(Tool="tool_x").held, 0);
            r = labclient.Sync.flush(Budget=10);
            tc.verifyEqual(r.sent, 2, "the held one waits");

            labclient.Sync.unregisterTool("other_tool");   % no longer this MATLAB's
            tc.verifyEqual(labclient.Outbox.counts().held, 0);
            tc.verifyEmpty(labclient.Outbox.list(State="held"));
        end

        function anEdgesRecordMadeBySendingHasTheToolOfItsRecord(tc)
            tc.registerTool("tool_x");
            labclient.Sync.registerTool("other_tool");
            pid = labclient.Bundles.newId();      % an input whose file is not in the database yet
            src = tc.file("rig/in.mat", 1:30);
            in = labclient.Bundles.item(src, Role="raw", Kind="session", ArtifactId=pid, ...
                Sha256=labclient.fileSha256(src), Root="nas", Rel="rig/in.mat");
            f = tc.file("rig/out.mat", 31:60);
            out = labclient.Bundles.item(f, Role="derived", Kind="session", ArtifactId=labclient.Bundles.newId(), ...
                Sha256=labclient.fileSha256(f), Root="nas", Rel="rig/out.mat");
            b = labclient.Bundles.seal(labclient.Bundles.event(Tool="other_tool", EventId=labclient.Bundles.newId(), ...
                EventType="behavior", OccurredAt=labclient.Bundles.now(), ...
                Detail=struct("task", "detect"), Inputs=in, Outputs=out, SubjectId="SUBJ-1"));
            labclient.Outbox.put(b);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "done");
            T = labclient.Outbox.list();
            e = T(T.type == "edges", :);
            tc.verifyEqual(height(e), 1);
            tc.verifyEqual(e.tool, "other_tool", "the edges record has the tool of the record it came from");
            tc.verifyTrue(isfile(labclient.Outbox.file(e.id, "pending", "other_tool")));
        end

        function aRecordOfAnUnknownFormatIsLeftWhereItIsAndCountedAsWaiting(tc)
            folder = labclient.Outbox.root(LabClientTests.Tool);
            odd = fullfile(folder, "pending", labclient.Bundles.newId() + ".json");
            txt = '{"format":"caraslabdb-bundle/9","tool":"tstool","bundle_id":"x","record":{}}';
            fid = fopen(odd, "w"); fwrite(fid, txt); fclose(fid);
            oldFormat = fullfile(folder, "pending", labclient.Bundles.newId() + ".json");
            fid = fopen(oldFormat, "w"); fwrite(fid, strrep(txt, "bundle/9", "bundle/1")); fclose(fid);
            good = tc.record(tc.file("rig/u.mat", 1:20), Subject="SUBJ-1");
            labclient.Outbox.put(good);
            tc.verifyEqual(labclient.Outbox.counts().pending, 3, "the two it cannot read wait, counted");
            tc.verifyEqual(labclient.Outbox.list().id, good.bundle_id, "only a record it reads is listed");
            r = labclient.Sync.flush(Budget=10);
            tc.verifyEqual(r.sent, 1);
            tc.verifyEqual(r.pending, 2, "the unread ones are reported as waiting");
            tc.verifyEqual(labclient.Outbox.counts().pending, 2);
            tc.verifyEqual(string(fileread(odd)), string(txt), "never changed");
            tc.verifyTrue(isfile(oldFormat));
            tc.verifyEqual(labclient.Outbox.recoverStale(MaxAge=0.001), 0);
            [~, id] = fileparts(odd);
            tc.verifyError(@() labclient.Outbox.move(id, "held"), "labclient:Outbox:UnknownFormat");
            tc.verifyEqual(string(fileread(odd)), string(txt));
            tc.verifyFalse(isfile(strrep(odd, ".json", ".note.json")));
            tc.verifyError(@() labclient.Bundles.decode(txt), "labclient:Bundles:Format");
        end

        function aSecondMatlabOfTheSameProgramSharesItsOutbox(tc)
            % two MATLABs of one program: one wins the claim, the other leaves the record alone; a claim whose
            % MATLAB stopped is given back with its note's flags
            b = tc.record(tc.file("rig/s.mat", 1:20), Subject="SUBJ-1");
            labclient.Outbox.put(b);
            mine = labclient.Outbox.claim(b.bundle_id);
            tc.assertNotEmpty(mine);
            tc.verifyEqual(mine.tool, LabClientTests.Tool);
            tc.verifyEmpty(labclient.Outbox.claim(b.bundle_id), "the other MATLAB does not get it");
            tc.verifyEqual(labclient.Sync.sendNext(labclient.DB.connect()).outcome, "none");
            tc.verifyTrue(labclient.Outbox.owns(mine));
            % the other MATLAB finds no sign of life from the owner (its heartbeat file is stale)
            hb = fullfile(labclient.Outbox.root(LabClientTests.Tool), "claimed", b.bundle_id + ".claim.json");
            h = jsondecode(fileread(hb));
            h.beat_at = labclient.Bundles.timeText(datetime("now", "TimeZone", "local") - minutes(10));
            fid = fopen(hb, "w"); fwrite(fid, jsonencode(h)); fclose(fid);
            tc.verifyEqual(labclient.Outbox.recoverStale(), 1);
            tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "pending");
            tc.verifyFalse(labclient.Outbox.owns(mine), "the first owner owns nothing now");
            tc.verifyFalse(labclient.Outbox.finish(mine, "done"), "and its finish changes nothing");
            tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "pending");
            r = labclient.Sync.flush(Budget=10);
            tc.verifyEqual(r.sent, 1);
        end

        function aDatasetRecordOfAToolWithoutHooksWaits(tc)
            labclient.Sync.registerTool("tool_x");   % registered, but with no hooks: it needs none for other records
            tc.verifyTrue(labclient.Sync.hasTool("tool_x"));
            tc.verifyFalse(labclient.Sync.hasHooks("tool_x"));
            b = tc.record(tc.file("sessions/c/beh.mat", 1:40), Dataset=tc.datasetBlock("c", "SUBJ-1"));
            bn = tc.record(tc.file("rig/n.mat", 1:41), Subject="SUBJ-2", Tool="tool_x");   % no dataset: no hooks needed
            labclient.Outbox.put(b);
            labclient.Outbox.put(bn);
            r = labclient.Sync.flush(Budget=10);
            tc.verifyEqual(r.sent, 1);
            tc.verifyEqual(labclient.Outbox.stateOf(bn.bundle_id), "done");
            tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "pending", "untouched: not claimed, not failed");
            tc.verifyEqual(labclient.Outbox.note(b.bundle_id, "pending").reason, "", "not even a note");
            tc.verifyError(@() labclient.Sync.hooks("tool_x"), "labclient:Sync:NoTool");

            tc.registerTool("tool_x");               % the program registers its hooks
            tc.verifyTrue(labclient.Sync.hasHooks("tool_x"));
            r = labclient.Sync.flush(Budget=10);
            tc.verifyEqual(r.sent, 1);
            tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "done");
            tc.verifyEqual(tc.Fake.Sessions.subject_id, "SUBJ-1");
        end

        function aDatasetRecordForAnUnknownSubjectIsAssignedThroughItsToolsHook(tc)
            tc.registerTool("tool_x");
            f = tc.file("sessions/d/beh.mat", 1:33);
            ds = tc.datasetBlock("d", "SUBJ-7");
            b = tc.record(f, Dataset=ds);
            labclient.Outbox.put(b);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "held");
            T = labclient.Sync.subjectHolds();
            tc.verifyEqual([T.folder_id, T.name, T.tool], ["SUBJ-7", "d", "tool_x"]);
            labclient.Sync.release("SUBJ-7", "SUBJ-1", T);
            tc.verifyEqual(tc.called("assignSubject"), 1);
            tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "pending");
            labclient.Sync.unregisterTool("tool_x");
            T2 = T;
            tc.verifyError(@() labclient.Sync.release("SUBJ-7", "SUBJ-1", T2), "labclient:Sync:NoTool");
        end

        function toolsAndTheirHooksAreChecked(tc)
            tc.verifyError(@() labclient.Sync.registerTool("t", struct("readSession", 1)), "labclient:Sync:BadHooks");
            tc.verifyError(@() labclient.Sync.registerTool("t", struct("nothook", @disp)), "labclient:Sync:BadHooks");
            for bad = ["tool-x" "Tool" "1tool" "a b" "" "tool.x"]
                tc.verifyError(@() labclient.Sync.registerTool(bad), "labclient:Bundles:BadTool", bad);
                tc.verifyError(@() labclient.Bundles.event(Tool=bad, EventId=labclient.Bundles.newId(), ...
                    EventType="analysis", OccurredAt=labclient.Bundles.now()), "labclient:Bundles:BadTool", bad);
            end
            tc.verifyError(@() labclient.Bundles.edges(Tool="Bad", EventId=labclient.Bundles.newId(), ...
                Inputs=labclient.Bundles.noItems()), "labclient:Bundles:BadTool");
            tc.verifyError(@() labclient.Bundles.files(Tool="", EventId=labclient.Bundles.newId()), "labclient:Bundles:BadTool");
            tc.verifyError(@() labclient.Bundles.event(EventId=labclient.Bundles.newId(), EventType="analysis", ...
                OccurredAt=labclient.Bundles.now()), "labclient:Bundles:BadTool", "Tool is required");
            tc.verifyEqual(labclient.Sync.tools(), LabClientTests.Tool);
            labclient.Sync.registerTool("t_1");        % hooks may be left out
            tc.verifyEqual(labclient.Sync.tools(), [LabClientTests.Tool "t_1"]);
            tc.verifyTrue(labclient.Sync.hasTool("t_1"));
            tc.verifyFalse(labclient.Sync.hasTool(""), "no tool is no tool");
            labclient.Sync.registerTool("t_1", struct("readSession", @(~, ~) []));   % one hook: replaced
            tc.verifyFalse(labclient.Sync.hasHooks("t_1"));
            labclient.Sync.unregisterTool("t_1");
            tc.verifyFalse(labclient.Sync.hasTool("t_1"));
            tc.verifyError(@() labclient.Sync.hooks("t_1"), "labclient:Sync:NoTool");
            tc.verifyFalse(isprop("labclient.Bundles", "Untagged"));
        end

        function sendingTwiceWritesOnce(tc)
            b = tc.record(tc.file("rig/t.mat", 1:12), Subject="SUBJ-1");
            labclient.Outbox.put(b);
            labclient.Sync.flush(Budget=10);
            labclient.Outbox.move(b.bundle_id, "pending");
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(numel(tc.Fake.Events), 1);
            tc.verifySubstring(labclient.Outbox.note(b.bundle_id, "done").reason, "already in the database");
        end

        function anInputLeftOutBySendWhoseAnswerWasLostIsStillAdded(tc)
            % The first send commits, but its answer is lost: the record goes
            % back to pending and no edges record was made for the input whose
            % file was not in the database. Sent again it is "existing", and
            % the input is still left out: the edges record is made then, and
            % the edge added once the file is there.
            f = tc.file("rig/lost.mat", 1:40);
            src = tc.file("rig/lost-input.mat", 41:90);
            inId = labclient.Bundles.newId();
            in = labclient.Bundles.item(src, Role="raw", Kind="session", ArtifactId=inId, ...
                Sha256=labclient.fileSha256(src), Root="nas", Rel="rig/lost-input.mat");
            out = labclient.Bundles.item(f, Role="derived", Kind="session", ArtifactId=labclient.Bundles.newId(), ...
                Sha256=labclient.fileSha256(f), Root="nas", Rel="rig/lost.mat");
            b = labclient.Bundles.seal(labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=labclient.Bundles.newId(), ...
                EventType="behavior", OccurredAt=labclient.Bundles.now(), ...
                Detail=struct("task", "detect", "trials_completed", 12), Inputs=in, Outputs=out, ...
                SubjectId="SUBJ-1"));
            labclient.Outbox.put(b);
            tc.Fake.Fail = struct("Method", "recordEvent", "Identifier", "labclient:Unreachable", ...
                "Message", "the connection dropped after the commit", "AfterWrite", true);
            labclient.Sync.flush(Budget=10);
            tc.assertEqual(numel(tc.Fake.Events), 1, "the first send committed");
            tc.assertEqual(labclient.Outbox.stateOf(b.bundle_id), "pending", "its answer was lost");
            tc.verifyEmpty(tc.edgesRecords(), "no edges record was made");

            labclient.DB.connect(Force=true);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "done", labclient.Outbox.note(b.bundle_id, "pending").reason);
            n = labclient.Outbox.note(b.bundle_id, "done");
            tc.verifySubstring(n.reason, "already in the database");
            tc.verifySubstring(n.reason, "1 input(s) sent later");
            tc.verifyEqual(numel(tc.Fake.Events), 1, "written once");
            tc.verifyNotEmpty(tc.edgesRecords(), "the edges record is made on the second send");
            tc.verifyFalse(any(tc.Fake.Inputs.artifact_id == inId), "the input's file is not there yet");

            % The input's file comes in, with a record of its own; the edge is added.
            it = labclient.Bundles.item(src, Role="raw", Kind="session", ArtifactId=inId, ...
                Sha256=labclient.fileSha256(src), Root="nas", Rel="rig/lost-input.mat");
            labclient.Outbox.put(labclient.Bundles.seal(labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=labclient.Bundles.newId(), ...
                EventType="behavior", OccurredAt=labclient.Bundles.now(), ...
                Detail=struct("task", "detect", "trials_completed", 3), Outputs=it, SubjectId="SUBJ-1")));
            labclient.Sync.flush(Budget=10);
            tc.assertTrue(any(tc.Fake.Artifacts.artifact_id == inId), "the input's file is registered");
            tc.verifyTrue(any(tc.Fake.Inputs.event_id == b.bundle_id & tc.Fake.Inputs.artifact_id == inId), ...
                "the edge the lost answer would have queued is in the database");
            tc.verifyEmpty(tc.edgesRecords("pending"), "nothing waits");
        end

        function workTwoProgramsRecordIsOneEvent(tc)
            % A program that did a piece of work and one that finds its files afterwards both
            % record it, each under an id of its own. The work's key says the two records are
            % one: the second makes no second event, and what it names that the first did not --
            % a file, an input -- is added to the first one's event, never to an event of its own.
            labclient.Sync.registerTool("other_tool");
            work = "curation:" + labclient.Bundles.newId() + ":2026-07-02T15:30:00.000+00:00";
            % two files of events of their own, to be read: one by both records, one by the second only
            readBoth = tc.record(tc.file("rig/sort/raw.dat", 1:20), Subject="SUBJ-1");
            readLater = tc.record(tc.file("rig/sort/late.dat", 21:45), Subject="SUBJ-1", ...
                At="2026-07-02T11:00:00.000000-04:00");
            labclient.Outbox.put(readBoth);
            labclient.Outbox.put(readLater);
            labclient.Sync.flush(Budget=10);
            tc.assertEqual(numel(tc.Fake.Events), 2);
            rawIn = readBoth.record.outputs(1);
            lateIn = readLater.record.outputs(1);

            [first, firstFile] = tc.worked("rig/sort/clusters.npy", 50:90, WorkKey=work, Inputs=rawIn);
            labclient.Outbox.put(first);
            labclient.Sync.flush(Budget=10);
            tc.assertEqual(labclient.Outbox.stateOf(first.bundle_id), "done");
            tc.verifyFalse(contains(labclient.Outbox.note(first.bundle_id, "done").reason, "already"), "the first record is sent");
            tc.assertEqual(numel(tc.Fake.Events), 3);
            tc.verifyEqual(tc.Fake.Events(3).work_key, work, "the event keeps the key of its work");
            tc.verifyEqual(tc.Fake.Events(1).work_key, "", "a record that names no work has none");

            % the second record: the file the first registered (under an id of this record's own), a file
            % the first did not name, the input the first named and one it did not
            fc = string(fullfile(tc.Top, "rig/sort/clusters.npy"));
            fi = tc.file("rig/sort/info.tsv", 91:120);
            secondsCopy = labclient.Bundles.newId();
            infoFile = labclient.Bundles.newId();
            again = labclient.Bundles.item(fc, Role="derived", Kind="sorting", ArtifactId=secondsCopy, ...
                Sha256=labclient.fileSha256(fc), Root="nas", Rel="rig/sort/clusters.npy");
            info = labclient.Bundles.item(fi, Role="derived", Kind="sorting", ArtifactId=infoFile, ...
                Sha256=labclient.fileSha256(fi), Root="nas", Rel="rig/sort/info.tsv");
            second = labclient.Bundles.seal(labclient.Bundles.event(Tool="other_tool", EventId=labclient.Bundles.newId(), ...
                EventType="analysis", OccurredAt="2026-07-02T10:05:00.000000-04:00", ...
                Detail=struct("pipeline_name", "another name for it", "status", "succeeded"), ...
                Attributes=struct("client", "second"), Notes="found afterwards", ...
                Inputs=[rawIn, lateIn], Outputs=[again, info], SubjectId="SUBJ-1", WorkKey=work));
            filesBefore = height(tc.Fake.Artifacts);
            labclient.Outbox.put(second);
            labclient.Sync.flush(Budget=10);
            labclient.Sync.flush(Budget=10);   % what the second record left to add, had the first tick not reached it

            tc.verifyEqual(labclient.Outbox.stateOf(second.bundle_id), "done");
            n = labclient.Outbox.note(second.bundle_id, "done");
            tc.verifySubstring(n.reason, "this work is in the database already, as event " + first.bundle_id);
            tc.verifySubstring(n.reason, "1 input(s) sent later");
            tc.verifySubstring(n.reason, "1 file(s) that record did not name");
            tc.verifyEqual(numel(tc.Fake.Events), 3, "no second event of the work");
            tc.verifyFalse(any(string({tc.Fake.Events.event_id}) == second.bundle_id));
            tc.verifySubstring(tc.Fake.Events(3).attributes, "first", "the first record stands as it was sent");
            tc.verifyEqual(tc.Fake.Events(3).notes, "");
            tc.verifyEqual(string(tc.Fake.Events(3).detail.pipeline_name), "review");

            % what it left in the outbox: a files record and an edges record, for the first one's event
            T = labclient.Outbox.list();
            F = T(T.type == "files", :);
            tc.assertEqual(height(F), 1, "one files record");
            tc.verifyEqual(F.tool, "other_tool", "of the tool whose record it came from");
            fb = labclient.Outbox.read(F.id);
            tc.verifyEqual(fb.record.event_id, first.bundle_id, "for the event that records the work");
            tc.verifyEqual([fb.record.outputs.artifact_id], infoFile, "exactly the file that event did not have");
            E = T(T.type == "edges", :);
            tc.assertEqual(height(E), 1, "one edges record");
            tc.verifyEqual(E.tool, "other_tool");
            eb = labclient.Outbox.read(E.id);
            tc.verifyEqual(eb.record.event_id, first.bundle_id, "for the event that records the work");
            tc.verifyEqual([eb.record.inputs.artifact_id], lateIn.artifact_id, "exactly the input that event had no edge to");
            tc.verifyEqual(F.state, "done", F.note);
            tc.verifyEqual(E.state, "done", E.note);

            % and in the database: the file and the edge are the first event's, nothing is there twice
            A = tc.Fake.Artifacts;
            tc.verifyEqual(height(A), filesBefore + 1);
            tc.verifyEqual(A.produced_by_event_id(A.artifact_id == infoFile), first.bundle_id, ...
                "the file only the second record named is a file of the first one's event");
            tc.verifyEqual(A.artifact_id(A.relative_path == "rig/sort/clusters.npy"), firstFile, ...
                "the file the first registered is not registered again");
            tc.verifyFalse(any(A.artifact_id == secondsCopy));
            tc.verifyTrue(any(tc.Fake.Inputs.event_id == first.bundle_id & tc.Fake.Inputs.artifact_id == lateIn.artifact_id), ...
                "the input only the second record named is the first event's input");
            tc.verifyFalse(any(tc.Fake.Inputs.event_id == second.bundle_id), "no edge of an event that does not exist");

            % sent again there is nothing left to add
            labclient.Outbox.move(second.bundle_id, "pending");
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(second.bundle_id), "done");
            reason = labclient.Outbox.note(second.bundle_id, "done").reason;
            tc.verifySubstring(reason, "this work is in the database already, as event " + first.bundle_id);
            tc.verifyFalse(contains(reason, "sent later") || contains(reason, "did not name"), ...
                "nothing is left to add: " + reason);
            T = labclient.Outbox.list();
            tc.verifyEqual(nnz(T.type == "files"), 1);
            tc.verifyEqual(nnz(T.type == "edges"), 1);
            tc.verifyEqual(numel(tc.Fake.Events), 3);
            tc.verifyEqual(height(tc.Fake.Artifacts), filesBefore + 1);
        end

        function aSecondRecordOfWorkThatCannotJoinItsEventFails(tc)
            % The work is in the database as an event this record cannot be a second record of:
            % another subject's, or one that was retracted. The database refuses it
            % (CarasLabDB:workConflict) and the record fails with that reason, for a person to
            % decide; nothing of it is written, nothing is queued for that event, and the records
            % behind it are sent.
            work = "curation:" + labclient.Bundles.newId();
            first = tc.worked("rig/w/clusters.npy", 1:30, WorkKey=work);
            labclient.Outbox.put(first);
            labclient.Sync.flush(Budget=10);
            tc.assertEqual(labclient.Outbox.stateOf(first.bundle_id), "done");

            % the same work, said to be another subject's
            [other, otherFile] = tc.worked("rig/w/info.tsv", 31:60, WorkKey=work, Subject="SUBJ-2", Client="second");
            labclient.Outbox.put(other);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(other.bundle_id), "failed");
            why = labclient.Outbox.note(other.bundle_id, "failed").reason;
            tc.verifySubstring(why, "the work is recorded already as event " + first.bundle_id + ...
                ", and this record cannot join it: that event is of subject SUBJ-1, this record of subject SUBJ-2");
            tc.verifyEqual(numel(tc.Fake.Events), 1, "no second event");
            tc.verifyFalse(any(tc.Fake.Artifacts.artifact_id == otherFile), "nothing of it is written");

            % the event retracted: the work is not entered again behind the retraction
            tc.Fake.Retracted(end + 1, 1) = first.bundle_id;
            [late, lateFile] = tc.worked("rig/w/late.tsv", 61:90, WorkKey=work, Client="third");
            plain = tc.worked("rig/w/plain.tsv", 91:99);   % names no work: a record of its own, behind the refused one
            labclient.Outbox.put(late);
            labclient.Outbox.put(plain);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(late.bundle_id), "failed");
            why = labclient.Outbox.note(late.bundle_id, "failed").reason;
            tc.verifySubstring(why, "the work is recorded already as event " + first.bundle_id);
            tc.verifySubstring(why, "that event was retracted");
            tc.verifyFalse(any(tc.Fake.Artifacts.artifact_id == lateFile), "nothing of it is written");
            T = labclient.Outbox.list();
            tc.verifyFalse(any(ismember(T.type, ["files" "edges"])), "nothing is queued for an event the record did not join");
            tc.verifyEqual(labclient.Outbox.stateOf(plain.bundle_id), "done", "a refused record holds up none behind it");
            tc.verifyEqual(numel(tc.Fake.Events), 2);
            tc.verifyEqual(labclient.Outbox.counts().failed, 2);
        end

        function theFakeKeepsOneEventPerWorkAsTheDatabaseDoes(tc)
            % what a toolbox's tests against the fake see of lab.fn_record_event's rule for work two
            % programs record: asked directly, as labclient.Sync asks
            be = labclient.DB.connect();
            req = struct("EventType", "analysis", "EventId", labclient.Bundles.newId(), "Digest", repmat('a', 1, 64), ...
                "OccurredAt", datetime("now", "TimeZone", "UTC"), "SubjectId", "SUBJ-1", "SessionId", "", "Notes", "", ...
                "AttributesJson", "{}", "RecordedBy", "", "Detail", struct("status", "succeeded"), ...
                "Inputs", struct("artifact_id", {}, "role", {}), "Outputs", struct("artifact_id", {}));
            req.WorkKey = "two words";
            tc.verifyError(@() be.recordEvent(req), "CarasLabDB:invalidValue", "a key that is none");
            req.WorkKey = "w:1";
            req.AttributesJson = '{"work_key":"w:1"}';
            tc.verifyError(@() be.recordEvent(req), "CarasLabDB:invalidValue", "the key given among the attributes");
            req.AttributesJson = "{}";
            tc.verifyEmpty(tc.Fake.Events);
            tc.verifyEqual(string(be.recordEvent(req).Outcome), "inserted");

            second = req;
            second.EventId = labclient.Bundles.newId();
            second.Digest = repmat('b', 1, 64);
            out = be.recordEvent(second);
            tc.verifyEqual(string(out.Outcome), "same_work");
            tc.verifyEqual(string(out.EventId), string(req.EventId), "the event that records the work");
            tc.verifyEmpty(out.OutputIds);
            tc.verifyEqual(numel(tc.Fake.Events), 1, "nothing written");
            tc.verifyEqual(string(be.recordEvent(req).Outcome), "existing", "the first record again is its own event");

            % the key is per type of event; a record that names no work is an event of its own
            behavior = second;
            behavior.EventId = labclient.Bundles.newId();
            behavior.EventType = "behavior";
            behavior.Detail = struct("task", "t");
            tc.verifyEqual(string(be.recordEvent(behavior).Outcome), "inserted");
            for key = ["", string(missing)]
                nokey = second;
                nokey.EventId = labclient.Bundles.newId();
                nokey.WorkKey = key;
                tc.verifyEqual(string(be.recordEvent(nokey).Outcome), "inserted", "no key: an event of its own");
            end
            absent = rmfield(second, "WorkKey");
            absent.EventId = labclient.Bundles.newId();
            tc.verifyEqual(string(be.recordEvent(absent).Outcome), "inserted");
            tc.verifyEqual(numel(tc.Fake.Events), 5);

            % a correction of the event is still that work: the answer names the version in force
            newer = string(labclient.Bundles.newId());
            tc.Fake.Superseded = [tc.Fake.Superseded; table(string(req.EventId), newer, ...
                'VariableNames', {'event_id', 'superseded_by'})];
            out = be.recordEvent(second);
            tc.verifyEqual(string(out.Outcome), "same_work");
            tc.verifyEqual(string(out.EventId), newer);
            % of another subject, or retracted: refused, and nothing written
            elsewhere = second;
            elsewhere.SubjectId = "SUBJ-2";
            tc.verifyError(@() be.recordEvent(elsewhere), "CarasLabDB:workConflict");
            tc.Fake.Retracted(end + 1, 1) = newer;
            tc.verifyError(@() be.recordEvent(second), "CarasLabDB:workConflict");
            tc.verifyEqual(numel(tc.Fake.Events), 5);
        end

        function aRecordWithoutFileIdsSentAgainIsNotACopyOfItself(tc)
            % A toolbox that mints no ids for its files: the first send commits and its answer
            % is lost. Sent again, the record finds its own raw file under the id the database
            % gave it -- a file of its own event, not of a recording it is a copy of -- and ends
            % as a record with minted ids does: "existing", the input left out still added.
            f = tc.file("rig/noid.mat", 1:43);
            src = tc.file("rig/noid-input.mat", 44:93);
            inId = labclient.Bundles.newId();
            in = labclient.Bundles.item(src, Role="raw", Kind="session", ArtifactId=inId, ...
                Sha256=labclient.fileSha256(src), Root="nas", Rel="rig/noid-input.mat");
            out = labclient.Bundles.item(f, Role="raw", Kind="session", ...
                Sha256=labclient.fileSha256(f), Root="nas", Rel="rig/noid.mat");
            tc.assertEqual(out.artifact_id, "", "no id minted for the file");
            b = labclient.Bundles.seal(labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=labclient.Bundles.newId(), ...
                EventType="behavior", OccurredAt=labclient.Bundles.now(), ...
                Detail=struct("task", "detect", "trials_completed", 12), Inputs=in, Outputs=out, ...
                SubjectId="SUBJ-1"));
            labclient.Outbox.put(b);
            tc.Fake.Fail = struct("Method", "recordEvent", "Identifier", "labclient:Unreachable", ...
                "Message", "the connection dropped after the commit", "AfterWrite", true);
            labclient.Sync.flush(Budget=10);
            tc.assertEqual(numel(tc.Fake.Events), 1, "the first send committed");
            tc.assertEqual(labclient.Outbox.stateOf(b.bundle_id), "pending", "its answer was lost");

            labclient.DB.connect(Force=true);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "done", labclient.Outbox.note(b.bundle_id, "pending").reason);
            n = labclient.Outbox.note(b.bundle_id, "done");
            tc.verifySubstring(n.reason, "already in the database");
            tc.verifyFalse(contains(n.reason, "a copy of"), "not filed as a copy of its own event: " + n.reason);
            tc.verifySubstring(n.reason, "1 input(s) sent later");
            tc.verifyEqual(numel(tc.Fake.Events), 1, "written once");
            tc.verifyEqual(height(tc.Fake.Artifacts), 1, "its file once");
            tc.verifyNotEmpty(tc.edgesRecords("pending"), "the input's edge waits for its file");
        end

        function aRecordWhoseTransactionFailsForNowStepsAside(tc)
            % A deadlock or a serialization failure is for now: the record is tried again later,
            % never failed for a person to see to. It steps aside, as a record waiting for its
            % files does, so one that fails so every time holds up none of the records behind it.
            a = tc.record(tc.file("rig/dl-a.mat", 1:15), Subject="SUBJ-1");
            b = tc.record(tc.file("rig/dl-b.mat", 1:16), Subject="SUBJ-1");
            labclient.Outbox.put(a);
            labclient.Outbox.put(b);
            fail = @(msg) struct("Method", "recordEvent", "Identifier", "fake:database", "Message", msg, ...
                "AfterWrite", false, "EventId", a.bundle_id);   % only A's sends fail
            tc.Fake.Fail = [fail("ERROR: deadlock detected"), ...
                fail("ERROR: could not serialize access due to concurrent update"), ...
                fail("ERROR: deadlock detected"), fail("ERROR: deadlock detected")];
            be = labclient.DB.connect();
            r = labclient.Sync.sendNext(be);
            tc.verifyEqual([r.id, r.outcome], [a.bundle_id, "waiting"]);
            tc.verifySubstring(r.reason, "deadlock detected");
            tc.verifyEqual(labclient.DB.status().State, "connected", "the database answered: the connection is kept");
            r = labclient.Sync.sendNext(be);
            tc.verifyEqual([r.id, r.outcome], [b.bundle_id, "done"], "the record behind it is sent");
            r = labclient.Sync.sendNext(be);
            tc.verifyEqual([r.id, r.outcome], [a.bundle_id, "waiting"], "tried again once another was sent");
            tc.verifySubstring(r.reason, "could not serialize access");
            tc.verifyEqual(labclient.Sync.sendNext(be).outcome, "none", "and then it waits");
            tc.verifyEqual(labclient.Outbox.stateOf(a.bundle_id), "pending", "never failed");
            tc.verifySubstring(labclient.Outbox.note(a.bundle_id, "pending").reason, "waiting: will try again");

            % flush sends what may go and stops; once A goes through, it is sent
            c = tc.record(tc.file("rig/dl-c.mat", 1:17), Subject="SUBJ-1");
            labclient.Outbox.put(c);
            res = labclient.Sync.flush(Budget=10);
            tc.verifyEqual(res.sent, 1, "C, past A, which failed again");
            tc.verifyEqual(labclient.Outbox.stateOf(c.bundle_id), "done");
            tc.verifyEqual(labclient.Outbox.stateOf(a.bundle_id), "pending");
            tc.Fake.Fail(:) = [];
            d = tc.record(tc.file("rig/dl-d.mat", 1:18), Subject="SUBJ-1");
            labclient.Outbox.put(d);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual([labclient.Outbox.stateOf(a.bundle_id), labclient.Outbox.stateOf(d.bundle_id)], ["done", "done"]);
            sent = string({tc.Fake.Events.event_id});
            tc.verifyEqual(sent, [b.bundle_id, c.bundle_id, d.bundle_id, a.bundle_id], "each written once, A last");

            % the database starting up, or out of reach: nothing else is tried and nothing is reordered
            e = tc.record(tc.file("rig/dl-e.mat", 1:19), Subject="SUBJ-1");
            g = tc.record(tc.file("rig/dl-g.mat", 1:20), Subject="SUBJ-1");
            labclient.Outbox.put(e);
            labclient.Outbox.put(g);
            tc.Fake.Fail = struct("Method", "recordEvent", "Identifier", "fake:database", ...
                "Message", "FATAL: the database system is starting up", "AfterWrite", false, "EventId", e.bundle_id);
            res = labclient.Sync.flush(Budget=10);
            tc.verifyEqual(res.sent, 0);
            tc.verifyEqual([labclient.Outbox.stateOf(e.bundle_id), labclient.Outbox.stateOf(g.bundle_id)], ["pending", "pending"]);
            tc.verifyTrue(startsWith(labclient.Outbox.note(e.bundle_id, "pending").reason, "will try again"), ...
                "not failed, and not stepped aside");
            labclient.DB.connect(Force=true);
            labclient.Sync.flush(Budget=10);
            sent = string({tc.Fake.Events.event_id});
            tc.verifyEqual(sent(end - 1:end), [e.bundle_id, g.bundle_id], "in the order they were captured");
        end

        function aRefusalThatEchoesAWordOfAnOutageFailsAndHoldsUpNothing(tc)
            % A statement the database refused, for good: its message, or the DETAIL that echoes a
            % value of the row, may hold "connection", "timeout" or "timed out" (notes: "lost
            % connection to headstage"). It fails with its reason; it is never put back to wait as
            % if the server were away, which would hold up every record behind it for ever.
            nl = string(newline);
            cases = { ...
                "fake:database", "ERROR: new row for relation ""event"" violates check constraint ""event_notes_ck""" + nl + ...
                    "DETAIL: Failing row contains (lost connection to headstage, timed out, timeout)."; ...
                "fake:database", "ERROR: value too long for type character varying(10)" + nl + ...
                    "DETAIL: the note was: deadlock detected, canceling statement, connection reset"; ...
                "fake:driver", "the statement was refused (SQLSTATE 23514): notes 'lost connection to headstage'"; ...
                "CarasLabDB:invalidValue", "the record cannot be stored: [{""field"": ""notes"", " + ...
                    """problem"": ""the connection timed out is no note""}]"; ...
                "labclient:Refused", "permission denied for table event (connection user jdoe)"};
            for k = 1:size(cases, 1)
                label = "case " + k + ": " + cases{k, 2};
                a = tc.record(tc.file("rig/echo-a" + k + ".mat", [k 1:30]), Subject="SUBJ-1");
                b = tc.record(tc.file("rig/echo-b" + k + ".mat", [k 1:31]), Subject="SUBJ-1");
                labclient.Outbox.put(a);
                labclient.Outbox.put(b);
                tc.Fake.Fail = struct("Method", "recordEvent", "Identifier", cases{k, 1}, "Message", cases{k, 2}, ...
                    "AfterWrite", false, "EventId", a.bundle_id);
                res = labclient.Sync.flush(Budget=10);
                tc.verifyEqual(labclient.Outbox.stateOf(a.bundle_id), "failed", label);
                tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "done", "the record behind it is sent; " + label);
                tc.verifyEqual(res.sent, 1, label);
                tc.verifyEqual(labclient.DB.status().State, "connected", "the database answered: the connection is kept; " + label);
                if labclient.Outbox.stateOf(a.bundle_id) == "failed"
                    tc.verifySubstring(labclient.Outbox.note(a.bundle_id, "failed").reason, ...
                        extractBefore(cases{k, 2} + nl, nl), "with the database's reason");
                end
            end
            % the same id sent before with other content is still a conflict for a person
            c = tc.record(tc.file("rig/echo-c.mat", 1:32), Subject="SUBJ-1");
            labclient.Outbox.put(c);
            tc.Fake.Fail = struct("Method", "recordEvent", "Identifier", "CarasLabDB:idConflict", ...
                "Message", "event x is in the database already as a different record (connection)", ...
                "AfterWrite", false, "EventId", c.bundle_id);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(c.bundle_id), "held");

            % and a colony record refused until cut-over is held with the database's reason: not
            % tried again for ever, the connection kept, the record behind it sent
            cuts = ["CarasLabDB:colonyInMasterLog" "fake:database:CLB11"];
            states = ["held" "failed"];   % the database's code alone is a refusal like any other
            for k = 1:2
                d = tc.record(tc.file("rig/echo-d" + k + ".mat", [k 1:33]), Subject="SUBJ-1");
                e = tc.record(tc.file("rig/echo-e" + k + ".mat", [k 1:34]), Subject="SUBJ-1");
                labclient.Outbox.put(d);
                labclient.Outbox.put(e);
                tc.Fake.Fail = struct("Method", "recordEvent", "Identifier", cuts(k), "Message", ...
                    "colony records are entered in the master log until cut-over: connection timeout", ...
                    "AfterWrite", false, "EventId", d.bundle_id);
                labclient.Sync.flush(Budget=10);
                tc.verifyEqual(labclient.Outbox.stateOf(d.bundle_id), states(k), cuts(k));
                tc.verifyEqual(labclient.Outbox.stateOf(e.bundle_id), "done", cuts(k));
                tc.verifyEqual(labclient.DB.status().State, "connected", cuts(k));
                tc.verifySubstring(labclient.Outbox.note(d.bundle_id, states(k)).reason, "until cut-over: ");
            end
        end

        function anOutageIsToldByWhatItIsAndElseByItsWords(tc)
            % The other direction: the server out of reach, a connection that broke or a session the
            % server ended keeps the record's place and nothing behind it is sent -- told by the
            % SQLSTATE or the server's FATAL where there is one, and by the words of the message
            % only for an error that says nothing else of itself (a driver's own).
            cases = { ...
                "fake:driver", "server closed the connection unexpectedly"; ...
                "fake:driver", "timeout expired"; ...
                "fake:driver", "the read timed out"; ...
                "fake:database", "FATAL: terminating connection due to administrator command"; ...
                "fake:database", "FATAL: sorry, the server is shutting down"; ...
                "fake:driver", "no statement can be run now (SQLSTATE 57P03)"; ...
                "fake:driver", "the link went away (SQL state: 08006)"};
            for k = 1:size(cases, 1)
                label = "case " + k + ": " + cases{k, 2};
                a = tc.record(tc.file("rig/out-a" + k + ".mat", [k 1:40]), Subject="SUBJ-1");
                b = tc.record(tc.file("rig/out-b" + k + ".mat", [k 1:41]), Subject="SUBJ-1");
                labclient.Outbox.put(a);
                labclient.Outbox.put(b);
                tc.Fake.Fail = struct("Method", "recordEvent", "Identifier", cases{k, 1}, "Message", cases{k, 2}, ...
                    "AfterWrite", false, "EventId", a.bundle_id);
                res = labclient.Sync.flush(Budget=10);
                tc.verifyEqual(res.sent, 0, label);
                tc.verifyEqual([labclient.Outbox.stateOf(a.bundle_id), labclient.Outbox.stateOf(b.bundle_id)], ...
                    ["pending", "pending"], "its place is kept and nothing behind it is sent; " + label);
                if labclient.Outbox.stateOf(a.bundle_id) == "pending"
                    tc.verifyTrue(startsWith(labclient.Outbox.note(a.bundle_id, "pending").reason, "will try again"), ...
                        "not failed, and not stepped aside; " + label);
                end
                tc.verifyNotEqual(labclient.DB.status().State, "connected", "the connection is opened again; " + label);
                tc.Fake.Fail(:) = [];
                labclient.DB.connect(Force=true);
                labclient.Sync.flush(Budget=10);
                sent = string({tc.Fake.Events.event_id});
                tc.verifyEqual(sent(max(1, end - 1):end), [a.bundle_id, b.bundle_id], "in the order they were captured; " + label);
            end
            % a statement the server cancelled (its timeout) steps aside: the connection is kept,
            % the record behind it goes first
            a = tc.record(tc.file("rig/out-cancel-a.mat", 1:50), Subject="SUBJ-1");
            b = tc.record(tc.file("rig/out-cancel-b.mat", 1:51), Subject="SUBJ-1");
            labclient.Outbox.put(a);
            labclient.Outbox.put(b);
            tc.Fake.Fail = struct("Method", "recordEvent", "Identifier", "fake:database", ...
                "Message", "ERROR: canceling statement due to statement timeout", "AfterWrite", false, "EventId", a.bundle_id);
            be = labclient.DB.connect();
            r = labclient.Sync.sendNext(be);
            tc.verifyEqual([r.id, r.outcome], [a.bundle_id, "waiting"]);
            tc.verifyEqual(labclient.DB.status().State, "connected");
            r = labclient.Sync.sendNext(be);
            tc.verifyEqual([r.id, r.outcome], [b.bundle_id, "done"], "the record behind it is sent");
        end

        function anEdgeRefusedForAnotherReasonIsNotWaitedFor(tc)
            % an edges record waits for an input file that is not in the database yet; refused with
            % both its ends there (a provenance cycle, a permission), it fails with the database's
            % reason, never "not in the database yet" for ever
            p = tc.record(tc.file("rig/edge-in.mat", 1:23), Subject="SUBJ-1");
            ev = tc.record(tc.file("rig/edge-ev.mat", 1:24), Subject="SUBJ-1");
            labclient.Outbox.put(p);
            labclient.Outbox.put(ev);
            labclient.Sync.flush(Budget=10);
            tc.assertEqual([labclient.Outbox.stateOf(p.bundle_id), labclient.Outbox.stateOf(ev.bundle_id)], ["done", "done"]);
            there = p.record.outputs(1).artifact_id;

            later = labclient.Bundles.edges(Tool=LabClientTests.Tool, EventId=ev.bundle_id, Inputs=labclient.Bundles.item( ...
                fullfile(tc.Top, "rig", "edge-later.mat"), Role="raw", ArtifactId=labclient.Bundles.newId()));
            labclient.Outbox.put(later);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(later.bundle_id), "pending");
            tc.verifySubstring(labclient.Outbox.note(later.bundle_id, "pending").reason, "1 input file(s) not in the database yet");

            cyclic = labclient.Bundles.edges(Tool=LabClientTests.Tool, EventId=ev.bundle_id, Inputs=labclient.Bundles.item( ...
                fullfile(tc.Top, "rig", "edge-in.mat"), Role="raw", ArtifactId=there));
            tc.Fake.Fail = struct("Method", "addEventInput", "Identifier", "labclient:Refused", ...
                "Message", "the edge would make the provenance graph cyclic (fake trg_event_input_acyclic)", ...
                "AfterWrite", false, "EventId", ev.bundle_id);
            labclient.Outbox.put(cyclic);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(cyclic.bundle_id), "failed", ...
                labclient.Outbox.note(cyclic.bundle_id, labclient.Outbox.stateOf(cyclic.bundle_id)).reason);
            tc.verifySubstring(labclient.Outbox.note(cyclic.bundle_id, "failed").reason, "cyclic");
            tc.verifyFalse(any(tc.Fake.Inputs.event_id == ev.bundle_id & tc.Fake.Inputs.artifact_id == there));
            tc.verifyEqual(labclient.Outbox.stateOf(later.bundle_id), "pending", "the one waiting for its file still waits");
        end

        function recordsThatWaitHoldUpNoneThatAreNew(tc)
            % as many waiting records as there are ticks between two tries of one: a new record
            % is sent at the next tick all the same
            ev = tc.record(tc.file("rig/q-ev.mat", 1:24), Subject="SUBJ-1");
            labclient.Outbox.put(ev);
            labclient.Sync.tick();
            tc.assertEqual(labclient.Outbox.stateOf(ev.bundle_id), "done");
            for k = 1:45
                e = tc.lateInput(ev, "rig/never" + k + ".mat");
                labclient.Outbox.put(e);
                labclient.Outbox.move(e.bundle_id, "pending", Reason="waiting: 1 input file(s) not in the database yet", ...
                    Flags=strings(1, 0));   % as its first try leaves it
            end
            tries = @() sum(tc.Fake.Calls == "addEventInput");
            for k = 1:3   % from the second on, a record was sent since each was tried: all of them may go
                b = tc.record(tc.file("rig/new" + k + ".mat", [k, 1:40]), Subject="SUBJ-1");
                labclient.Outbox.put(b);
                n = tries();
                labclient.Sync.tick();
                tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "done", "sent at the next tick: " + k);
                tc.verifyEqual(tries(), n, "before any that waits");
            end
            n = tries();
            labclient.Sync.tick();
            tc.verifyEqual(tries() - n, labclient.Sync.WaitingPerTick, "a tick tries a few of those that wait");
            tc.verifyEqual(labclient.Outbox.counts().pending, 45, "and none is lost");

            % the one tried longest ago is next, so each has its turn
            T = labclient.Outbox.list(State="pending");
            last = T.id(10);
            tc.editNote(last, "at", labclient.Bundles.timeText(datetime("now", "TimeZone", "local") - hours(1)));
            be = labclient.DB.connect();
            tc.verifyEqual(labclient.Sync.sendNext(be).id, last);
        end

        function aRecordThatWaitsIsTriedAgainAndHeldInTheEnd(tc)
            ev = tc.record(tc.file("rig/w-ev.mat", 1:24), Subject="SUBJ-1");
            labclient.Outbox.put(ev);
            labclient.Sync.flush(Budget=10);
            e = tc.lateInput(ev, "rig/w-never.mat");
            labclient.Outbox.put(e);
            labclient.Sync.flush(Budget=10);
            be = labclient.DB.connect();
            tc.verifyEqual(labclient.Sync.sendNext(be).outcome, "none", "nothing was sent since it was tried");
            since = labclient.Outbox.note(e.bundle_id, "pending").waiting_since;
            tc.verifyNotEqual(since, "");
            ago = @(d) labclient.Bundles.timeText(datetime("now", "TimeZone", "local") - d);
            tc.editNote(e.bundle_id, "at", ago(seconds(labclient.Sync.EdgesRetry + 60)));
            r = labclient.Sync.sendNext(be);
            tc.verifyEqual([r.id, r.outcome], [e.bundle_id, "waiting"], "tried again after EdgesRetry");
            tc.verifyEqual(labclient.Outbox.note(e.bundle_id, "pending").waiting_since, since, "waiting since the first try");

            tc.editNote(e.bundle_id, "at", ago(hours(1)));
            tc.editNote(e.bundle_id, "waiting_since", ago(days(labclient.Sync.WaitLimit + 1)));
            r = labclient.Sync.sendNext(be);
            tc.verifyEqual([r.id, r.outcome], [e.bundle_id, "held"], "kept, for a person to say");
            n = labclient.Outbox.note(e.bundle_id, "held");
            tc.verifySubstring(n.reason, "more than 14 days");
            tc.verifySubstring(n.reason, "1 input file(s) not in the database yet");
            labclient.Outbox.move(e.bundle_id, "pending", Reason="released by a person");
            tc.verifyEqual(labclient.Sync.sendNext(be).outcome, "waiting", "released, it waits as long again");
        end

        function aLateInputIsTheFileOfItsBytesWhateverItsId(tc)
            % an id minted for bytes the database has already is an id it never has: the input is
            % found by its place and bytes
            f = tc.file("rig/known.mat", 1:33);
            p = tc.record(f, Subject="SUBJ-1");
            labclient.Outbox.put(p);
            labclient.Sync.flush(Budget=10);
            there = p.record.outputs(1).artifact_id;
            in = labclient.Bundles.item(f, Role="raw", ArtifactId=labclient.Bundles.newId(), Root="nas", ...
                Rel="rig/known.mat", Sha256=labclient.fileSha256(f));
            ev = labclient.Bundles.seal(labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=labclient.Bundles.newId(), ...
                EventType="behavior", OccurredAt=labclient.Bundles.now(), Detail=struct("task", "detect"), ...
                Inputs=in, SubjectId="SUBJ-1"));
            labclient.Outbox.put(ev);
            labclient.Sync.flush(Budget=10);
            tc.assertEqual(labclient.Outbox.stateOf(ev.bundle_id), "done");
            tc.verifyEmpty(tc.edgesRecords("pending"), "nothing waits for an id that never comes");
            I = tc.Fake.Inputs;
            tc.verifyEqual([I.event_id, I.artifact_id], [ev.bundle_id, there]);
        end

        function aLateInputOfACorrectedEventGoesToItsVersionInForce(tc)
            src = tc.record(tc.file("rig/v-in.mat", 1:34), Subject="SUBJ-1");
            ev = tc.record(tc.file("rig/v-ev.mat", 1:35), Subject="SUBJ-1");
            fixed = tc.record(tc.file("rig/v-fixed.mat", 1:36), Subject="SUBJ-1");   % stands for its correction
            for b = [src, ev, fixed]; labclient.Outbox.put(b); end
            labclient.Sync.flush(Budget=10);
            tc.assertEqual(numel(tc.Fake.Events), 3);
            tc.Fake.Superseded = [tc.Fake.Superseded; table(ev.bundle_id, fixed.bundle_id, ...
                'VariableNames', {'event_id', 'superseded_by'})];
            id = src.record.outputs(1).artifact_id;
            be = labclient.DB.connect();
            tc.verifyError(@() be.addEventInput(ev.bundle_id, id, "raw"), "labclient:Refused", "as the database refuses it");
            edge = @() labclient.Bundles.edges(Tool=LabClientTests.Tool, EventId=ev.bundle_id, Inputs=labclient.Bundles.item( ...
                fullfile(tc.Top, "rig", "v-in.mat"), Role="raw", ArtifactId=id));
            e = edge();
            labclient.Outbox.put(e);
            labclient.Sync.flush(Budget=10);
            st = labclient.Outbox.stateOf(e.bundle_id);
            tc.assertEqual(st, "done", labclient.Outbox.note(e.bundle_id, st).reason);
            I = tc.Fake.Inputs;
            tc.verifyEqual([I.event_id, I.artifact_id], [fixed.bundle_id, id], "read with the version in force");
            tc.verifySubstring(labclient.Outbox.note(e.bundle_id, "done").reason, fixed.bundle_id);

            tc.Fake.Retracted(end + 1, 1) = fixed.bundle_id;
            e2 = edge();
            labclient.Outbox.put(e2);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(e2.bundle_id), "held");
            tc.verifySubstring(labclient.Outbox.note(e2.bundle_id, "held").reason, "which was retracted");
        end

        function aFileSentWhileItsEventIsCorrectedGoesToTheVersionInForce(tc)
            % another computer corrects the event after the sender looked it up and before the file
            % is registered: the database refuses the file, and the record steps aside and is sent to
            % the version in force at its next try, never failed and never filed under the old version
            ev = tc.record(tc.file("rig/mid-ev.mat", 1:37), Subject="SUBJ-1");
            fixed = tc.record(tc.file("rig/mid-fixed.mat", 1:38), Subject="SUBJ-1");   % stands for its correction
            labclient.Outbox.put(ev);
            labclient.Outbox.put(fixed);
            labclient.Sync.flush(Budget=10);
            tc.assertEqual(numel(tc.Fake.Events), 2);
            f = tc.file("rig/mid-summary.csv", 1:39);
            id = labclient.Bundles.newId();
            fb = labclient.Bundles.files(Tool=LabClientTests.Tool, EventId=ev.bundle_id, Outputs=labclient.Bundles.item(f, ...
                Role="derived", Kind="summary", ArtifactId=id, Root="nas", Rel="rig/mid-summary.csv", ...
                Sha256=labclient.fileSha256(f)));
            labclient.Outbox.put(fb);
            tc.Fake.Meanwhile = struct("Method", "addArtifact", "Do", @() tc.correct(ev.bundle_id, fixed.bundle_id));
            be = labclient.DB.connect();
            r = labclient.Sync.sendNext(be);
            tc.verifyEmpty(tc.Fake.Meanwhile, "corrected as the file was being sent");
            tc.verifyEqual([r.id, r.outcome], [fb.bundle_id, "waiting"], r.reason);
            tc.verifySubstring(r.reason, "was corrected while its files were being sent");
            tc.verifyFalse(any(tc.Fake.Artifacts.artifact_id == id), "nothing filed under the version replaced");
            tc.verifyEqual(labclient.DB.status().State, "connected");

            other = tc.record(tc.file("rig/mid-other.mat", 1:40), Subject="SUBJ-1");
            labclient.Outbox.put(other);
            labclient.Sync.flush(Budget=10);
            st = labclient.Outbox.stateOf(fb.bundle_id);
            tc.assertEqual(st, "done", labclient.Outbox.note(fb.bundle_id, st).reason);
            A = tc.Fake.Artifacts;
            tc.verifyEqual(A.produced_by_event_id(A.artifact_id == id), fixed.bundle_id, "a file of the version in force");

            % a copy of a recording, whose event is corrected as the copy's file is registered
            last = tc.record(tc.file("rig/mid-last.mat", 1:41), Subject="SUBJ-1");   % stands for the next correction
            labclient.Outbox.put(last);
            labclient.Sync.flush(Budget=10);
            again = tc.record(tc.file("rig/mid-again.mat", 1:38), Subject="SUBJ-1");   % FIXED's bytes
            labclient.Outbox.put(again);
            tc.Fake.Meanwhile = struct("Method", "addArtifact", "Do", @() tc.correct(fixed.bundle_id, last.bundle_id));
            r = labclient.Sync.sendNext(be);
            tc.verifyEqual([r.id, r.outcome], [again.bundle_id, "waiting"], r.reason);
            other = tc.record(tc.file("rig/mid-other2.mat", 1:42), Subject="SUBJ-1");
            labclient.Outbox.put(other);
            labclient.Sync.flush(Budget=10);
            st = labclient.Outbox.stateOf(again.bundle_id);
            tc.assertEqual(st, "done", labclient.Outbox.note(again.bundle_id, st).reason);
            A = tc.Fake.Artifacts;
            tc.verifyEqual(A.produced_by_event_id(A.artifact_id == again.record.outputs(1).artifact_id), last.bundle_id);

            % a refusal with the event still in force is the record's failure
            g = tc.file("rig/mid-refused.csv", 1:43);
            fb2 = labclient.Bundles.files(Tool=LabClientTests.Tool, EventId=last.bundle_id, Outputs=labclient.Bundles.item(g, ...
                Role="derived", Kind="summary", ArtifactId=labclient.Bundles.newId(), Root="nas", ...
                Rel="rig/mid-refused.csv", Sha256=labclient.fileSha256(g)));
            labclient.Outbox.put(fb2);
            tc.Fake.Fail = struct("Method", "addArtifact", "Identifier", "labclient:Refused", ...
                "Message", "permission denied for table artifact (fake)", "AfterWrite", false);
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(fb2.bundle_id), "failed");
            tc.verifySubstring(labclient.Outbox.note(fb2.bundle_id, "failed").reason, "permission denied");
        end

        function aFileOfTheReplacedVersionsOwnBytesIsTaken(tc)
            % the exception to the rule that a corrected event takes no new file (as
            % trg_artifact_acyclic): the version replaced has an active file of the same bytes
            ev = tc.record(tc.file("rig/own-ev.mat", 1:51), Subject="SUBJ-1");
            fixed = tc.record(tc.file("rig/own-fixed.mat", 1:52), Subject="SUBJ-1");
            labclient.Outbox.put(ev);
            labclient.Outbox.put(fixed);
            labclient.Sync.flush(Budget=10);
            tc.Fake.Superseded = [tc.Fake.Superseded; table(ev.bundle_id, fixed.bundle_id, ...
                'VariableNames', {'event_id', 'superseded_by'})];   % its file stayed with it
            be = labclient.DB.connect();
            a = struct("ArtifactId", "", "ProducedByEventId", ev.bundle_id, "StorageRootId", 1, ...
                "RelativePath", "rig/own-copy.mat", "Checksum", ev.record.outputs(1).sha256, "SizeBytes", 51, ...
                "Role", "raw", "Format", "mat", "AttributesJson", "{}");
            id = be.addArtifact(a);
            tc.verifyTrue(any(tc.Fake.Artifacts.artifact_id == id));
            a.RelativePath = "rig/own-new.mat";
            a.Checksum = labclient.fileSha256(tc.file("rig/own-new.mat", 1:53));
            tc.verifyError(@() be.addArtifact(a), "labclient:Refused");
        end

        function aDeletionSentAgainIsRecordedOnce(tc)
            % the fake gives "no successor" as the database does, a missing string, and a files
            % record of a deletion sent again (its first answer lost) finds the deletion it recorded
            ev = tc.record(tc.file("rig/del.mat", 1:25), Subject="SUBJ-1");
            labclient.Outbox.put(ev);
            labclient.Sync.flush(Budget=10);
            a0 = ev.record.outputs(1).artifact_id;
            fb = labclient.Bundles.files(Tool=LabClientTests.Tool, EventId=ev.bundle_id, ...
                Dispositions=labclient.Bundles.disposition(a0, "deleted", Note="cleaned up"));
            labclient.Outbox.put(fb);
            labclient.Sync.flush(Budget=10);
            tc.assertEqual(labclient.Outbox.stateOf(fb.bundle_id), "done");
            be = labclient.DB.connect();
            D = be.dispositions(a0);
            tc.verifyEqual(height(D), 1);
            tc.verifyTrue(ismissing(D.successor_artifact_id(1)), "no successor: a NULL, as the database's driver reads it");
            tc.verifyTrue(ismissing(be.fileDisposition(a0).successor_artifact_id(1)));
            labclient.Outbox.move(fb.bundle_id, "pending", Reason="sent again by the test");
            labclient.Sync.flush(Budget=10);
            tc.verifyEqual(labclient.Outbox.stateOf(fb.bundle_id), "done", ...
                labclient.Outbox.note(fb.bundle_id, labclient.Outbox.stateOf(fb.bundle_id)).reason);
            tc.verifyEqual(height(tc.Fake.Dispositions), 1, "recorded once");
        end

        function anUnreachableServerLeavesTheOutboxAsItWas(tc)
            b = tc.record(tc.file("rig/u.mat", 1:12), Subject="SUBJ-1");
            labclient.Outbox.put(b);
            tc.Fake.Reachable = false;
            t0 = tic;
            r = labclient.Sync.flush(Budget=10);
            tc.verifyLessThan(toc(t0), 5);
            tc.verifyEqual(r.sent, 0);
            tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "pending");
        end

        function noSendingWhileSuspended(tc)
            b = tc.record(tc.file("rig/s.mat", 1:12), Subject="SUBJ-1");
            labclient.Outbox.put(b);
            quiet = labclient.Sync.suspend();
            labclient.Sync.tick();
            tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "pending");
            clear quiet
            tc.verifyFalse(labclient.Sync.suspended());
        end

        % ---- the subject cache --------------------------------------------------------------------------

        function theSubjectCacheIsReadFromTheFileOnly(tc)
            % a weight and an endpoint in the database, a baseline weight variable
            tc.Fake.Subjects = [tc.Fake.Subjects; table("SUBJ-3", "P1", "mus_musculus", "M", ...
                'VariableNames', tc.Fake.Subjects.Properties.VariableNames)];
            tc.Fake.SubjectInfo = table(["SUBJ-1"; "SUBJ-3"], [datetime(2026, 5, 1); NaT], ...
                [NaT("TimeZone", "UTC"); datetime(2026, 11, 1, "TimeZone", "UTC")], ...
                'VariableNames', {'subject_id', 'date_of_birth', 'endpoint_at'});
            for w = [24.5 25.5]
                at = labclient.Bundles.timeText(datetime(2026, 11, 10, 9, 0, 0, "TimeZone", "UTC") + days(double(w > 25)));
                b = labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=labclient.Bundles.newId(), EventType="husbandry", ...
                    OccurredAt=at, SubjectId="SUBJ-1", Detail=struct("measure", "weight", "weight_g", w));
                labclient.Outbox.put(labclient.Bundles.seal(b));
            end
            labclient.Sync.flush(Budget=10);
            % SUBJ-3's baseline is in kg, which is never taken: only g, or no units
            tc.Fake.Variables = table(["subject"; "subject"], ["SUBJ-1"; "SUBJ-3"], ...
                ["baseline weight"; "baseline weight"], ["26"; "0.07"], [26; 0.07], ["", ""]', ["g"; "kg"], ...
                datetime(2026, 11, 2, "TimeZone", "UTC") + [0; 0], 'VariableNames', tc.Fake.Variables.Properties.VariableNames);

            T0 = labclient.SubjectCache.status(["SUBJ-1"; "SUBJ-3"; "NOPE"]);
            tc.verifyEqual(T0.known, [false; false; false], "nothing asked yet");
            tc.verifyTrue(all(isnat(T0.as_of)));

            r = labclient.SubjectCache.refresh(["SUBJ-1"; "SUBJ-3"; "NOPE"]);
            tc.verifyTrue(r.Connected, r.Message);
            tc.verifyEqual(r.Refreshed, 3);
            tc.verifyEqual(r.NotFound, "NOPE");
            tc.verifyTrue(isfile(labclient.SubjectCache.file()));

            % the file only: the database may be off, gone, or refuse
            tc.Fake.Reachable = false;
            s = labclient.Settings.load(); s.Enabled = false; labclient.Settings.save(s);
            labclient.DB.disconnect();
            T = labclient.SubjectCache.status(["SUBJ-3"; "SUBJ-1"; "NOPE"; "NEVER"]);
            tc.verifyEqual(T.subject_id, ["SUBJ-3"; "SUBJ-1"; "NOPE"; "NEVER"]);
            tc.verifyEqual(T.known, [true; true; false; false]);
            tc.verifyEqual(T.is_endpointed(1:2), [true; false]);
            tc.verifyEqual(T.latest_weight_g(2), 25.5, "the newest weight");
            tc.verifyEqual(T.baseline_weight_g(2), 26);
            tc.verifyTrue(isnan(T.baseline_weight_g(1)), "a baseline in kg is not a baseline in g");
            tc.verifyEqual(T.project(2), "P1");
            tc.verifyEqual(T.sex(1:2), ["M"; "F"]);
            tc.verifyEqual(T.species(2), "mus_musculus");
            tc.verifyEqual(T.date_of_birth(2), datetime(2026, 5, 1));
            tc.verifyTrue(isnat(T.date_of_birth(1)));
            tc.verifyEqual(posixtime(T.endpoint_at(1)), posixtime(datetime(2026, 11, 1, "TimeZone", "UTC")));
            tc.verifyFalse(isnat(T.as_of(3)), "asked and absent is not never asked");
            tc.verifyTrue(isnat(T.as_of(4)));
            tc.verifyTrue(ismissing(T.project(3)) && isnan(T.latest_weight_g(3)));

            % refresh with nothing reachable: never throws, changes nothing
            r2 = labclient.SubjectCache.refresh("SUBJ-1");
            tc.verifyFalse(r2.Connected);
            tc.verifyNotEmpty(r2.Message);
            tc.verifyEqual(labclient.SubjectCache.status("SUBJ-1").latest_weight_g, 25.5);
        end

        function aRefreshKeepsTheOtherSubjectsAndFollowsChanges(tc)
            labclient.SubjectCache.refresh("SUBJ-1");
            b = labclient.Bundles.event(Tool=LabClientTests.Tool, EventId=labclient.Bundles.newId(), EventType="husbandry", ...
                OccurredAt=labclient.Bundles.now(), SubjectId="SUBJ-2", Detail=struct("measure", "weight", "weight_g", 30));
            labclient.Outbox.put(labclient.Bundles.seal(b));
            labclient.Sync.flush(Budget=10);
            r = labclient.SubjectCache.refresh("SUBJ-2");
            tc.verifyEqual(r.Refreshed, 1);
            T = labclient.SubjectCache.status(["SUBJ-1"; "SUBJ-2"]);
            tc.verifyEqual(T.known, [true; true], "the first subject's entry is still there");
            tc.verifyTrue(isnan(T.latest_weight_g(1)));
            tc.verifyEqual(T.latest_weight_g(2), 30);
        end

        function theSubjectCacheKeepsTagsAndVariables(tc)
            % tags and variable values of the subjects, read with the rest and given back from the file
            t0 = datetime(2026, 11, 2, 9, 0, 0, "TimeZone", "UTC");
            tc.Fake.Tags = table(["subject"; "subject"; "subject"; "session"], ["SUBJ-1"; "SUBJ-1"; "SUBJ-2"; "SUBJ-1"], ...
                ["Cohort:A"; "pilot"; "cohort:b"; "qc:pass"], repmat(t0, 4, 1), ...
                'VariableNames', tc.Fake.Tags.Properties.VariableNames);
            tc.Fake.Variables = table(["subject"; "subject"; "subject"], ["SUBJ-1"; "SUBJ-1"; "SUBJ-2"], ...
                ["age at perfusion"; "housing"; "age at perfusion"], ["92"; "pair"; "120.5"], [92; NaN; 120.5], ...
                [""; "pair"; ""], ["d"; ""; "d"], repmat(t0, 3, 1), ...
                'VariableNames', tc.Fake.Variables.Properties.VariableNames);
            tc.Fake.VariableLabels = table("age at perfusion", "Age at perfusion", 'VariableNames', {'variable', 'label'});

            [T0, at0] = labclient.SubjectCache.tags(["SUBJ-1"; "SUBJ-2"]);
            tc.verifyEqual(height(T0), 0, "nothing asked yet");
            tc.verifyTrue(all(isnat(at0)));
            tc.verifyEqual(string(T0.Properties.VariableNames), ["subject_id" "tag" "display_tag" "namespace" "value"]);

            r = labclient.SubjectCache.refresh(["SUBJ-1"; "SUBJ-2"; "NOPE"]);
            tc.verifyTrue(r.Connected && r.TagsRead, r.Message);

            % the file only
            tc.Fake.Reachable = false;
            labclient.DB.disconnect();
            [T, at] = labclient.SubjectCache.tags(["SUBJ-2"; "SUBJ-1"; "NOPE"; "NEVER"]);
            tc.verifyEqual(T.subject_id, ["SUBJ-2"; "SUBJ-1"; "SUBJ-1"]);
            tc.verifyEqual(T.tag, ["cohort:b"; "cohort:a"; "tag:pilot"], "as the database stores them; a session's tag is not the subject's");
            tc.verifyEqual(T.display_tag, ["cohort:b"; "cohort:a"; "pilot"]);
            tc.verifyEqual(T.namespace, ["cohort"; "cohort"; "tag"]);
            tc.verifyEqual(T.value, ["b"; "a"; "pilot"]);
            tc.verifyEqual(isnat(at), [false; false; false; true], "asked and none is not never asked");

            [V, vat] = labclient.SubjectCache.variables(["SUBJ-1"; "SUBJ-2"; "NEVER"]);
            tc.verifyEqual(V.subject_id, ["SUBJ-1"; "SUBJ-1"; "SUBJ-2"]);
            tc.verifyEqual(V.variable, ["age at perfusion"; "housing"; "age at perfusion"]);
            tc.verifyEqual(V.label, ["Age at perfusion"; "housing"; "Age at perfusion"]);
            tc.verifyEqual(V.value, ["92"; "pair"; "120.5"]);
            tc.verifyEqual(V.value_num, [92; NaN; 120.5]);
            tc.verifyEqual(V.units, ["d"; ""; "d"]);
            tc.verifyEqual(V.value_type, ["number"; "text"; "number"]);
            tc.verifyEqual(posixtime(V.set_at(1)), posixtime(t0));
            tc.verifyEqual(isnat(vat), [false; false; true]);
            tc.verifyEqual(labclient.SubjectCache.status("SUBJ-1").sex, "F", "the rest of the entry is as before");
        end

        function tagsThatCouldNotBeReadStayAsTheyWere(tc)
            t0 = datetime(2026, 11, 2, "TimeZone", "UTC");
            tc.Fake.Tags = table("subject", "SUBJ-1", "cohort:a", t0, 'VariableNames', tc.Fake.Tags.Properties.VariableNames);
            labclient.SubjectCache.refresh("SUBJ-1");
            tc.Fake.Tags.tag(1) = "cohort:b";
            tc.Fake.Fail = struct("Method", "entityTags", "Identifier", "labclient:Refused", ...
                "Message", "permission denied for view tag_current", "AfterWrite", false);
            r = labclient.SubjectCache.refresh("SUBJ-1");
            tc.verifyTrue(r.Connected, "the subject itself was read");
            tc.verifyFalse(r.TagsRead);
            tc.verifySubstring(r.Message, "tags and variables could not be read");
            tc.verifyEqual(labclient.SubjectCache.tags("SUBJ-1").tag, "cohort:a", "the earlier answer stays");
            tc.Fake.Fail(:) = [];
            r = labclient.SubjectCache.refresh("SUBJ-1");
            tc.verifyTrue(r.TagsRead, r.Message);
            tc.verifyEqual(labclient.SubjectCache.tags("SUBJ-1").tag, "cohort:b");
            % a tag that was removed is gone after the next refresh
            tc.Fake.Tags = tc.Fake.Tags([], :);
            labclient.SubjectCache.refresh("SUBJ-1");
            [T, at] = labclient.SubjectCache.tags("SUBJ-1");
            tc.verifyEqual(height(T), 0);
            tc.verifyFalse(isnat(at));
        end

        % ---- tags held on this computer -------------------------------------------------------------------

        function aTagIsWrittenAsTheDatabaseStoresIt(tc)
            [t, ok] = labclient.Tags.canonical([" Stage:Raw ", "Auditory_Cortex", "my tag", "stage:", "a:b:c", "v:2.1-x", ""]);
            tc.verifyEqual(t, ["stage:raw", "tag:auditory_cortex", "", "", "", "v:2.1-x", ""]);
            tc.verifyEqual(ok, [true true false false false true false]);
            tc.verifyEqual(labclient.Tags.display(["tag:pilot" "cohort:a"]), ["pilot" "cohort:a"]);
            [ns, v] = labclient.Tags.parts(["cohort:a" "tag:pilot"]);
            tc.verifyEqual(ns, ["cohort" "tag"]);
            tc.verifyEqual(v, ["a" "pilot"]);
        end

        function aTagFoldsOnlyTheLettersAToZ(tc)
            % as lab.fn_canonical_tag: A-Z to lower case and nothing else. A letter whose lower case
            % is ASCII under some collation (U+0130, U+212A KELVIN SIGN) is not a tag, never
            % rewritten into one: "QC:FA" + U+0130 + "L" must not become "qc:fail"
            dotted = "QC:FA" + char(304) + "L";
            kelvin = "topic:" + char(8490) + "elvin";
            [t, ok] = labclient.Tags.canonical(["Stage:Raw", dotted, kelvin, "caf" + char(233), char(8490) + "ind:x"]);
            tc.verifyEqual(t, ["stage:raw", "", "", "", ""]);
            tc.verifyEqual(ok, [true false false false false]);
            [f, problems] = labclient.Tags.parseFilter("Stage:Raw -" + dotted + " " + char(8490) + "ind:* PILOT");
            tc.verifyEqual(f.All, ["stage:raw" "tag:pilot"]);
            tc.verifyEmpty(f.None);
            tc.verifyEqual(numel(problems), 2, "what is no tag is named, never repaired");
            tc.verifyFalse(labclient.Tags.match("topic:kelvin", struct("All", labclient.Tags.canonical(kelvin), ...
                "None", strings(1, 0))), "not taken for the tag it looks like");
        end

        function theTagFilterIsTheGrammarOfTheDashboards(tc)
            [f, problems] = labclient.Tags.parseFilter("  Stage:Raw -QC:fail topic:*  pilot ");
            tc.verifyEmpty(problems);
            tc.verifyEqual(f.All, ["stage:raw" "topic:*" "tag:pilot"]);
            tc.verifyEqual(f.None, "qc:fail");
            mine = ["stage:raw" "topic:tonotopy" "tag:pilot" "qc:pass"];
            tc.verifyTrue(labclient.Tags.match(mine, f));
            tc.verifyFalse(labclient.Tags.match([mine "qc:fail"], f), "a negated token it has");
            tc.verifyFalse(labclient.Tags.match(mine(mine ~= "topic:tonotopy"), f), "no tag of the namespace");
            tc.verifyTrue(labclient.Tags.match(mine, ""), "an empty filter matches every row");
            tc.verifyTrue(labclient.Tags.match(strings(1, 0), "-qc:*"), "never QC'd");
            tc.verifyFalse(labclient.Tags.match(mine, "-qc:*"));
            tc.verifyTrue(labclient.Tags.match(mine, "PILOT"), "case does not matter");

            [f, problems] = labclient.Tags.parseFilter("cohort:a my:tag:x -bad! qc:*");
            tc.verifyEqual(f.All, ["cohort:a" "qc:*"], "what is no tag is left out");
            tc.verifyEmpty(f.None);
            tc.verifyEqual(numel(problems), 2);
            tc.verifySubstring(problems(1), "my:tag:x");

            % a typo matches nothing: the caller can say which token nothing here carries
            tc.verifyEqual(labclient.Tags.unmatched("cohort:a -qc:fial pilot", ["cohort:a" "tag:pilot" "qc:fail"]), "qc:fial");
            tc.verifyEmpty(labclient.Tags.unmatched("cohort:* -qc:fail", ["cohort:a" "qc:fail"]));
        end
    end
end
