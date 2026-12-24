classdef (SharedTestFixtures = {LabScratchDb}) BackendContractTests < matlab.unittest.TestCase
    % BackendContractTests  One set of assertions, run against both backends of the shared client.
    %   labclient talks to the database only through labclient.Backend, which
    %   has two implementations: labclient.CarasBackend (the CarasLabDB class,
    %   a real PostgreSQL) and labclient.FakeBackend (in memory, what
    %   LabClientTests and every toolbox's own tests run against). The fake is
    %   only worth testing against while it answers as the database does, and
    %   nothing held the two to that. Every test here runs twice, Kind "fake"
    %   and Kind "real", with the same lines:
    %
    %     - records sent with labclient.Sync, as a toolbox's records are: an
    %       event of no dataset written once; a weighing; a file saved again
    %       and again naming its first version, in order and out of order; a
    %       copy of a file already there, and not of a retracted event's; a
    %       files record of an event corrected (its version in force) or
    %       retracted (held) since; a file written again with earlier bytes
    %       (restored, and what it took the place of replaced); a record
    %       held for a subject the database does not have; a dataset's
    %       recording, which makes its session; a deletion (no successor)
    %       sent again, recorded once; a files record and a copy whose
    %       items carry no ids, sent and sent again; a behavior session
    %       whose file is a recording's, a copy that agrees with its event
    %       (filed) and one that does not (held), and sessions with empty files,
    %       each an event of its own; an input that comes late, of an
    %       event corrected since or under an id the database never has;
    %       two records of one piece of work (WorkKey=), one event, with
    %       what the second names beyond the first added to that event, and
    %       a record of work whose event was retracted refused;
    %     - what a backend refuses: a Detail field that is not a column, an
    %       id sent again with another digest, a disposition the policy does
    %       not allow, two outputs that are one file, a new file of an
    %       event that was corrected, a new subject until cut-over;
    %     - what the reads give: the columns the client reads, converted the
    %       way the client converts them, and an empty answer that still has
    %       its columns.
    %
    %   Kind "real" is the first test of the send path against PostgreSQL. It
    %   needs the scratch database of LabScratchDb (CARASLABDB_MTEST_ADMIN and
    %   the Database Toolbox): without it those tests are filtered out, and
    %   the "fake" ones run all the same. The real ones connect as the client
    %   connects: labclient.Settings, the password from the vault
    %   (labclient.Secrets, its fake for tests), labclient.DB.connect(), with
    %   no backend put in by hand.
    %
    %   The scratch database is shared with the other test classes of a run,
    %   so every test keeps to itself: its own subject, its files under a
    %   folder of its own, and bytes no other test writes (a file with the
    %   bytes of another event's file is, rightly, a copy of it).
    %
    %   See also LABCLIENTTESTS, LABSCRATCHDB, CLIENTAPITESTS.

    properties (TestParameter)
        Kind = {'fake', 'real'}
    end

    properties (Constant)
        At = "2026-11-18T09:00:00.000000-05:00"   % when the sessions happened: records of the same bytes agree on it
    end

    properties
        Fx              % the LabScratchDb shared fixture
    end

    properties (Access = private)
        Restore = {}
        Top = ""        % the folder the storage root is mapped to on this computer
        Be              % the open backend under test, as labclient.DB.connect gives it
        Root = "mtest-root"   % the storage root's name (LabScratchDb's; the fake is given the same)
        RootId = NaN
        Subject = ""    % a subject the database has
        Key = ""        % this test's own: its folder below the root, and in the bytes of its files
    end

    methods (TestClassSetup)
        function getFixture(tc)
            tc.Fx = tc.getSharedTestFixtures("LabScratchDb");
        end
    end

    methods (Access = private)
        function start(tc, kind)
            %start  Settings, vault, outbox and an open backend of KIND, for one test.
            tc.Restore = {labclient.Prefs.useTemporary(), labclient.Secrets.useFake(), ...
                labclient.DB.useTemporary(), labclient.Sync.useManual()};
            tc.addTeardown(@() tc.cleanUp());
            tc.Key = "c" + extractBefore(strrep(labclient.Bundles.newId(), "-", ""), 13);
            tc.Top = string(tempname);
            mkdir(tc.Top);
            s = labclient.Settings.defaults();
            s.Enabled = true;
            s.Roots = struct("Name", tc.Root, "Path", tc.Top);
            if string(kind) == "fake"
                fake = labclient.FakeBackend();
                fake.Roots = table(1, tc.Root, "contract tests", 'VariableNames', {'root_id', 'name', 'description'});
                tc.Subject = "CT-" + tc.Key;
                fake.Subjects = table(tc.Subject, "P1", "mus_musculus", "F", ...
                    'VariableNames', {'subject_id', 'project_id', 'species_code', 'sex'});
                tc.Restore{end + 1} = labclient.DB.useBackend(@() fake);
                s.Server = "labdb.test";
                s.Username = "jdoe";
                labclient.Settings.save(s);
                labclient.Secrets.setFake(labclient.Settings.load(), fake.Password);
                tc.RootId = 1;
            else
                tc.assumeTrue(tc.Fx.Available, tc.Fx.Reason);
                c = tc.Fx.connectionSettings();
                w = tc.Fx.makeWorld("contract", 0);
                tc.Subject = string(w.SubjectId);
                s.Server = c.Server;
                s.Port = c.Port;
                s.DatabaseName = c.DatabaseName;
                s.Username = c.Username;
                s.PersonEmail = c.PersonEmail;
                labclient.Settings.save(s);
                labclient.Secrets.setFake(labclient.Settings.load(), c.Password);
                tc.RootId = double(tc.Fx.RootId);
            end
            labclient.Sync.registerTool("contract");   % this test's program; its hooks only where a test needs them
            tc.Be = labclient.DB.connect(Force=true);
            tc.assertNotEmpty(tc.Be, "connected as the client connects: " + labclient.DB.status().Message);
            tc.assertTrue(tc.Be.isOpen());
        end

        function cleanUp(tc)
            for tool = labclient.Sync.tools()
                labclient.Sync.unregisterTool(tool);
            end
            labclient.DB.disconnect();
            for k = numel(tc.Restore):-1:1
                tc.Restore{k} = [];
            end
            if strlength(tc.Top) > 0 && isfolder(tc.Top); rmdir(tc.Top, "s"); end
        end

        function r = rel(tc, name)
            %rel  Where NAME of this test is below the storage root.
            r = "contract/" + tc.Key + "/" + name;
        end

        function f = file(tc, name, k)
            %file  The file NAME of this test under the mapped root, with bytes of this test and number K.
            %   The same K gives the same bytes under another name (a copy);
            %   another K, or another test, gives other bytes.
            f = string(fullfile(tc.Top, "contract", tc.Key, name));
            if ~isfolder(fileparts(f)); mkdir(fileparts(f)); end
            fid = fopen(f, "w");
            fwrite(fid, uint8(char(tc.Key + "|" + k)), "uint8");
            fclose(fid);
        end

        function [b, artifactId, f] = behavior(tc, name, k, opts)
            %behavior  A sealed behavior record of no dataset, naming its subject, with the file NAME (bytes K) as its raw file.
            arguments
                tc
                name (1,1) string
                k (1,1) double
                opts.Subject (1,1) string = string(missing)
                opts.At (1,1) string = BackendContractTests.At
                opts.Detail (1,1) struct = struct("task", "detect", "trials_completed", 12)
            end
            f = tc.file(name, k);
            artifactId = labclient.Bundles.newId();
            subject = opts.Subject;
            if ismissing(subject); subject = tc.Subject; end
            it = labclient.Bundles.item(f, Role="raw", Kind="session", ArtifactId=artifactId, ...
                Sha256=labclient.fileSha256(f), Root=tc.Root, Rel=tc.rel(name));
            b = labclient.Bundles.event(Tool="contract", EventId=labclient.Bundles.newId(), EventType="behavior", ...
                OccurredAt=opts.At, Detail=opts.Detail, ...
                Attributes=struct("made_by", "BackendContractTests"), Outputs=it, SubjectId=subject);
            b = labclient.Bundles.seal(b);
        end

        function [fb, id] = savedAgain(tc, ev, name, k, replaces, at)
            %savedAgain  A files record: new bytes (K) at NAME, a file of event record EV in place of REPLACES, captured at AT.
            f = tc.file(name, k);
            id = labclient.Bundles.newId();
            it = labclient.Bundles.item(f, Role="raw", Kind="session", ArtifactId=id, Root=tc.Root, Rel=tc.rel(name), ...
                Sha256=labclient.fileSha256(f), Replaces=replaces);
            fb = labclient.Bundles.files(Tool="contract", EventId=ev.bundle_id, Outputs=it);
            fb.captured_at = labclient.Bundles.timeText(at);   % the order of the captures is the test's to set (not in the digest)
        end

        function [b, id] = analysis(tc, name, k, replaces)
            %analysis  A sealed analysis record of no subject whose one output is NAME (bytes K), in place of REPLACES ("" none).
            f = tc.file(name, k);
            id = labclient.Bundles.newId();
            it = labclient.Bundles.item(f, Role="derived", Kind="result", ArtifactId=id, ...
                Sha256=labclient.fileSha256(f), Root=tc.Root, Rel=tc.rel(name), Replaces=replaces);
            b = labclient.Bundles.seal(labclient.Bundles.event(Tool="contract", EventId=labclient.Bundles.newId(), EventType="analysis", ...
                OccurredAt=labclient.Bundles.now(), Detail=struct("pipeline_name", "contract", "status", "succeeded"), ...
                Outputs=it));
        end

        function b = eventOf(tc, type, detail, outputs, inputs)
            %eventOf  A sealed event record of TYPE about this test's subject, with DETAIL, OUTPUTS and INPUTS.
            b = labclient.Bundles.seal(labclient.Bundles.event(Tool="contract", EventId=labclient.Bundles.newId(), ...
                EventType=type, OccurredAt=labclient.Bundles.now(), Detail=detail, Outputs=outputs, Inputs=inputs, ...
                SubjectId=tc.Subject));
        end

        function b = recordingOf(tc, name, detail)
            %recordingOf  A sealed recording record of dataset NAME of this test, with DETAIL; the same bytes whatever NAME.
            f = tc.file(name + "/raw.dat", 77);
            ds = struct("name", name, "folder", string(fileparts(f)), "session_id", "", ...
                "subject_folder_id", tc.Subject, "recording_start", "");
            it = labclient.Bundles.item(f, Role="raw", Kind="raw", ArtifactId=labclient.Bundles.newId(), ...
                Sha256=labclient.fileSha256(f), Root=tc.Root, Rel=tc.rel(name + "/raw.dat"));
            b = labclient.Bundles.seal(labclient.Bundles.event(Tool="contract", EventId=labclient.Bundles.newId(), ...
                EventType="recording", OccurredAt=BackendContractTests.At, Detail=detail, Dataset=ds, Outputs=it));
        end

        function it = item(tc, name, f, id)
            %item  File F, NAME of this test, as a raw item with artifact id ID.
            it = labclient.Bundles.item(f, Role="raw", Kind="session", ArtifactId=id, ...
                Sha256=labclient.fileSha256(f), Root=tc.Root, Rel=tc.rel(name));
        end

        function it = derived(tc, name, f, id)
            %derived  File F, NAME of this test, as a derived item with artifact id ID.
            it = labclient.Bundles.item(f, Role="derived", Kind="result", ArtifactId=id, ...
                Sha256=labclient.fileSha256(f), Root=tc.Root, Rel=tc.rel(name));
        end

        function b = workOf(tc, work, who, outputs, inputs)
            %workOf  A sealed analysis record about this test's subject that names its work WORK, as program WHO wrote it.
            b = labclient.Bundles.seal(labclient.Bundles.event(Tool="contract", EventId=labclient.Bundles.newId(), ...
                EventType="analysis", OccurredAt=BackendContractTests.At, ...
                Detail=struct("pipeline_name", "contract/" + who, "status", "succeeded"), ...
                Attributes=struct("made_by", "BackendContractTests", "record", who), ...
                Outputs=outputs, Inputs=inputs, SubjectId=tc.Subject, WorkKey=work));
        end

        function n = trialsOf(tc, eventId)
            %trialsOf  trials_completed of behavior event EVENTID as it is stored.
            if isa(tc.Be, "labclient.FakeBackend")
                n = tc.Be.Events(string({tc.Be.Events.event_id}) == string(eventId)).detail.trials_completed;
            else
                n = BackendContractTests.number(tc.Fx.Db.getEventDetail(EventId=eventId).trials_completed(1));
            end
        end

        function retract(tc, eventId)
            %retract  Retract event EVENTID, as a person does (lab.fn_retract): its files stay active rows.
            if isa(tc.Be, "labclient.FakeBackend")
                tc.Be.Retracted(end + 1, 1) = string(eventId);
            else
                tc.Fx.Db.retractEvent(eventId, "BackendContractTests: entered in error");
            end
        end

        function id = supersede(tc, eventId)
            %supersede  Correct event EVENTID (a new version that supersedes it); the new version's id.
            %   As CarasLabDB.supersedeEvent, each active file of the event is
            %   re-pointed: a new row of the new version, describing the same
            %   file, supersedes the file's row.
            if isa(tc.Be, "labclient.FakeBackend")
                req = tc.request("behavior", struct("task", "detect", "trials_completed", 12));
                tc.Be.recordEvent(req);
                id = string(req.EventId);
                tc.Be.Superseded = [tc.Be.Superseded; table(string(eventId), id, ...
                    'VariableNames', {'event_id', 'superseded_by'})];
                A = tc.Be.artifacts(struct("ProducedByEventId", string(eventId)));
                for k = 1:height(A)
                    row = tc.Be.Artifacts(tc.Be.Artifacts.artifact_id == A.artifact_id(k), :);
                    row.artifact_id = string(labclient.Bundles.newId());
                    row.produced_by_event_id = id;
                    tc.Be.Artifacts = [tc.Be.Artifacts; row];
                    tc.Be.SupersededArtifacts = [tc.Be.SupersededArtifacts; table(string(A.artifact_id(k)), ...
                        row.artifact_id, 'VariableNames', {'artifact_id', 'superseded_by'})];
                end
            else
                id = string(tc.Fx.Db.supersedeEvent(eventId));
            end
        end

        function retractFile(tc, artifactId)
            %retractFile  Retract artifact row ARTIFACTID, as a person does (lab.fn_retract).
            if isa(tc.Be, "labclient.FakeBackend")
                tc.Be.RetractedArtifacts(end + 1, 1) = string(artifactId);
            else
                tc.Fx.Db.retractArtifact(artifactId, "BackendContractTests: entered in error");
            end
        end

        function send(tc, b) %#ok<INUSL>
            %send  Put record B in the outbox and send what waits.
            labclient.Outbox.put(b);
            labclient.Sync.flush(Budget=30);
        end

        function d = said(tc, id) %#ok<INUSL>
            %said  Where record ID is in the outbox and why, for a failed check's message.
            st = labclient.Outbox.stateOf(id);
            if st == ""
                d = "record " + id + " is not in the outbox";
            else
                d = "record " + id + " is " + st + ": " + labclient.Outbox.note(id, st).reason;
            end
        end

        function ids = presentAt(tc, name)
            %presentAt  The artifacts the backend has as present at NAME of this test, sorted.
            P = tc.Be.artifacts(struct("StorageRootId", tc.RootId, "RelativePath", tc.rel(name), "PresentOnly", true));
            ids = sort(reshape(string(P.artifact_id), 1, []));
        end

        function req = request(tc, type, detail)
            %request  What labclient.Sync hands a backend's recordEvent: an event of TYPE with DETAIL, no files.
            id = labclient.Bundles.newId();
            req = struct("EventType", type, "EventId", id, "Digest", labclient.fileSha256(id, Text=true), ...
                "OccurredAt", datetime(2026, 11, 18, 9, 0, 0, "TimeZone", "UTC"), "SubjectId", tc.Subject, ...
                "SessionId", "", "Notes", "", "AttributesJson", "{}", "RecordedBy", "", "Detail", detail, ...
                "Inputs", struct("artifact_id", {}, "role", {}), ...
                "Outputs", struct("artifact_id", {}, "storage_root_id", {}, "relative_path", {}, "checksum", {}, ...
                "size_bytes", {}, "role", {}, "format", {}, "attributes_json", {}, "replaces", {}));
        end
    end

    methods (Static, Access = private)
        function v = number(x)
            %number  One fetched number as a double, however the driver hands it over (the client reads them as tolerantly).
            if iscell(x); x = x{1}; end
            if isstring(x) || ischar(x)
                v = str2double(x);
            else
                v = double(x);
            end
        end
    end

    methods (Test)
        % ---- sending, as a toolbox's records are sent ------------------------------------------------

        function anEventOfNoDatasetIsRecordedOnce(tc, Kind)
            tc.start(Kind);
            [b, a, f] = tc.behavior("s1.mat", 1);
            tc.send(b);
            tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "done", tc.said(b.bundle_id));
            E = tc.Be.eventRows(struct("EventId", b.bundle_id));
            tc.verifyEqual(height(E), 1, "the event");
            tc.verifyEqual(string(E.event_type(1)), "behavior");
            tc.verifyEqual(string(E.subject_id(1)), tc.Subject);
            A = tc.Be.artifacts(struct("ArtifactId", a));
            tc.verifyEqual(height(A), 1, "its file");
            tc.verifyEqual(string(A.produced_by_event_id(1)), string(b.bundle_id));
            tc.verifyEqual(double(A.storage_root_id(1)), tc.RootId);
            tc.verifyEqual(string(A.relative_path(1)), tc.rel("s1.mat"));
            tc.verifyEqual(string(A.checksum(1)), labclient.fileSha256(f));
            tc.verifyEqual(string(A.role(1)), "raw");
            tc.verifyEqual(tc.presentAt("s1.mat"), a);

            labclient.Outbox.move(b.bundle_id, "pending", Reason="sent again by the test");
            labclient.Sync.flush(Budget=30);
            tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "done", tc.said(b.bundle_id));
            tc.verifySubstring(labclient.Outbox.note(b.bundle_id, "done").reason, "already in the database");
            tc.verifyEqual(height(tc.Be.eventRows(struct("EventId", b.bundle_id))), 1, "written once");
            tc.verifyEqual(height(tc.Be.artifacts(struct("StorageRootId", tc.RootId, "RelativePath", tc.rel("s1.mat")))), 1);
        end

        function anInputLeftOutIsAddedAlsoWhenTheFirstAnswerWasLost(tc, Kind)
            % A record whose input file is not in the database yet: the first send commits
            % and leaves the input out, but what was to follow it (the record of the edge to
            % add later) is lost -- here the test discards it. Sent again, the record is
            % "existing", and the backend says again that the input was left out: the edge's
            % record is made, and the edge added once the input's file is registered.
            tc.start(Kind);
            src = tc.file("lost-input.mat", 2);
            inId = labclient.Bundles.newId();
            in = labclient.Bundles.item(src, Role="raw", Kind="session", ArtifactId=inId, ...
                Sha256=labclient.fileSha256(src), Root=tc.Root, Rel=tc.rel("lost-input.mat"));
            f = tc.file("lost.mat", 1);
            a = labclient.Bundles.newId();
            out = labclient.Bundles.item(f, Role="raw", Kind="session", ArtifactId=a, ...
                Sha256=labclient.fileSha256(f), Root=tc.Root, Rel=tc.rel("lost.mat"));
            b = labclient.Bundles.seal(labclient.Bundles.event(Tool="contract", EventId=labclient.Bundles.newId(), ...
                EventType="behavior", OccurredAt=labclient.Bundles.now(), ...
                Detail=struct("task", "detect", "trials_completed", 12), Inputs=in, Outputs=out, ...
                SubjectId=tc.Subject));
            tc.send(b);
            tc.assertEqual(labclient.Outbox.stateOf(b.bundle_id), "done", tc.said(b.bundle_id));
            E = labclient.Outbox.list();
            edges = E.id(E.type == "edges" & E.state == "pending");
            tc.assertNumElements(edges, 1, "the input's edge waits for its file");
            labclient.Outbox.move(edges(1), "discarded", Reason="lost, as if MATLAB stopped after the commit");

            labclient.Outbox.move(b.bundle_id, "pending", Reason="sent again by the test");
            labclient.Sync.flush(Budget=30);
            tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "done", tc.said(b.bundle_id));
            reason = labclient.Outbox.note(b.bundle_id, "done").reason;
            tc.verifySubstring(reason, "already in the database");
            tc.verifySubstring(reason, "1 input(s) sent later", "the backend says the input is still left out");
            E = labclient.Outbox.list();
            tc.verifyNumElements(E.id(E.type == "edges" & E.state == "pending"), 1, "the edge's record is made again");

            % The input's file comes in, with a record of its own: the edge is added.
            it = labclient.Bundles.item(src, Role="raw", Kind="session", ArtifactId=inId, ...
                Sha256=labclient.fileSha256(src), Root=tc.Root, Rel=tc.rel("lost-input.mat"));
            tc.send(labclient.Bundles.seal(labclient.Bundles.event(Tool="contract", EventId=labclient.Bundles.newId(), ...
                EventType="behavior", OccurredAt=labclient.Bundles.now(), ...
                Detail=struct("task", "detect", "trials_completed", 3), Outputs=it, SubjectId=tc.Subject)));
            tc.assertEqual(height(tc.Be.artifacts(struct("ArtifactId", inId))), 1, "the input's file is registered");
            L = tc.Be.lineage(a, "up");
            tc.verifyTrue(any(string(L.artifact_id) == inId), "the edge the lost answer would have queued");
            E = labclient.Outbox.list();
            tc.verifyEmpty(E.id(E.type == "edges" & E.state == "pending"), "nothing waits");
        end

        function workTwoRecordsNameIsOneEvent(tc, Kind)
            % Two programs record one piece of work, each under an id of its own, and say so by
            % the work's key. The backend keeps one event: the second record is told the first
            % one's (same_work) and writes nothing, and what it names that the first did not -- a
            % file, an input -- the sender adds to that event. A work whose event was retracted
            % takes no second record.
            tc.start(Kind);
            work = "contract:" + tc.Key + ":2026-11-18T14:00:00.000+00:00";
            [readEv, readId, readFile] = tc.behavior("sort/read.mat", 3);   % a file of an event of its own, read by the second record only
            tc.send(readEv);
            tc.assertEqual(labclient.Outbox.stateOf(readEv.bundle_id), "done", tc.said(readEv.bundle_id));
            fc = tc.file("sort/clusters.npy", 1);
            fi = tc.file("sort/info.tsv", 2);
            a1 = labclient.Bundles.newId();      % the file as the first record names it
            a2 = labclient.Bundles.newId();      % the same file, under the id the second record minted for it
            aInfo = labclient.Bundles.newId();   % a file only the second record names
            first = tc.workOf(work, "first", tc.derived("sort/clusters.npy", fc, a1), labclient.Bundles.noItems());
            second = tc.workOf(work, "second", ...
                [tc.derived("sort/clusters.npy", fc, a2), tc.derived("sort/info.tsv", fi, aInfo)], ...
                tc.item("sort/read.mat", readFile, readId));
            tc.send(first);
            tc.assertEqual(labclient.Outbox.stateOf(first.bundle_id), "done", tc.said(first.bundle_id));
            tc.assertEqual(height(tc.Be.eventRows(struct("EventId", first.bundle_id))), 1, "the first record's event");

            tc.send(second);
            labclient.Sync.flush(Budget=30);   % what the second record left to add, had the first tick not reached it
            tc.verifyEqual(labclient.Outbox.stateOf(second.bundle_id), "done", tc.said(second.bundle_id));
            reason = labclient.Outbox.note(second.bundle_id, "done").reason;
            tc.verifySubstring(reason, "this work is in the database already, as event " + first.bundle_id);
            tc.verifyEqual(height(tc.Be.eventRows(struct("EventId", second.bundle_id, "ActiveOnly", false))), 0, ...
                "no second event of the work");
            tc.verifyEqual(height(tc.Be.artifacts(struct("ArtifactId", a1))), 1, "the file the first record registered");
            tc.verifyEqual(height(tc.Be.artifacts(struct("ArtifactId", a2))), 0, "is not registered again");
            tc.verifyEqual(tc.presentAt("sort/clusters.npy"), a1);

            % what the second record named and the first did not is added to the first one's event
            L = labclient.Outbox.list();
            F = L(L.type == "files", :);
            tc.assertEqual(height(F), 1, "a files record for the file that event did not have");
            tc.verifyEqual(F.state, "done", tc.said(F.id));
            tc.verifyEqual(labclient.Outbox.read(F.id).record.event_id, string(first.bundle_id));
            I = tc.Be.artifacts(struct("ArtifactId", aInfo));
            tc.assertEqual(height(I), 1, "the file only the second record named is registered");
            tc.verifyEqual(string(I.produced_by_event_id(1)), string(first.bundle_id), ...
                "as a file of the event that records the work");
            tc.verifyEqual(tc.presentAt("sort/info.tsv"), aInfo);
            E = L(L.type == "edges", :);
            tc.assertEqual(height(E), 1, "an edges record for the input that event had no edge to");
            tc.verifyEqual(E.state, "done", tc.said(E.id));
            tc.verifyEqual(labclient.Outbox.read(E.id).record.event_id, string(first.bundle_id));
            up = tc.Be.lineage(a1, "up");
            tc.verifyTrue(any(string(up.artifact_id) == readId), "the input only the second record named is the event's");

            % sent again, the second record is told the same and nothing is left to add
            labclient.Outbox.move(second.bundle_id, "pending", Reason="sent again by the test");
            labclient.Sync.flush(Budget=30);
            tc.verifyEqual(labclient.Outbox.stateOf(second.bundle_id), "done", tc.said(second.bundle_id));
            tc.verifySubstring(labclient.Outbox.note(second.bundle_id, "done").reason, ...
                "this work is in the database already, as event " + first.bundle_id);
            L = labclient.Outbox.list();
            tc.verifyEqual(nnz(L.type == "files"), 1, "no second files record");
            tc.verifyEqual(nnz(L.type == "edges"), 1, "no second edges record");
            tc.verifyEqual(height(tc.Be.artifacts(struct("StorageRootId", tc.RootId, "RelativePath", tc.rel("sort/info.tsv")))), 1);
            tc.verifyEqual(height(tc.Be.eventRows(struct("EventId", second.bundle_id, "ActiveOnly", false))), 0);

            % the event retracted: the work is not entered again behind the retraction
            tc.retract(first.bundle_id);
            aLate = labclient.Bundles.newId();
            third = tc.workOf(work, "third", tc.derived("sort/late.tsv", tc.file("sort/late.tsv", 4), aLate), ...
                labclient.Bundles.noItems());
            tc.send(third);
            tc.verifyEqual(labclient.Outbox.stateOf(third.bundle_id), "failed", tc.said(third.bundle_id));
            tc.verifySubstring(labclient.Outbox.note(third.bundle_id, "failed").reason, ...
                "the work is recorded already as event " + first.bundle_id + ...
                ", and this record cannot join it: that event was retracted");
            tc.verifyEqual(height(tc.Be.artifacts(struct("ArtifactId", aLate))), 0, "nothing of it is written");
            tc.verifyEqual(height(tc.Be.eventRows(struct("EventId", third.bundle_id, "ActiveOnly", false))), 0);
        end

        function aWeighingIsTheSubjectsLatestWeight(tc, Kind)
            tc.start(Kind);
            b = labclient.Bundles.seal(labclient.Bundles.event(Tool="contract", EventId=labclient.Bundles.newId(), EventType="husbandry", ...
                OccurredAt=labclient.Bundles.now(), SubjectId=tc.Subject, ...
                Detail=struct("measure", "weight", "weight_g", 71.5, "water_ml", NaN, "health_status", "")));
            tc.send(b);
            tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "done", tc.said(b.bundle_id));
            E = tc.Be.eventRows(struct("EventId", b.bundle_id));
            tc.verifyEqual(height(E), 1);
            tc.verifyEqual(string(E.event_type(1)), "husbandry");
            C = tc.Be.subjectCurrent(tc.Subject);
            tc.verifyEqual(height(C), 1);
            tc.verifyEqual(string(C.subject_id(1)), tc.Subject);
            tc.verifyEqual(BackendContractTests.number(C.latest_weight_g(1)), 71.5);
        end

        function aFileSavedAgainAndAgainNamingItsFirstVersion(tc, Kind)
            % what a toolbox does that reads the id of the file it replaces from the record it sent
            tc.start(Kind);
            [ev, a0] = tc.behavior("again.mat", 1);
            tc.send(ev);
            tc.assertEqual(labclient.Outbox.stateOf(ev.bundle_id), "done", tc.said(ev.bundle_id));
            t0 = datetime(2026, 11, 18, 9, 0, 0, "TimeZone", "America/New_York");

            [fb1, a1] = tc.savedAgain(ev, "again.mat", 2, a0, t0 + minutes(1));
            tc.send(fb1);
            tc.verifyEqual(labclient.Outbox.stateOf(fb1.bundle_id), "done", tc.said(fb1.bundle_id));
            [fb2, a2] = tc.savedAgain(ev, "again.mat", 3, a0, t0 + minutes(2));   % still names the first
            tc.send(fb2);
            tc.verifyEqual(labclient.Outbox.stateOf(fb2.bundle_id), "done", tc.said(fb2.bundle_id));

            D0 = tc.Be.dispositions(a0);
            tc.verifyEqual(height(D0), 1);
            tc.verifyEqual([string(D0.disposition(1)), string(D0.successor_artifact_id(1))], ["replaced", a1]);
            D1 = tc.Be.dispositions(a1);
            tc.verifyEqual(height(D1), 1, tc.said(fb2.bundle_id));
            tc.verifyEqual([string(D1.disposition(1)), string(D1.successor_artifact_id(1))], ["replaced", a2]);
            tc.verifyEqual(height(tc.Be.dispositions(a2)), 0);
            tc.verifyEqual(tc.presentAt("again.mat"), a2, "one present file at the path: the newest");
            tc.verifyEqual(height(tc.Be.artifacts(struct("StorageRootId", tc.RootId, "RelativePath", tc.rel("again.mat")))), 3, ...
                "every version is still a row");

            for id = [fb1.bundle_id, fb2.bundle_id]   % sent again, either one: nothing twice
                labclient.Outbox.move(id, "pending", Reason="sent again by the test");
                labclient.Sync.flush(Budget=30);
                tc.verifyEqual(labclient.Outbox.stateOf(id), "done", tc.said(id));
            end
            tc.verifyEqual(height(tc.Be.dispositions(a0)), 1);
            tc.verifyEqual(height(tc.Be.dispositions(a1)), 1);
            tc.verifyEqual(tc.presentAt("again.mat"), a2);
        end

        function aReplacementSentAfterANewerOneIsTheOneReplaced(tc, Kind)
            % the same, with the later save reaching the database first
            tc.start(Kind);
            [ev, a0] = tc.behavior("late.mat", 1);
            tc.send(ev);
            tc.assertEqual(labclient.Outbox.stateOf(ev.bundle_id), "done", tc.said(ev.bundle_id));
            t0 = datetime(2026, 11, 18, 9, 0, 0, "TimeZone", "America/New_York");
            [fb2, a1] = tc.savedAgain(ev, "late.mat", 2, a0, t0 + minutes(1));   % captured, and kept back
            [fb3, a2] = tc.savedAgain(ev, "late.mat", 3, a0, t0 + minutes(2));   % the bytes on disk now
            tc.send(fb3);
            tc.verifyEqual(labclient.Outbox.stateOf(fb3.bundle_id), "done", tc.said(fb3.bundle_id));
            tc.verifyEqual(tc.presentAt("late.mat"), a2);

            tc.send(fb2);   % the earlier save arrives late
            tc.verifyEqual(labclient.Outbox.stateOf(fb2.bundle_id), "done", tc.said(fb2.bundle_id));
            tc.verifySubstring(labclient.Outbox.note(fb2.bundle_id, "done").reason, "was sent first", ...
                "the backend says when a file was replaced, in a way the client reads");
            D0 = tc.Be.dispositions(a0);
            tc.verifyEqual([string(D0.disposition(1)), string(D0.successor_artifact_id(1))], ["replaced", a2]);
            D1 = tc.Be.dispositions(a1);
            tc.verifyEqual(height(D1), 1, "the late, earlier version is the one replaced");
            tc.verifyEqual([string(D1.disposition(1)), string(D1.successor_artifact_id(1))], ["replaced", a2]);
            tc.verifyEqual(height(tc.Be.dispositions(a2)), 0, "never the newer bytes by the older");
            tc.verifyEqual(tc.presentAt("late.mat"), a2, "the newest bytes stay the present file");
        end

        function aCopyOfAFileAlreadyThereIsAFileOfThatEvent(tc, Kind)
            % byte for byte the file of an event in the database, recorded again from another place
            tc.start(Kind);
            [ev, a0] = tc.behavior("rig/s.mat", 1);
            tc.send(ev);
            tc.assertEqual(labclient.Outbox.stateOf(ev.bundle_id), "done", tc.said(ev.bundle_id));
            [again, a1] = tc.behavior("server/s.mat", 1);   % the same bytes, another event id
            tc.send(again);
            tc.verifyEqual(labclient.Outbox.stateOf(again.bundle_id), "done", tc.said(again.bundle_id));
            tc.verifySubstring(labclient.Outbox.note(again.bundle_id, "done").reason, "a copy of the behavior");
            tc.verifyEqual(height(tc.Be.eventRows(struct("EventId", again.bundle_id))), 0, "not a second event");
            A = tc.Be.artifacts(struct("ArtifactId", a1));
            tc.verifyEqual(height(A), 1, "its file is registered");
            tc.verifyEqual(string(A.produced_by_event_id(1)), string(ev.bundle_id), "as a file of the first event");
            tc.verifyEqual(tc.presentAt("rig/s.mat"), a0);
        end

        function aCopyIsFiledOnlyWhenItAgreesWithTheEvent(tc, Kind)
            % the same bytes recorded again: filed as a copy when the time and every Detail column both
            % give are the same as the database stores them, else held with both values, nothing sent
            tc.start(Kind);
            [ev, ~] = tc.behavior("one/s.mat", 1, Detail=struct("task", "detect", "trials_completed", 12, ...
                "performance", 0.1 + 0.2, "reward", ""));
            tc.send(ev);
            tc.assertEqual(labclient.Outbox.stateOf(ev.bundle_id), "done", tc.said(ev.bundle_id));
            same = {   % the same instant in another zone; a column only the event has; one only the record has
                "2026-11-18T14:00:00.000000+00:00", struct("task", "detect", "performance", 0.1 + 0.2)
                BackendContractTests.At, struct("trials_completed", 12, "stage", "3", "reward", "water")};
            for k = 1:size(same, 1)
                [b, a] = tc.behavior("same" + k + "/s.mat", 1, At=same{k, 1}, Detail=same{k, 2});
                tc.send(b);
                tc.assertEqual(labclient.Outbox.stateOf(b.bundle_id), "done", tc.said(b.bundle_id));
                tc.verifySubstring(labclient.Outbox.note(b.bundle_id, "done").reason, "a copy of the behavior");
                A = tc.Be.artifacts(struct("ArtifactId", a));
                tc.assertEqual(height(A), 1);
                tc.verifyEqual(string(A.produced_by_event_id(1)), string(ev.bundle_id));
            end
            other = {   % what differs, and the two values as they are told
                "2026-11-18T09:00:00.000001-05:00", struct("task", "detect"), "time ", " in the database"
                BackendContractTests.At, struct("trials_completed", 13), "trials_completed 13", ", 12 in the database"
                BackendContractTests.At, struct("task", "Detect"), "task Detect", ", detect in the database"
                BackendContractTests.At, struct("performance", 0.3), "performance 0.3 ", ", 0.30000000000000004 in the database"};
            for k = 1:size(other, 1)
                [b, a] = tc.behavior("other" + k + "/s.mat", 1, At=other{k, 1}, Detail=other{k, 2});
                tc.send(b);
                tc.assertEqual(labclient.Outbox.stateOf(b.bundle_id), "held", tc.said(b.bundle_id));
                n = labclient.Outbox.note(b.bundle_id, "held");
                tc.verifyEqual(n.flags, labclient.Sync.CopyDiffers);
                tc.verifySubstring(n.reason, other{k, 3});
                tc.verifySubstring(n.reason, other{k, 4});
                tc.verifyEqual(height(tc.Be.artifacts(struct("ArtifactId", a))), 0, "nothing of it was sent");
                tc.verifyEqual(height(tc.Be.eventRows(struct("EventId", b.bundle_id))), 0);
            end
            % a person files the last one as a copy all the same
            labclient.Outbox.move(b.bundle_id, "pending", Reason="decided", Flags=labclient.Sync.FileAsCopy);
            labclient.Sync.flush(Budget=30);
            tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "done", tc.said(b.bundle_id));
            tc.verifySubstring(labclient.Outbox.note(b.bundle_id, "done").reason, "performance 0.3 in this record");
            tc.verifyEqual(height(tc.Be.artifacts(struct("ArtifactId", a))), 1);
            tc.verifyEqual(tc.trialsOf(ev.bundle_id), 12);
        end

        function aRecordingsConfigurationIsComparedAsAValue(tc, Kind)
            % hardware_config is jsonb: the order and the spacing of its text are no difference, and the
            % modality an event did not give is the database's default
            tc.start(Kind);
            labclient.Sync.registerTool("contract", struct( ...
                "readSession", @(folder, name) struct("session_id", "", "subject_id", "", "recording_event_id", ""), ...
                "copyOfSession", @(folder, name, sessionId, kind, eventId) [], ...
                "assignSubject", @(folder, name, subjectId) []));
            made = @(name, detail) tc.recordingOf(name, detail);
            first = made("cfg1", struct("n_channels", 64, "hardware_config_json", "{""gain"": 192.0, ""adc"": [1, 2]}"));
            tc.send(first);
            tc.assertEqual(labclient.Outbox.stateOf(first.bundle_id), "done", tc.said(first.bundle_id));
            again = made("cfg2", struct("modality", "ephys", "hardware_config_json", "{""adc"":[1,2],""gain"":192}"));
            tc.send(again);
            tc.assertEqual(labclient.Outbox.stateOf(again.bundle_id), "done", tc.said(again.bundle_id));
            tc.verifySubstring(labclient.Outbox.note(again.bundle_id, "done").reason, "a copy of the recording");
            for detail = {struct("modality", "video"), struct("hardware_config_json", "{""gain"": 193, ""adc"": [1, 2]}")}
                b = made("cfg3", detail{1});
                tc.send(b);
                tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "held", tc.said(b.bundle_id));
                tc.verifyEqual(labclient.Outbox.note(b.bundle_id, "held").flags, labclient.Sync.CopyDiffers);
            end
        end

        function untilCutOverNoSubjectIsAdded(tc, Kind)
            % lab.colony_entry: both backends say where colony records are entered, and refuse a new subject
            tc.start(Kind);
            tc.verifyEqual(tc.Be.colonyEntry(), "database");
            if string(Kind) == "fake"
                tc.Be.ColonyEntry = "master_log";
            else
                tc.Fx.Admin.runCommand("UPDATE lab.colony_entry SET entered_in = 'master_log'");
                tc.addTeardown(@() tc.Fx.Admin.runCommand("UPDATE lab.colony_entry SET entered_in = 'database'"));
            end
            tc.verifyEqual(tc.Be.colonyEntry(), "master_log");
            S = tc.Be.subjects(struct("SubjectId", tc.Subject));
            a = struct("SubjectId", "CUT-" + tc.Key, "ProjectId", string(S.project_id(1)), "Sex", "F");
            err = [];
            try
                tc.Be.addSubject(a);
            catch err
            end
            tc.assertNotEmpty(err, "a new subject until cut-over");
            tc.verifyEqual(string(err.identifier), "CarasLabDB:colonyInMasterLog");
            tc.verifySubstring(string(err.message), "colony records are entered in the master log until cut-over: subject " + ...
                a.SubjectId + " was not added");
            tc.verifySubstring(string(err.message), "Enter it in the master log");
            tc.verifyEqual(height(tc.Be.subjects(struct("SubjectId", a.SubjectId))), 0);
            % what programs record goes on
            b = tc.behavior("cut/s.mat", 1);
            tc.send(b);
            tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "done", tc.said(b.bundle_id));
        end

        function aBehaviorRecordOfARecordingsFileIsAnEventOfItsOwn(tc, Kind)
            % the database takes both events, and keeps one row for the one file
            % (a recording is a dataset's: the database refuses one without a session)
            tc.start(Kind);
            labclient.Sync.registerTool("contract", struct( ...
                "readSession", @(folder, name) struct("session_id", "", "subject_id", "", "recording_event_id", ""), ...
                "copyOfSession", @(folder, name, sessionId, kind, eventId) [], ...
                "assignSubject", @(folder, name, subjectId) []));
            name = "both-" + tc.Key;
            f = tc.file(name + "/both.mat", 1);
            none = labclient.Bundles.noItems();
            a0 = labclient.Bundles.newId();
            ds = struct("name", name, "folder", string(fileparts(f)), "session_id", labclient.Bundles.newId(), ...
                "subject_folder_id", tc.Subject, "recording_start", "");
            it = labclient.Bundles.item(f, Role="raw", Kind="raw", ArtifactId=a0, Sha256=labclient.fileSha256(f), ...
                Root=tc.Root, Rel=tc.rel(name + "/both.mat"));
            r = labclient.Bundles.seal(labclient.Bundles.event(Tool="contract", EventId=labclient.Bundles.newId(), ...
                EventType="recording", OccurredAt=labclient.Bundles.now(), ...
                Detail=struct("acquisition_system_code", "intan_rhx", "duration_s", 12.5), Dataset=ds, Outputs=it));
            tc.send(r);
            tc.assertEqual(labclient.Outbox.stateOf(r.bundle_id), "done", tc.said(r.bundle_id));
            b = tc.eventOf("behavior", struct("task", "detect", "trials_completed", 37), ...
                tc.item(name + "/both.mat", f, labclient.Bundles.newId()), none);
            tc.send(b);
            tc.assertEqual(labclient.Outbox.stateOf(b.bundle_id), "done", tc.said(b.bundle_id));
            E = tc.Be.eventRows(struct("EventId", b.bundle_id));
            tc.assertEqual(height(E), 1, "an event of its own: " + tc.said(b.bundle_id));
            tc.verifyEqual(string(E.event_type(1)), "behavior");
            tc.verifyEqual(tc.trialsOf(b.bundle_id), 37, "with its detail");
            tc.verifyEqual(tc.presentAt(name + "/both.mat"), a0, "the file's one row");
        end

        function sessionsWithEmptyFilesAreEventsOfTheirOwn(tc, Kind)
            % every file with no bytes in it has the same checksum: that makes nothing a copy
            tc.start(Kind);
            ids = strings(1, 2);
            for k = 1:2
                f = tc.file("empty" + k + ".mat", k);
                fid = fopen(f, "w"); fclose(fid);   % no bytes
                b = tc.eventOf("behavior", struct("task", "detect", "trials_completed", k), ...
                    tc.item("empty" + k + ".mat", f, labclient.Bundles.newId()), labclient.Bundles.noItems());
                tc.send(b);
                tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "done", tc.said(b.bundle_id));
                ids(k) = b.bundle_id;
            end
            for k = 1:2
                tc.verifyEqual(height(tc.Be.eventRows(struct("EventId", ids(k)))), 1, tc.said(ids(k)));
                tc.verifyEqual(tc.trialsOf(ids(k)), k);
            end
        end

        function aLateInputOfACorrectedEventGoesToItsVersionInForce(tc, Kind)
            % the input's file comes in after the event was corrected: the edge is the correction's
            tc.start(Kind);
            src = tc.file("late/in.mat", 1);
            inId = labclient.Bundles.newId();
            in = tc.item("late/in.mat", src, inId);
            f = tc.file("late/ev.mat", 2);
            ev = tc.eventOf("behavior", struct("task", "detect", "trials_completed", 12), ...
                tc.item("late/ev.mat", f, labclient.Bundles.newId()), in);
            tc.send(ev);
            tc.assertEqual(labclient.Outbox.stateOf(ev.bundle_id), "done", tc.said(ev.bundle_id));
            E = labclient.Outbox.list(State="pending");
            edges = E.id(E.type == "edges");
            tc.assertNumElements(edges, 1, "the input's edge waits for its file");
            cur = tc.supersede(ev.bundle_id);
            tc.send(tc.eventOf("behavior", struct("task", "detect", "trials_completed", 3), in, labclient.Bundles.noItems()));
            tc.assertEqual(labclient.Outbox.stateOf(edges), "done", tc.said(edges));
            tc.verifySubstring(labclient.Outbox.note(edges, "done").reason, cur);
            L = tc.Be.lineage(tc.presentAt("late/ev.mat"), "up");
            tc.verifyTrue(any(string(L.artifact_id) == inId), "an input of the version in force");
        end

        function aLateInputIsFoundByItsPlaceAndBytes(tc, Kind)
            % an input named by an id minted for bytes the database has already, under the id they
            % were first registered with
            tc.start(Kind);
            [p, a0, f0] = tc.behavior("known/in.mat", 1);
            tc.send(p);
            tc.assertEqual(labclient.Outbox.stateOf(p.bundle_id), "done", tc.said(p.bundle_id));
            f = tc.file("known/ev.mat", 2);
            a = labclient.Bundles.newId();
            ev = tc.eventOf("behavior", struct("task", "detect", "trials_completed", 12), tc.item("known/ev.mat", f, a), ...
                tc.item("known/in.mat", f0, labclient.Bundles.newId()));
            tc.send(ev);
            tc.assertEqual(labclient.Outbox.stateOf(ev.bundle_id), "done", tc.said(ev.bundle_id));
            tc.verifyEmpty(labclient.Outbox.list(State="pending"), "nothing waits for an id that never comes");
            L = tc.Be.lineage(a, "up");
            tc.verifyTrue(any(string(L.artifact_id) == string(a0)), "the edge names the file's row");
        end

        function aCopyOfTheFilesOfARetractedEventIsHeld(tc, Kind)
            % a retracted event's files stay active rows: a record of the same bytes is not filed under it
            tc.start(Kind);
            [ev, a0] = tc.behavior("wrong/s.mat", 1);
            tc.send(ev);
            tc.assertEqual(labclient.Outbox.stateOf(ev.bundle_id), "done", tc.said(ev.bundle_id));
            tc.retract(ev.bundle_id);
            tc.verifyEqual(height(tc.Be.artifacts(struct("ArtifactId", a0))), 1, "its file is still an active row");
            [again, a1] = tc.behavior("right/s.mat", 1);   % the same bytes, recorded again
            tc.send(again);
            tc.verifyEqual(labclient.Outbox.stateOf(again.bundle_id), "held", tc.said(again.bundle_id));
            tc.verifySubstring(labclient.Outbox.note(again.bundle_id, "held").reason, "which was retracted");
            tc.verifyEqual(height(tc.Be.artifacts(struct("ArtifactId", a1))), 0, "nothing filed under the withdrawn event");
            tc.verifyEqual(height(tc.Be.eventRows(struct("EventId", again.bundle_id, "ActiveOnly", false))), 0);
        end

        function aFilesRecordOfACorrectedEventGoesToItsVersionInForce(tc, Kind)
            % a files record does not wait for an event that was corrected, or retracted, since it was sent
            tc.start(Kind);
            [ev, a0, f0] = tc.behavior("corr/s.mat", 1);
            tc.send(ev);
            tc.assertEqual(labclient.Outbox.stateOf(ev.bundle_id), "done", tc.said(ev.bundle_id));
            cur = tc.supersede(ev.bundle_id);
            copyRecord = @(name, id) labclient.Bundles.files(Tool="contract", EventId=ev.bundle_id, Outputs=labclient.Bundles.item( ...
                tc.file(name, 1), Role="raw", Kind="session", ArtifactId=id, Root=tc.Root, Rel=tc.rel(name), ...
                Sha256=labclient.fileSha256(f0), ...
                Attributes=struct("copied_from", a0, "copied_from_sha256", labclient.fileSha256(f0))));
            id = labclient.Bundles.newId();
            fb = copyRecord("corr/copy1/s.mat", id);   % a copy of its file, recorded after the correction
            tc.send(fb);
            tc.verifyEqual(labclient.Outbox.stateOf(fb.bundle_id), "done", tc.said(fb.bundle_id));
            A = tc.Be.artifacts(struct("ArtifactId", id));
            tc.assertEqual(height(A), 1, "registered, not waiting for an event that is there");
            tc.verifyEqual(string(A.produced_by_event_id(1)), cur, "as a file of the event's version in force");
            tc.verifySubstring(labclient.Outbox.note(fb.bundle_id, "done").reason, cur);

            tc.retract(cur);
            id2 = labclient.Bundles.newId();
            fb2 = copyRecord("corr/copy2/s.mat", id2);
            tc.send(fb2);
            tc.verifyEqual(labclient.Outbox.stateOf(fb2.bundle_id), "held", tc.said(fb2.bundle_id));
            tc.verifySubstring(labclient.Outbox.note(fb2.bundle_id, "held").reason, "which was retracted");
            tc.verifyEqual(height(tc.Be.artifacts(struct("ArtifactId", id2))), 0);
        end

        function aNewFileOfACorrectedEventIsRefused(tc, Kind)
            % a file belongs to the version of its event in force: one registered as the replaced version's is refused
            tc.start(Kind);
            ev = tc.behavior("newfile/s.mat", 1);
            tc.send(ev);
            tc.assertEqual(labclient.Outbox.stateOf(ev.bundle_id), "done", tc.said(ev.bundle_id));
            cur = tc.supersede(ev.bundle_id);
            a = struct("ArtifactId", "", "ProducedByEventId", ev.bundle_id, "StorageRootId", tc.RootId, ...
                "RelativePath", tc.rel("newfile/late.csv"), ...
                "Checksum", labclient.fileSha256(tc.file("newfile/late.csv", 2)), "SizeBytes", NaN, ...
                "Role", "derived", "Format", "csv", "AttributesJson", "{}");
            err = [];
            try
                tc.Be.addArtifact(a);
            catch err
            end
            tc.assertNotEmpty(err, "a new file of the version replaced");
            tc.verifySubstring(string(err.message), "event " + ev.bundle_id + " was corrected by " + cur + ": ");
            tc.verifyEmpty(tc.presentAt("newfile/late.csv"), "nothing was registered");
            a.ProducedByEventId = cur;
            id = tc.Be.addArtifact(a);
            tc.verifyEqual(tc.presentAt("newfile/late.csv"), string(id), "the version in force takes it");
        end

        function aSaveAfterTheEventWasCorrectedReplacesItsFileInForce(tc, Kind)
            % a toolbox names the first version of its file at every save (Replaces); a person's correction of
            % the event since re-pointed the file to a new row, so the row named is superseded: the save still
            % replaces the file, through that row's version in force, and nothing is left present beside it
            tc.start(Kind);
            name = "fixed/s.mat";
            [ev, a0] = tc.behavior(name, 1);
            tc.send(ev);
            tc.assertEqual(labclient.Outbox.stateOf(ev.bundle_id), "done", tc.said(ev.bundle_id));
            tc.supersede(ev.bundle_id);
            a1 = tc.presentAt(name);
            tc.assertEqual(numel(a1), 1, "the correction re-pointed the file: one row of it in force");
            tc.assertNotEqual(a1, string(a0), "the row in force is the correction's");
            [fb, id] = tc.savedAgain(ev, name, 2, a0, datetime("now", "TimeZone", "UTC"));
            tc.send(fb);
            tc.verifyEqual(labclient.Outbox.stateOf(fb.bundle_id), "done", tc.said(fb.bundle_id));
            tc.verifyEqual(tc.presentAt(name), string(id), "the new bytes are the one file at the path");
            D = tc.Be.fileDisposition(a1);
            tc.assertEqual(height(D), 1, "the file in force is recorded as gone");
            tc.verifyEqual([string(D.disposition(1)), string(D.successor_artifact_id(1))], ["replaced", string(id)]);
            tc.verifySubstring(labclient.Outbox.note(fb.bundle_id, "done").reason, a1);
            tc.verifyEqual(height(tc.Be.fileDisposition(a0)), 1, "the superseded row's file is the same file");

            % a row withdrawn since (retracted) is not marked replaced: the save says so
            [ev2, b0] = tc.behavior("withdrawn/s.mat", 3);
            tc.send(ev2);
            tc.assertEqual(labclient.Outbox.stateOf(ev2.bundle_id), "done", tc.said(ev2.bundle_id));
            tc.retractFile(b0);
            [fb2, id2] = tc.savedAgain(ev2, "withdrawn/s.mat", 4, b0, datetime("now", "TimeZone", "UTC"));
            tc.send(fb2);
            tc.verifyEqual(labclient.Outbox.stateOf(fb2.bundle_id), "done", tc.said(fb2.bundle_id));
            tc.verifySubstring(labclient.Outbox.note(fb2.bundle_id, "done").reason, "withdrawn");
            tc.verifyEqual(tc.presentAt("withdrawn/s.mat"), string(id2));
            tc.verifyEqual(height(tc.Be.fileDisposition(b0)), 0, "nothing is recorded against a withdrawn row");
        end

        function aFileWrittenAgainWithEarlierBytesIsRestored(tc, Kind)
            % CarasLabDB.recordEvent's last step: an output records the file it took the place of as replaced,
            % also when its bytes are a file registered already, which is then restored
            tc.start(Kind);
            name = "redo/out.mat";
            [r1, a1] = tc.analysis(name, 1, "");
            tc.send(r1);
            tc.assertEqual(labclient.Outbox.stateOf(r1.bundle_id), "done", tc.said(r1.bundle_id));
            [r2, a2] = tc.analysis(name, 2, a1);
            tc.send(r2);
            tc.assertEqual(labclient.Outbox.stateOf(r2.bundle_id), "done", tc.said(r2.bundle_id));
            tc.verifyEqual(tc.presentAt(name), a2);
            r3 = tc.analysis(name, 1, a2);   % v1's bytes again, in place of v2
            tc.send(r3);
            tc.verifyEqual(labclient.Outbox.stateOf(r3.bundle_id), "done", tc.said(r3.bundle_id));
            tc.verifySubstring(labclient.Outbox.note(r3.bundle_id, "done").reason, "already registered with the same bytes");
            tc.verifyEqual(tc.presentAt(name), a1, "v1 restored, v2 replaced");
            D1 = tc.Be.dispositions(a1);
            tc.verifyEqual(reshape(string(D1.disposition), 1, []), ["restored", "replaced"], "newest first");
            D2 = tc.Be.dispositions(a2);
            tc.verifyEqual([string(D2.disposition(1)), string(D2.successor_artifact_id(1))], ["replaced", a1]);
        end

        function filesWithoutIdsAreRegisteredOnceAlsoWhenSentAgain(tc, Kind)
            % An item made without ArtifactId= (labclient.Bundles.item's default) has no id of its
            % own: in a files record, and in a record that is a copy of an event's files, its file
            % gets the database's id ("" is no uuid: it is never asked for or sent). Sent again,
            % each file is found by its place and bytes: nothing is registered twice, and what
            % replaced what is recorded once.
            tc.start(Kind);
            [ev, a0] = tc.behavior("noid/s.mat", 1);
            tc.send(ev);
            tc.assertEqual(labclient.Outbox.stateOf(ev.bundle_id), "done", tc.said(ev.bundle_id));

            % a files record: new bytes at the path of the event's file, and a file beside it
            f1 = tc.file("noid/s.mat", 2);
            f2 = tc.file("noid/summary.csv", 3);
            items = [labclient.Bundles.item(f1, Role="raw", Kind="session", Root=tc.Root, Rel=tc.rel("noid/s.mat"), ...
                    Sha256=labclient.fileSha256(f1), Replaces=a0), ...
                labclient.Bundles.item(f2, Role="derived", Kind="summary", Root=tc.Root, Rel=tc.rel("noid/summary.csv"), ...
                    Sha256=labclient.fileSha256(f2))];
            tc.assertEqual([items.artifact_id], ["" ""], "no id minted for either file");
            fb = labclient.Bundles.files(Tool="contract", EventId=ev.bundle_id, Outputs=items);
            tc.send(fb);
            tc.assertEqual(labclient.Outbox.stateOf(fb.bundle_id), "done", tc.said(fb.bundle_id));
            A = tc.Be.artifacts(struct("StorageRootId", tc.RootId, "RelativePath", tc.rel("noid/s.mat")));
            tc.assertEqual(height(A), 2, "the event's file and the one saved in its place");
            a1 = string(A.artifact_id(string(A.checksum) == labclient.fileSha256(f1)));
            tc.assertNumElements(a1, 1);
            tc.verifyGreaterThan(strlength(a1), 0, "the backend gave it an id");
            tc.verifyEqual(string(A.produced_by_event_id(string(A.artifact_id) == a1)), string(ev.bundle_id));
            tc.verifyEqual(tc.presentAt("noid/s.mat"), a1, "the new bytes are the present file");
            D = tc.Be.dispositions(a0);
            tc.assertEqual(height(D), 1, "the file it names is replaced");
            tc.verifyEqual([string(D.disposition(1)), string(D.successor_artifact_id(1))], ["replaced", a1]);
            tc.verifyEqual(height(tc.Be.artifacts(struct("StorageRootId", tc.RootId, ...
                "RelativePath", tc.rel("noid/summary.csv")))), 1);

            labclient.Outbox.move(fb.bundle_id, "pending", Reason="sent again by the test");
            labclient.Sync.flush(Budget=30);
            tc.verifyEqual(labclient.Outbox.stateOf(fb.bundle_id), "done", tc.said(fb.bundle_id));
            tc.verifyEqual(height(tc.Be.artifacts(struct("StorageRootId", tc.RootId, "RelativePath", tc.rel("noid/s.mat")))), 2, ...
                "no second row for the file");
            tc.verifyEqual(height(tc.Be.artifacts(struct("StorageRootId", tc.RootId, ...
                "RelativePath", tc.rel("noid/summary.csv")))), 1);
            tc.verifyEqual(height(tc.Be.dispositions(a0)), 1, "replaced once");
            tc.verifyEqual(height(tc.Be.dispositions(a1)), 0);
            tc.verifyEqual(tc.presentAt("noid/s.mat"), a1);

            % a record of the bytes of that file, from another place, its file with no id: a copy
            f3 = tc.file("noid/elsewhere/s.mat", 2);
            it = labclient.Bundles.item(f3, Role="raw", Kind="session", Root=tc.Root, ...
                Rel=tc.rel("noid/elsewhere/s.mat"), Sha256=labclient.fileSha256(f3));
            tc.assertEqual(it.artifact_id, "");
            again = labclient.Bundles.seal(labclient.Bundles.event(Tool="contract", EventId=labclient.Bundles.newId(), ...
                EventType="behavior", OccurredAt=BackendContractTests.At, ...
                Detail=struct("task", "detect", "trials_completed", 12), Outputs=it, SubjectId=tc.Subject));
            tc.send(again);
            tc.assertEqual(labclient.Outbox.stateOf(again.bundle_id), "done", tc.said(again.bundle_id));
            tc.verifySubstring(labclient.Outbox.note(again.bundle_id, "done").reason, "a copy of the behavior");
            C = tc.Be.artifacts(struct("StorageRootId", tc.RootId, "RelativePath", tc.rel("noid/elsewhere/s.mat")));
            tc.assertEqual(height(C), 1, "its file is registered");
            tc.verifyGreaterThan(strlength(string(C.artifact_id(1))), 0);
            tc.verifyEqual(string(C.produced_by_event_id(1)), string(ev.bundle_id), "as a file of the first event");
            tc.verifyEqual(height(tc.Be.eventRows(struct("EventId", again.bundle_id))), 0, "not a second event");

            labclient.Outbox.move(again.bundle_id, "pending", Reason="sent again by the test");
            labclient.Sync.flush(Budget=30);
            tc.verifyEqual(labclient.Outbox.stateOf(again.bundle_id), "done", tc.said(again.bundle_id));
            tc.verifyEqual(height(tc.Be.artifacts(struct("StorageRootId", tc.RootId, ...
                "RelativePath", tc.rel("noid/elsewhere/s.mat")))), 1, "registered once");
            tc.verifyEqual(height(tc.Be.eventRows(struct("EventId", again.bundle_id))), 0);

            % "" is no id to look for, for either backend
            tc.verifyError(@() tc.Be.artifacts(struct("ArtifactId", "")), ?MException);
        end

        function aDeletionSentAgainIsRecordedOnce(tc, Kind)
            % a files record of a disposition with no successor (deleted), sent again (its first
            % answer lost): the backend gives "no successor" as the database does, and the client
            % finds the deletion it recorded instead of recording it twice (refused: gone already)
            tc.start(Kind);
            [ev, a0] = tc.behavior("deleted.mat", 1);
            tc.send(ev);
            tc.assertEqual(labclient.Outbox.stateOf(ev.bundle_id), "done", tc.said(ev.bundle_id));
            fb = labclient.Bundles.files(Tool="contract", EventId=ev.bundle_id, ...
                Dispositions=labclient.Bundles.disposition(a0, "deleted", Note="BackendContractTests: cleaned up"));
            tc.send(fb);
            tc.verifyEqual(labclient.Outbox.stateOf(fb.bundle_id), "done", tc.said(fb.bundle_id));
            D = tc.Be.dispositions(a0);
            tc.assertEqual(height(D), 1);
            tc.verifyEqual(string(D.disposition(1)), "deleted");
            succ = string(D.successor_artifact_id(1));
            tc.verifyTrue(ismissing(succ) || succ == "", "no successor");
            tc.verifyEmpty(tc.presentAt("deleted.mat"), "not present");

            labclient.Outbox.move(fb.bundle_id, "pending", Reason="sent again by the test");
            labclient.Sync.flush(Budget=30);
            tc.verifyEqual(labclient.Outbox.stateOf(fb.bundle_id), "done", tc.said(fb.bundle_id));
            tc.verifyEqual(height(tc.Be.dispositions(a0)), 1, "recorded once");
        end

        function aRecordOfASubjectTheDatabaseDoesNotHaveIsHeld(tc, Kind)
            tc.start(Kind);
            b = tc.behavior("nobody.mat", 1, Subject="NO-SUCH-" + tc.Key);
            tc.send(b);
            tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "held", tc.said(b.bundle_id));
            n = labclient.Outbox.note(b.bundle_id, "held");
            tc.verifyTrue(any(n.flags == labclient.Sync.NeedsSubject));
            tc.verifySubstring(n.reason, "NO-SUCH-" + tc.Key);
            tc.verifyEqual(height(tc.Be.eventRows(struct("EventId", b.bundle_id))), 0);
        end

        function aNameTheDatabaseDoesNotTakeIsRefusedAndItsRecordHeld(tc, Kind)
            % printable ASCII only, none of < > : " | ? *: the backend refuses such a path (the
            % database's CHECK, the fake's copy of it) and writes nothing; a record naming one is
            % held where it is made, and never sent
            tc.start(Kind);
            names = ["caf" + char(233) + ".mat", "cafe" + char(769) + ".mat", "what?.mat", "a:b.mat"];
            for name = names
                req = tc.request("behavior", struct("task", "detect"));
                req.Outputs = struct("artifact_id", labclient.Bundles.newId(), "storage_root_id", tc.RootId, ...
                    "relative_path", tc.rel(name), "checksum", labclient.fileSha256(name, Text=true), ...
                    "size_bytes", 1, "role", "raw", "format", "mat", "attributes_json", "{}", "replaces", "");
                tc.verifyError(@() tc.Be.recordEvent(req), ?MException, name);
                tc.verifyEqual(height(tc.Be.eventRows(struct("EventId", req.EventId))), 0, "nothing written: " + name);
            end
            b = tc.behavior("na" + char(239) + "ve.mat", 1);
            tc.send(b);
            tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "held", tc.said(b.bundle_id));
            n = labclient.Outbox.note(b.bundle_id, "held");
            tc.verifyTrue(any(n.flags == labclient.Outbox.NotSendable));
            tc.verifySubstring(n.reason, "U+00EF");
            tc.verifyEqual(height(tc.Be.eventRows(struct("EventId", b.bundle_id))), 0);

            % a name that ends in a period or a space (Windows drops both): held where the record
            % is made, by the client's own judgment of the path
            f = tc.file("ends.mat", 2);
            it = labclient.Bundles.item(f, Role="raw", Kind="session", ArtifactId=labclient.Bundles.newId(), ...
                Sha256=labclient.fileSha256(f), Root=tc.Root, Rel=tc.rel("REV-1./ends.mat"));
            p = labclient.Bundles.seal(labclient.Bundles.event(Tool="contract", EventId=labclient.Bundles.newId(), ...
                EventType="behavior", OccurredAt=labclient.Bundles.now(), ...
                Detail=struct("task", "detect", "trials_completed", 12), Outputs=it, SubjectId=tc.Subject));
            tc.send(p);
            tc.verifyEqual(labclient.Outbox.stateOf(p.bundle_id), "held", tc.said(p.bundle_id));
            n = labclient.Outbox.note(p.bundle_id, "held");
            tc.verifyTrue(any(n.flags == labclient.Outbox.NotSendable));
            tc.verifySubstring(n.reason, "ends in a period or a space");
            tc.verifyEqual(height(tc.Be.eventRows(struct("EventId", p.bundle_id))), 0);
        end

        function aDatasetsRecordingMakesItsSession(tc, Kind)
            % a record about a dataset folder, through its tool's hooks: the session is made, the event is in it
            tc.start(Kind);
            labclient.Sync.registerTool("contract", struct( ...
                "readSession", @(folder, name) struct("session_id", "", "subject_id", "", "recording_event_id", ""), ...
                "copyOfSession", @(folder, name, sessionId, kind, eventId) [], ...
                "assignSubject", @(folder, name, subjectId) []));
            name = "ds-" + tc.Key;
            f = tc.file(name + "/raw.dat", 1);
            folder = string(fileparts(f));
            sid = labclient.Bundles.newId();
            ds = struct("name", name, "folder", folder, "session_id", sid, "subject_folder_id", tc.Subject, ...
                "recording_start", "");
            a = labclient.Bundles.newId();
            it = labclient.Bundles.item(f, Role="raw", Kind="raw", ArtifactId=a, Sha256=labclient.fileSha256(f), ...
                Root=tc.Root, Rel=tc.rel(name + "/raw.dat"));
            b = labclient.Bundles.seal(labclient.Bundles.event(Tool="contract", EventId=labclient.Bundles.newId(), EventType="recording", ...
                OccurredAt=labclient.Bundles.now(), Detail=struct("acquisition_system_code", "intan_rhx", "duration_s", 12.5), ...
                Dataset=ds, Outputs=it));
            tc.send(b);
            tc.verifyEqual(labclient.Outbox.stateOf(b.bundle_id), "done", tc.said(b.bundle_id));
            T = tc.Be.sessions(struct("SessionId", sid));
            tc.verifyEqual(height(T), 1, "the session the record names was made");
            tc.verifyEqual(string(T.subject_id(1)), tc.Subject);
            tc.verifyEqual(string(T.label(1)), name);
            tc.verifyEqual(double(T.storage_root_id(1)), tc.RootId);
            tc.verifyEqual(string(T.relative_path(1)), tc.rel(name));
            E = tc.Be.eventRows(struct("EventId", b.bundle_id));
            tc.verifyEqual(height(E), 1);
            tc.verifyEqual(string(E.session_id(1)), sid);
            tc.verifyEqual(string(E.subject_id(1)), tc.Subject);
            A = tc.Be.artifacts(struct("ArtifactId", a));
            tc.verifyEqual(string(A.session_id(1)), sid, "its file is the session's");
            S = tc.Be.sessions(struct("StorageRootId", tc.RootId, "RelativePath", tc.rel(name)));
            tc.verifyEqual(string(S.session_id), sid, "found by where its folder is, as the client looks for it");
        end

        % ---- what a backend refuses ---------------------------------------------------------------------

        function aDetailFieldThatIsNoColumnIsRefused(tc, Kind)
            tc.start(Kind);
            wrong = struct("analysis", struct("task", "t"), "recording", struct("trials_completed", 3), ...
                "behavior", struct("trials", 3), "husbandry", struct("measure", "weight", "grams", 20));
            for type = ["analysis" "recording" "behavior" "husbandry"]
                req = tc.request(type, wrong.(type));
                tc.verifyError(@() tc.Be.recordEvent(req), "CarasLabDB:invalidValue", type);
                tc.verifyEqual(height(tc.Be.eventRows(struct("EventId", req.EventId))), 0, "nothing written: " + type);
            end
            % every column there is, of the two types a rig records
            req = tc.request("behavior", struct("task", "detect", "paradigm", "go/no-go", "stage", "3", ...
                "trials_completed", 120, "performance", 0.75, "reward", "water"));
            out = tc.Be.recordEvent(req);
            tc.verifyNotEqual(string(out.Outcome), "existing");
            tc.verifyEqual(height(tc.Be.eventRows(struct("EventId", req.EventId))), 1);
            req2 = tc.request("husbandry", struct("measure", "weight", "weight_g", 70.5, "water_ml", 1.5, ...
                "health_status", "bright, alert"));
            tc.Be.recordEvent(req2);
            tc.verifyEqual(height(tc.Be.eventRows(struct("EventId", req2.EventId))), 1);

            % the same record again is the same record; the same id with another digest is a conflict
            out = tc.Be.recordEvent(req);
            tc.verifyEqual(string(out.Outcome), "existing");
            other = req;
            other.Digest = labclient.fileSha256(req.EventId + "/other", Text=true);
            tc.verifyError(@() tc.Be.recordEvent(other), "CarasLabDB:idConflict");
            tc.verifyEqual(height(tc.Be.eventRows(struct("EventId", req.EventId))), 1);
        end

        function twoOutputsThatAreOneFileAreRefused(tc, Kind)
            % CarasLabDB.recordEvent refuses two outputs naming one file (root and path), also when
            % the paths are one only as the database writes them ('a\b' is 'a/b'); nothing is written
            tc.start(Kind);
            o = struct("artifact_id", labclient.Bundles.newId(), "storage_root_id", tc.RootId, ...
                "relative_path", tc.rel("twice.mat"), "checksum", labclient.fileSha256(tc.Key + "|twice", Text=true), ...
                "size_bytes", 1, "role", "raw", "format", "mat", "attributes_json", "{}", "replaces", "");
            o2 = o;
            o2.artifact_id = labclient.Bundles.newId();
            o2.checksum = labclient.fileSha256(tc.Key + "|twice again", Text=true);
            req = tc.request("behavior", struct("task", "detect"));
            req.Outputs = [o, o2];
            tc.verifyError(@() tc.Be.recordEvent(req), "CarasLabDB:invalidValue", "one path twice");
            tc.verifyEqual(height(tc.Be.eventRows(struct("EventId", req.EventId))), 0, "nothing written");
            o3 = o2;
            o3.relative_path = strrep(tc.rel("twice.mat"), "/", "\");
            req = tc.request("behavior", struct("task", "detect"));
            req.Outputs = [o, o3];
            tc.verifyError(@() tc.Be.recordEvent(req), "CarasLabDB:invalidValue", "one file as the database writes the path");
            tc.verifyEqual(height(tc.Be.eventRows(struct("EventId", req.EventId))), 0, "nothing written");
            tc.verifyEqual(height(tc.Be.artifacts(struct("StorageRootId", tc.RootId, "RelativePath", tc.rel("twice.mat")))), 0);
        end

        function aDispositionThePolicyDoesNotAllowIsRefused(tc, Kind)
            tc.start(Kind);
            [ev, a0] = tc.behavior("kept.mat", 1);
            tc.send(ev);
            tc.assertEqual(labclient.Outbox.stateOf(ev.bundle_id), "done", tc.said(ev.bundle_id));
            [ev2, other] = tc.behavior("elsewhere.mat", 2);   % other bytes at another path
            tc.send(ev2);
            tc.assertEqual(labclient.Outbox.stateOf(ev2.bundle_id), "done", tc.said(ev2.bundle_id));
            t = datetime(2026, 11, 18, 10, 0, 0, "TimeZone", "UTC");
            d = @(what, successor, at) struct("ArtifactId", a0, "Disposition", what, "SuccessorArtifactId", successor, ...
                "OccurredAt", at, "Note", "contract test", "AttributesJson", "{}");
            here = struct("ArtifactId", a0, "PresentOnly", true);

            % a file that is present cannot be restored; a replacement is other bytes at the SAME path; a move
            % keeps the bytes; a deleted file has no successor; every disposition says when
            tc.verifyError(@() tc.Be.addDisposition(d("restored", "", t)), ?MException, "restored while present");
            tc.verifyError(@() tc.Be.addDisposition(d("replaced", other, t)), ?MException, "replaced by a file elsewhere");
            tc.verifyError(@() tc.Be.addDisposition(d("moved", other, t)), ?MException, "moved to other bytes");
            tc.verifyError(@() tc.Be.addDisposition(d("deleted", other, t)), ?MException, "deleted, with a successor");
            tc.verifyError(@() tc.Be.addDisposition(d("deleted", "", NaT("TimeZone", "UTC"))), ?MException, "no time");
            tc.verifyEqual(height(tc.Be.dispositions(a0)), 0, "nothing was recorded by a refused disposition");
            tc.verifyEqual(height(tc.Be.artifacts(here)), 1);

            tc.Be.addDisposition(d("deleted", "", t));
            tc.verifyEqual(height(tc.Be.artifacts(here)), 0, "a deleted file is not present");
            tc.verifyEqual(height(tc.Be.artifacts(struct("ArtifactId", a0))), 1, "its row is still there");
            tc.verifyError(@() tc.Be.addDisposition(d("deleted", "", t + hours(1))), ?MException, "gone already");
            tc.Be.addDisposition(d("restored", "", t + hours(2)));
            tc.verifyEqual(height(tc.Be.artifacts(here)), 1, "restored: present again");
            D = tc.Be.dispositions(a0);
            tc.verifyEqual(reshape(string(D.disposition), 1, []), ["restored", "deleted"], "newest first");
        end

        % ---- what the reads give ---------------------------------------------------------------------------

        function theReadsGiveWhatTheClientReads(tc, Kind)
            % the columns labclient reads, converted the way it converts them; and an answer of no rows
            % that still has its columns (the client reads a column of an empty answer in several places)
            tc.start(Kind);
            [ev, a0] = tc.behavior("read.mat", 1);
            tc.send(ev);
            tc.assertEqual(labclient.Outbox.stateOf(ev.bundle_id), "done", tc.said(ev.bundle_id));
            has = @(T, names) all(ismember(names, string(T.Properties.VariableNames)));
            nobody = labclient.Bundles.newId();

            R = tc.Be.storageRoots();
            tc.verifyTrue(has(R, ["root_id" "name"]));
            tc.verifyEqual(double(R.root_id(string(R.name) == tc.Root)), tc.RootId);

            p = tc.Be.person();
            tc.verifyTrue(isfield(p, "PersonId") && isfield(p, "Login"));
            tc.verifyGreaterThan(strlength(string(p.Login)), 0);

            S = tc.Be.subjects(struct("SubjectId", tc.Subject));
            tc.verifyEqual(height(S), 1);
            tc.verifyTrue(has(S, ["subject_id" "project_id" "species_code" "sex"]));
            tc.verifyEqual(string(S.subject_id(1)), tc.Subject);
            none = tc.Be.subjects(struct("SubjectId", "NO-SUCH-" + tc.Key));
            tc.verifyEqual(height(none), 0);
            tc.verifyTrue(has(none, "subject_id"), "no rows, the columns all the same");

            P = tc.Be.projects();
            tc.verifyTrue(has(P, ["project_id" "name"]));
            tc.verifyTrue(any(string(P.project_id) == string(S.project_id(1))), "the subject's project is one of them");
            Sp = tc.Be.species();
            tc.verifyTrue(has(Sp, ["code" "common_name"]));
            tc.verifyTrue(any(string(Sp.code) == string(S.species_code(1))));
            tc.verifyTrue(has(tc.Be.persons(struct("Email", "nobody-" + tc.Key + "@example.invalid")), "person_id"));

            E = tc.Be.eventRows(struct("EventId", ev.bundle_id));
            tc.verifyTrue(has(E, ["event_id" "event_type" "subject_id" "session_id"]));
            tc.verifyEqual(string(E.event_id(1)), string(ev.bundle_id));
            none = tc.Be.eventRows(struct("EventId", nobody));
            tc.verifyEqual(height(none), 0);
            tc.verifyTrue(has(none, ["event_id" "subject_id"]));

            A = tc.Be.artifacts(struct("ArtifactId", a0));
            tc.verifyTrue(has(A, ["artifact_id" "produced_by_event_id" "storage_root_id" "relative_path" ...
                "checksum" "role" "session_id"]));
            tc.verifyEqual(strlength(string(A.checksum(1))), 64);
            byBytes = tc.Be.artifacts(struct("Checksum", string(A.checksum(1)), "Role", "raw"));
            tc.verifyEqual(string(byBytes.artifact_id), a0, "found by its bytes, as a copy is looked for");
            none = tc.Be.artifacts(struct("StorageRootId", tc.RootId, "RelativePath", tc.rel("no-such.mat")));
            tc.verifyEqual(height(none), 0);
            tc.verifyTrue(has(none, ["artifact_id" "checksum"]), "no rows, the columns all the same");
            tc.verifyEqual(numel(string(none.checksum)), 0);

            D = tc.Be.dispositions(a0);
            tc.verifyEqual(height(D), 0);
            T = tc.Be.sessions(struct("SessionId", nobody));
            tc.verifyEqual(height(T), 0);
            tc.verifyTrue(has(T, ["session_id" "subject_id" "label" "storage_root_id" "relative_path"]));

            % when a disposition happened, as the client reads it to order two versions
            t = datetime(2026, 11, 18, 10, 30, 0, "TimeZone", "America/New_York");
            tc.Be.addDisposition(struct("ArtifactId", a0, "Disposition", "deleted", "SuccessorArtifactId", "", ...
                "OccurredAt", t, "Note", "", "AttributesJson", "{}"));
            D = tc.Be.dispositions(a0);
            tc.verifyTrue(has(D, ["disposition" "successor_artifact_id" "occurred_at"]));
            tc.verifyEqual(string(D.disposition(1)), "deleted");
            at = D.occurred_at(1);
            tc.assertClass(at, "datetime");
            if isempty(at.TimeZone); at.TimeZone = "local"; end   % as labclient.Sync.whenOf reads it
            tc.verifyTrue(at == t, "the instant that was written: " + string(at));
            tc.verifyEqual(height(tc.Be.verifications(a0)), 0);

            % the tags and variable values of rows: a subject that has none, and one the database does not have,
            % give no rows and the columns all the same (labclient.SubjectCache reads a column of the answer)
            G = tc.Be.entityTags("subject", [tc.Subject, "NO-SUCH-" + tc.Key]);
            tc.verifyEqual(height(G), 0);
            tc.verifyTrue(has(G, ["entity_id" "tag" "display_tag" "namespace" "value" "applied_at"]));
            tc.verifyEqual(numel(string(G.tag)), 0);
            V = tc.Be.entityVariables("subject", [tc.Subject, "NO-SUCH-" + tc.Key]);
            tc.verifyEqual(height(V), 0);
            tc.verifyTrue(has(V, ["entity_id" "variable" "label" "value" "value_num" "value_text" "units" ...
                "value_type" "set_at"]));
            tc.verifyClass(V.value_num, "double");
            tc.verifyEqual(height(tc.Be.entityTags("subject", strings(1, 0))), 0, "no id asked about");
        end
    end
end
