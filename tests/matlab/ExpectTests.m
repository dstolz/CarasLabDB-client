classdef (SharedTestFixtures = {LabScratchDb}) ExpectTests < matlab.unittest.TestCase
%EXPECTTESTS Tests of Expect= on the in-place updates, and of the path-prefix searches.
%
%   results = runtests("tests/matlab/ExpectTests.m")
%
%   The "NoDatabase" tests check the SQL sent, against RECORDINGCONNECTION;
%   the "Database" ones run against the scratch database of the shared
%   fixture LABSCRATCHDB (opt-in; see "help LabScratchDb"). Somebody else's
%   change is made on the administrator's connection, a session of its own.
%   A tag namespace made here is named mt_*, as TagTests expects of every
%   namespace a test adds to the shared database.
%
%   See also CLIENTAPITESTS, LABSCRATCHDB, RECORDINGCONNECTION.

    properties
        Fx      % the LabScratchDb shared fixture
    end

    properties (Constant)
        PersonId = "00000000-0000-0000-0000-000000000001"
    end

    methods (TestClassSetup)
        function getFixture(tc)
            tc.Fx = tc.getSharedTestFixtures("LabScratchDb");
        end
    end

    % =====================================================================
    % Without a database
    % =====================================================================
    methods (Test, TestTags = {'NoDatabase'})
        function expectIsPartOfTheUpdate(tc)
            [db, conn] = ExpectTests.recordingDb();
            tc.verifyError(@() db.updateSubject("S-1", Sex="M"), "CarasLabDB:subjectNotFound");
            tc.assertSize(conn.Log, [1 1]);
            tc.verifySubstring(conn.Log(1), "UPDATE lab.subject SET sex = 'M' WHERE subject_id = 'S-1' RETURNING");

            conn.clearLog();
            e = struct("sex", "F", "notes", missing, "date_of_birth", datetime(2026, 7, 2));
            tc.verifyError(@() db.updateSubject("S-1", Sex="M", Expect=e), "CarasLabDB:subjectNotFound");
            tc.assertSize(conn.Log, [2 1]);
            tc.verifySubstring(conn.Log(1), "WHERE subject_id = 'S-1' AND sex IS NOT DISTINCT FROM 'F' AND " + ...
                "notes IS NOT DISTINCT FROM NULL AND date_of_birth IS NOT DISTINCT FROM '2026-07-02' RETURNING");
            tc.verifySubstring(conn.Log(2), "sex::text AS held_1");

            conn.clearLog();
            at = datetime(2026, 7, 2, 10, 0, 0, "TimeZone", "America/New_York");
            tc.verifyError(@() db.updateSession("s", Rig="a", Expect=struct("started_at", at)), ...
                "CarasLabDB:sessionNotFound");
            tc.verifySubstring(conn.Log(1), ...
                "started_at IS NOT DISTINCT FROM TIMESTAMPTZ '2026-07-02 10:00:00.000000-04:00'");
        end

        function aRowThatHoldsSomethingElseIsRowChanged(tc)
            [db, conn] = ExpectTests.recordingDb();
            conn.Results(" AS same_1") = table(false, "U", false, 'VariableNames', {'same_1', 'held_1', 'null_1'});
            err = [];
            try
                db.updateSubject("S-1", Sex="M", Expect=struct("sex", "F"));
            catch err
            end
            tc.assertNotEmpty(err);
            tc.verifyEqual(string(err.identifier), "CarasLabDB:rowChanged");
            tc.verifySubstring(err.message, 'sex holds "U"');
            tc.verifySubstring(err.message, "Nothing was written");
        end

        function whatCannotBeComparedIsRefusedBeforeAnythingIsSent(tc)
            [db, conn] = ExpectTests.recordingDb();
            tc.verifyError(@() db.updateSubject("S-1", Sex="M", Expect=struct("nope", 1)), ...
                "CarasLabDB:invalidValue");
            tc.verifyError(@() db.updateSession("s", Rig="a", ...
                Expect=struct("started_at", datetime(2026, 7, 2))), "CarasLabDB:unzonedTime");
            tc.verifyError(@() db.updateSession("s", Rig="a", Expect=struct("started_at", "2026-07-02")), ...
                "CarasLabDB:invalidValue");
            tc.verifyError(@() db.updateLitter("L-1", Notes="a", Expect=struct("n_pups", 4.5)), ...
                "CarasLabDB:invalidValue");
            tc.verifyError(@() db.updateScanDirectory(1, Notes="a", Expect=struct("window_start", "9:00")), ...
                "CarasLabDB:invalidWindow");
            two.notes = ["a", "b"];
            tc.verifyError(@() db.updateSubject("S-1", Sex="M", Expect=two), "CarasLabDB:scalarExpected");
            tc.verifyEmpty(conn.Log);
        end

        function anApprovedNumberExpectedAsNotThereOnlyInserts(tc)
            [db, conn] = ExpectTests.recordingDb();
            gerbil = "meriones_unguiculatus";
            tc.verifyError(@() db.setProtocolSpeciesLimit("R-1", gerbil, 5, ...
                Expect=struct("approved_n", missing)), "CarasLabDB:rowChanged");
            tc.verifySubstring(conn.Log(1), ...
                "ON CONFLICT (protocol_code, species_code) DO NOTHING RETURNING protocol_code");
            conn.clearLog();
            tc.verifyError(@() db.setProtocolSpeciesLimit("R-1", gerbil, 5, ...
                Expect=struct("approved_n", 4)), "CarasLabDB:rowChanged");
            tc.verifySubstring(conn.Log(1), "UPDATE lab.protocol_species_limit SET approved_n = 5 WHERE " + ...
                "protocol_code = 'R-1' AND species_code = 'meriones_unguiculatus' AND " + ...
                "approved_n IS NOT DISTINCT FROM 4 RETURNING");
        end

        function aPathPrefixHasARangeBesideStartsWith(tc)
            [db, conn] = ExpectTests.recordingDb();
            db.getArtifacts(PathPrefix="S-1/a_%/");
            tc.verifySubstring(conn.Log(1), "starts_with(relative_path, 'S-1/a_%/') AND " + ...
                "relative_path ~>=~ 'S-1/a_%/' AND relative_path ~<~ ('S-1/a_%/' || chr(127))");
        end
    end

    % =====================================================================
    % Against the database
    % =====================================================================
    methods (Test, TestTags = {'Database'})
        function eachUpdateWritesOnlyWhatWasExpected(tc)
            tc.requireDb();
            for c = tc.cases()
                label = c.table;
                c.update("first", struct(c.held, c.loaded));
                tc.verifyEqual(tc.stored(c, c.written), "first", label);

                loaded = c.loaded;
                if c.held == c.written
                    loaded = "first";
                end
                tc.somebodyElse(c, c.held, c.changed);
                before = [tc.stored(c, c.written), tc.history(c)];
                err = [];
                try
                    c.update("mine", struct(c.held, loaded));
                catch err
                end
                tc.assertNotEmpty(err, label);
                tc.verifyEqual(string(err.identifier), "CarasLabDB:rowChanged", label);
                tc.verifySubstring(string(err.message), c.held + " holds """ + tc.stored(c, c.held) + """", label);
                tc.verifyEqual([tc.stored(c, c.written), tc.history(c)], before, label + ": nothing written");

                % nullSql is the SQL of nullValue: what somebody else stores,
                % which is then expected with nullValue
                if c.nullable ~= ""
                    c.update("a", struct(c.nullable, missing));
                    tc.somebodyElse(c, c.nullable, c.nullSql);
                    tc.verifyError(@() c.update("b", struct(c.nullable, missing)), "CarasLabDB:rowChanged", label);
                    c.update("c", struct(c.nullable, c.nullValue));
                    tc.somebodyElse(c, c.nullable, "NULL");
                    tc.verifyError(@() c.update("d", struct(c.nullable, c.nullValue)), ...
                        "CarasLabDB:rowChanged", label);
                    tc.verifyEqual(tc.stored(c, c.written), "c", label);
                end

                tc.verifyError(@() c.update("x", struct("nope", 1)), "CarasLabDB:invalidValue", label);
                tc.verifyError(@() c.missing(struct(c.written, missing)), c.notFound, label);
            end
        end

        function whatTheGettersReturnCanBeExpected(tc)
            db = tc.requireDb();
            fx = tc.Fx;
            w = fx.makeWorld("expectread", 0);
            db.updateSubject(w.SubjectId, Notes="n", DateOfBirth=datetime(2026, 5, 1));
            S = db.getSubjects(SubjectId=w.SubjectId);
            db.updateSubject(w.SubjectId, Notes="read", Expect=struct("project_id", S.project_id(1), ...
                "sex", S.sex(1), "notes", S.notes(1), "date_of_birth", S.date_of_birth(1), ...
                "strain", S.strain(1)));
            tc.verifyEqual(string(fx.scalar("SELECT notes FROM lab.subject WHERE subject_id = " + ...
                LabScratchDb.quote(w.SubjectId))), "read");

            at = datetime(2026, 7, 2, 10, 0, 0, "TimeZone", "America/New_York");
            db.updateSession(w.SessionId, StartedAt=at);
            T = db.getSessions(SessionId=w.SessionId);
            t = T.started_at(1);
            t.TimeZone = "local";    % read back as this computer's local time
            db.updateSession(w.SessionId, Rig="a", Expect=struct("started_at", t, ...
                "storage_root_id", T.storage_root_id(1), "label", T.label(1)));
            tc.verifyError(@() db.updateSession(w.SessionId, Rig="b", ...
                Expect=struct("started_at", at + minutes(1))), "CarasLabDB:rowChanged");

            P = db.getProjects(ProjectId=w.ProjectId);
            db.updateProject(w.ProjectId, Notes="read", Expect=struct("is_active", P.is_active(1), ...
                "name", P.name(1), "started_on", P.started_on(1)));
        end

        function aTimeComparesToTheFraction(tc)
            db = tc.requireDb();
            w = tc.Fx.makeWorld("expecttime", 0);
            at = datetime(2026, 7, 2, 10, 0, 0.25, "TimeZone", "America/New_York");
            db.updateSession(w.SessionId, StartedAt=at);
            db.updateSession(w.SessionId, Rig="a", Expect=struct("started_at", at));
            tc.verifyError(@() db.updateSession(w.SessionId, Rig="b", ...
                Expect=struct("started_at", at + seconds(0.01))), "CarasLabDB:rowChanged");
        end

        function anApprovedNumberCanBeExpectedAsNotThere(tc)
            db = tc.requireDb();
            fx = tc.Fx;
            gerbil = "meriones_unguiculatus";
            code = db.addProtocol(Code="R-EXPECT-" + fx.next());
            tc.verifyError(@() db.setProtocolSpeciesLimit(code, gerbil, 10, ...
                Expect=struct("approved_n", 5)), "CarasLabDB:rowChanged");
            db.setProtocolSpeciesLimit(code, gerbil, 2000000001, Note="first", ...
                Expect=struct("approved_n", missing));
            tc.verifyError(@() db.setProtocolSpeciesLimit(code, gerbil, 20, ...
                Expect=struct("approved_n", missing)), "CarasLabDB:rowChanged");
            tc.verifyError(@() db.setProtocolSpeciesLimit(code, gerbil, 20, ...
                Expect=struct("approved_n", 2000000000)), "CarasLabDB:rowChanged");
            db.setProtocolSpeciesLimit(code, gerbil, 30, Clear="note", ...
                Expect=struct("approved_n", 2000000001, "note", "first"));
            tc.verifyEqual(string(fx.scalar("SELECT approved_n::text || '|' || (note IS NULL)::text " + ...
                "FROM lab.protocol_species_limit WHERE protocol_code = " + LabScratchDb.quote(code))), "30|true");
        end

        function aPathPrefixFindsWhatStartsWithIt(tc)
            db = tc.requireDb();
            fx = tc.Fx;
            w = fx.makeWorld("prefix", 0);
            base = "mt/" + w.Key + "/";
            paths = base + ["a%b.dat", "a_b.dat", "axb.dat", "a b.dat", "a~b.dat", "a~", "ab.dat", "ab.data"];
            for k = 1:numel(paths)
                db.addArtifact(ProducedByEventId=w.EventId, StorageRootId=fx.RootId, RelativePath=paths(k), ...
                    Checksum=fx.checksum(fx.next()), SubjectId=w.SubjectId, SessionId=w.SessionId);
            end
            prefixes = [base, base + ["a", "a%", "a_", "a ", "a~", "a~~", "a%%", "a" + char(127), "a" + char(233)], ...
                paths, extractBefore(paths, strlength(paths)), paths + "x", paths + "~"];
            for prefix = prefixes
                T = db.getArtifacts(StorageRootId=fx.RootId, PathPrefix=prefix);
                got = sort(LabScratchDb.column(T, "relative_path"));
                want = sort(reshape(paths(startsWith(paths, prefix)), [], 1));
                tc.verifyEqual(reshape(got, [], 1), reshape(want, [], 1), prefix);
            end
        end
    end

    methods (Access = private)
        function db = requireDb(tc)
            tc.assumeTrue(tc.Fx.Available, tc.Fx.Reason);
            db = tc.Fx.Db;
        end

        function somebodyElse(tc, c, column, literal)
            % the administrator's own connection: another session than the client's
            tc.Fx.Admin.runCommand("UPDATE lab." + c.table + " SET " + column + " = " + literal + ...
                " WHERE " + c.where);
        end

        function s = stored(tc, c, column)
            s = string(tc.Fx.scalar("SELECT coalesce(" + column + "::text, '(null)') AS v FROM lab." + ...
                c.table + " WHERE " + c.where));
        end

        function n = history(tc, c)
            n = string(tc.Fx.scalar("SELECT count(*)::text AS v FROM lab.row_history WHERE table_name = " + ...
                LabScratchDb.quote(c.table)));
        end

        function list = cases(tc)
            %CASES One row of its own for each update method (setProtocolSpeciesLimit has its own test).
            fx = tc.Fx;
            db = fx.Db;
            q = @LabScratchDb.quote;
            w = fx.makeWorld("expect", 0);
            key = w.Key;
            nobody = "00000000-0000-0000-0000-00000000dead";

            id = w.SubjectId;
            list = ExpectTests.row("subject", "subject_id = " + q(id), ...
                @(v, e) db.updateSubject(id, Notes=v, Expect=e), ...
                @(e) db.updateSubject("MT-nobody", Notes="x", Expect=e), "CarasLabDB:subjectNotFound", ...
                "notes", "sex", "U", "'F'", "strain", "wild-type", "'wild-type'");

            sid = w.SessionId;
            list(end+1) = ExpectTests.row("session", "session_id = " + q(sid), ...
                @(v, e) db.updateSession(sid, Notes=v, Expect=e), ...
                @(e) db.updateSession(nobody, Notes="x", Expect=e), "CarasLabDB:sessionNotFound", ...
                "notes", "label", "sess-" + key, q("other-" + key), "rig", "rig-B", "'rig-B'");

            pid = w.ProjectId;
            list(end+1) = ExpectTests.row("project", "project_id = " + q(pid), ...
                @(v, e) db.updateProject(pid, Notes=v, Expect=e), ...
                @(e) db.updateProject(nobody, Notes="x", Expect=e), "CarasLabDB:projectNotFound", ...
                "notes", "name", "mt project " + key, q("mt project b " + key), ...
                "description", "tonotopy", "'tonotopy'");

            person = db.addPerson(FullName="Expect " + key, Email=key + "@lab.test");
            db.addProjectMember(ProjectId=pid, PersonId=person);
            list(end+1) = ExpectTests.row("project_member", ...
                "project_id = " + q(pid) + " AND person_id = " + q(person), ...
                @(v, e) db.updateProjectMember(ProjectId=pid, PersonId=person, Role=v, Expect=e), ...
                @(e) db.updateProjectMember(ProjectId=pid, PersonId=nobody, Role="x", Expect=e), ...
                "CarasLabDB:projectMemberNotFound", "role", "role", missing, "'analyst'", "", "", "");

            aid = db.addProjectArtifact(ProjectId=pid, Title="log", Kind="url", Uri="https://example.org/a");
            list(end+1) = ExpectTests.row("project_artifact", "project_artifact_id = " + q(aid), ...
                @(v, e) db.updateProjectArtifact(aid, Title=v, Expect=e), ...
                @(e) db.updateProjectArtifact(nobody, Title="x", Expect=e), ...
                "CarasLabDB:projectArtifactNotFound", "title", "uri", "https://example.org/a", ...
                "'https://example.org/b'", "description", "surgery log", "'surgery log'");

            pair = db.addBreederPair(PairCode="P-" + key, ArrivedOn=datetime(2026, 7, 2));
            list(end+1) = ExpectTests.row("breeder_pair", "pair_code = " + q(pair), ...
                @(v, e) db.updateBreederPair(pair, Notes=v, Expect=e), ...
                @(e) db.updateBreederPair("P-nobody", Notes="x", Expect=e), ...
                "CarasLabDB:breederPairNotFound", "notes", "arrived_on", datetime(2026, 7, 2), ...
                "DATE '2026-07-03'", "retired_on", datetime(2026, 12, 1), "DATE '2026-12-01'");

            litter = db.addLitter(LitterId="L-" + key, NPups=4);
            list(end+1) = ExpectTests.row("litter", "litter_id = " + q(litter), ...
                @(v, e) db.updateLitter(litter, Notes=v, Expect=e), ...
                @(e) db.updateLitter("L-nobody", Notes="x", Expect=e), "CarasLabDB:litterNotFound", ...
                "notes", "n_pups", 4, "5", "born_on", datetime(2026, 7, 4), "DATE '2026-07-04'");

            code = db.addProtocol(Code="R-" + key, ExpiresOn=datetime(2029, 6, 1));
            list(end+1) = ExpectTests.row("protocol", "code = " + q(code), ...
                @(v, e) db.updateProtocol(code, Title=v, Expect=e), ...
                @(e) db.updateProtocol("R-nobody", Title="x", Expect=e), "CarasLabDB:protocolNotFound", ...
                "title", "expires_on", datetime(2029, 6, 1), "DATE '2030-06-01'", ...
                "description", "amended", "'amended'");

            adm = fx.Admin;      % a member may not write lab.scan_directory
            dirId = adm.addScanDirectory(StorageRootId=fx.RootId, RelativePath="expect/" + key, ...
                Layout="intan", TimeZone="America/New_York", ScanIntervalMin=60);
            list(end+1) = ExpectTests.row("scan_directory", "scan_directory_id = " + string(dirId), ...
                @(v, e) adm.updateScanDirectory(dirId, Notes=v, Expect=e), ...
                @(e) adm.updateScanDirectory(2000000000, Notes="x", Expect=e), ...
                "CarasLabDB:scanDirectoryNotFound", "notes", "scan_interval_min", 60, "1440", ...
                "rig", "rig-B", "'rig-B'");

            ns = db.addTagNamespace(Namespace="mt_ex" + fx.next(), Mutability="mutable", ...
                Cardinality="multi", AppliesTo=["subject", "event"]);
            list(end+1) = ExpectTests.row("tag_namespace", "namespace = " + q(ns), ...
                @(v, e) db.updateTagNamespace(ns, Description=v, Expect=e), ...
                @(e) db.updateTagNamespace("exnobody", Description="x", Expect=e), ...
                "CarasLabDB:tagNamespaceNotFound", "description", "cardinality", "multi", "'single'", ...
                "", "", "");

            name = db.defineVariable("expect depth " + fx.next(), Description="depth");
            list(end+1) = ExpectTests.row("variable", "name = " + q(name), ...
                @(v, e) db.updateVariableDefinition(name, Label=v, Expect=e), ...
                @(e) db.updateVariableDefinition("nobody", Label="x", Expect=e), ...
                "CarasLabDB:variableNotFound", "label", "description", "depth", "'below the pia'", ...
                "", "", "");
        end
    end

    methods (Static, Access = private)
        function [db, conn] = recordingDb()
            conn = RecordingConnection();
            db = CarasLabDB(Connection=conn, PersonId=ExpectTests.PersonId);
            conn.clearLog();
        end

        function c = row(table, where, update, missingUpdate, notFound, written, held, loaded, changed, ...
                nullable, nullValue, nullSql)
            %ROW One update method and one row to edit, as a scalar struct.
            c = struct();
            c.table = table;
            c.where = where;
            c.update = update;
            c.missing = missingUpdate;
            c.notFound = notFound;
            c.written = written;
            c.held = held;
            c.loaded = loaded;
            c.changed = changed;
            c.nullable = nullable;
            c.nullValue = nullValue;
            c.nullSql = nullSql;
        end
    end
end
