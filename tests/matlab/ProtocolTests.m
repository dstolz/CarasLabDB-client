classdef (SharedTestFixtures = {LabScratchDb}) ProtocolTests < matlab.unittest.TestCase
%PROTOCOLTESTS Tests of the CarasLabDB methods for the breeding colony and IACUC protocols.
%
%   results = runtests("tests/matlab/ProtocolTests.m")
%   results = runtests("tests/matlab", Tag="NoDatabase")  % no server needed
%
%   Covered: getBreederPairs, getLitters, getProtocols (with is_expired),
%   addBreederPair, updateBreederPair, addLitter, updateLitter, addProtocol,
%   updateProtocol, setProtocolSpeciesLimit, assignProtocol, withdrawProtocolAssignment, getProtocolAssignments
%   (CurrentOnly) and getProtocolUsage; a birth's LitterId= held to
%   lab.litter; the database's refusals (the protocol a subject is on
%   already, an earlier date, an assignment withdrawn twice) reaching the
%   caller with the database's message; the integrity check of a live
%   subject on an expired protocol; a subject rename carrying the protocol
%   log; the refusal of every colony write until cut-over (lab.colony_entry),
%   the next pups' ids, a withdrawn form entry; and the checks made in MATLAB
%   before any SQL is sent.
%
%   Like VARIABLETESTS, the tests tagged "Database" run against the scratch
%   database of the shared fixture LABSCRATCHDB (opt-in; see "help
%   LabScratchDb") and are reported as Incomplete without it; the
%   "NoDatabase" ones check input validation and the SQL sent, against
%   RECORDINGCONNECTION. The pairs, litters and protocols are written in SQL
%   by the member login (lab_rw may insert them); every code is made unique
%   with the fixture's counter.
%
%   See also VARIABLETESTS, SCANDIRECTORYTESTS, LABSCRATCHDB, RECORDINGCONNECTION.

    properties
        Fx      % the LabScratchDb shared fixture
    end

    properties (Constant)
        Me = "'00000000-0000-0000-0000-000000000001'::uuid"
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
        function invalidInputSendsNoSql(tc)
            % A blank reason, attributes that are not a JSON object, a
            % missing subject or protocol and an id that is not a whole
            % number fail before any statement is sent.
            [db, conn] = ProtocolTests.recordingDb();
            tc.verifyError(@() db.withdrawProtocolAssignment(5, "   "), "CarasLabDB:reasonRequired");
            tc.verifyError(@() db.withdrawProtocolAssignment(5, string(missing)), ...
                "CarasLabDB:reasonRequired");
            tc.verifyError(@() db.assignProtocol("S-1", "R-1", Attributes="{}"), "CarasLabDB:invalidValue");
            tc.verifyError(@() db.assignProtocol("S-1", "R-1", Attributes=[1 2]), "CarasLabDB:invalidValue");
            tc.verifyError(@() db.assignProtocol(string(missing), "R-1"), "CarasLabDB:invalidValue");
            tc.verifyError(@() db.assignProtocol("S-1", string(missing)), "CarasLabDB:invalidValue");
            tc.verifyError(@() db.withdrawProtocolAssignment(1.5, "x"), ?MException);
            tc.verifyEmpty(conn.Log, "SQL was sent: " + strjoin(conn.Log, newline));
        end

        function statementsAreSentAsDocumented(tc)
            % The SQL of each method. The fake connection returns no rows,
            % so a write ends in an error after its statement was recorded.
            [db, conn] = ProtocolTests.recordingDb();
            me = ProtocolTests.Me;
            want = {
                @() db.assignProtocol("S-1", "R-JUN-22-31")
                "SELECT lab.fn_assign_protocol('S-1', 'R-JUN-22-31', NULL, NULL, NULL, " + me + ...
                    ") AS assignment_id;"
                @() db.assignProtocol("S-1", "R-JUN-22-31", AssignedOn=datetime(2026, 3, 2), ...
                        Note="it's", Attributes=struct("import", struct("row", 7)))
                "SELECT lab.fn_assign_protocol('S-1', 'R-JUN-22-31', '2026-03-02'::date, 'it''s', " + ...
                    "'{""import"":{""row"":7}}'::jsonb, " + me + ") AS assignment_id;"
                @() db.assignProtocol("S-1", "R-1", Attributes=CarasLabDB.jsonText('{"a": 1.50}'), ...
                        AssignedBy="00000000-0000-0000-0000-0000000000b2")
                "'{""a"": 1.50}'::jsonb, '00000000-0000-0000-0000-0000000000b2'::uuid) AS assignment_id;"
                @() db.withdrawProtocolAssignment(42, "wrong animal")
                "SELECT lab.fn_withdraw_protocol_assignment(42::bigint, 'wrong animal', " + me + ...
                    ") AS withdrawal_id;"
                @() db.getProtocolAssignments()
                "SELECT * FROM lab.protocol_assignment_current ORDER BY subject_id, assignment_id"
                @() db.getProtocolAssignments(SubjectId="S-1", ProtocolCode="R-1", CurrentOnly=false)
                "SELECT * FROM lab.protocol_assignment_history WHERE subject_id = 'S-1' AND " + ...
                    "protocol_code = 'R-1' ORDER BY subject_id, assignment_id"
                @() db.getProtocolUsage(ProtocolCode="R-1")
                "SELECT * FROM lab.protocol_usage WHERE protocol_code = 'R-1' ORDER BY protocol_code, " + ...
                    "species_code"
                @() db.getProtocols(Code="R-1")
                "SELECT p.*, lab.fn_protocol_expired(p.expires_on) AS is_expired FROM lab.protocol p " + ...
                    "WHERE code = 'R-1' ORDER BY p.code"
                @() db.getBreederPairs(PairCode="A", SubjectId="BF-1")
                "SELECT * FROM lab.breeder_pair WHERE (dam_subject_id = 'BF-1' OR sire_subject_id = " + ...
                    "'BF-1') AND pair_code = 'A' ORDER BY pair_code"
                @() db.getLitters(PairCode="A")
                "SELECT * FROM lab.litter WHERE pair_code = 'A' ORDER BY pair_code, litter_number, litter_id"};
            for i = 1:2:numel(want)
                conn.clearLog();
                try
                    want{i}();
                catch
                    % only the statement matters here
                end
                tc.assertNotEmpty(conn.Log, func2str(want{i}));
                tc.verifySubstring(conn.Log(1), want{i + 1}, func2str(want{i}));
            end
        end

        function colonyWritesSendTheirStatements(tc)
            % The SQL of the writes of pairs, litters, protocols and approved
            % numbers: the columns given, the dates as yyyy-MM-dd, Clear= as
            % NULL, and the approved number set on the pair that has one.
            [db, conn] = ProtocolTests.recordingDb();
            want = {
                @() db.addBreederPair(PairCode="GG", DamSubjectId="BF-1", ArrivedOn=datetime(2026, 9, 1))
                ["INSERT INTO lab.breeder_pair (pair_code, dam_subject_id, arrived_on, created_by) " + ...
                    "VALUES ('GG', 'BF-1', '2026-09-01', ", " RETURNING pair_code;"]
                @() db.updateBreederPair("GG", RetiredOn=datetime(2026, 12, 1), Clear="notes")
                "UPDATE lab.breeder_pair SET retired_on = '2026-12-01', notes = NULL WHERE " + ...
                    "pair_code = 'GG' RETURNING pair_code;"
                @() db.addLitter(LitterId="L-1", PairCode="GG", LitterNumber=2, NPups=6)
                "INSERT INTO lab.litter (litter_id, pair_code, litter_number, n_pups, created_by) " + ...
                    "VALUES ('L-1', 'GG', 2, 6, "
                @() db.updateLitter("L-1", NPups=5, Clear=["claimed_by", "scheduled_wean_on"])
                "UPDATE lab.litter SET n_pups = 5, claimed_by = NULL, scheduled_wean_on = NULL " + ...
                    "WHERE litter_id = 'L-1' RETURNING litter_id;"
                @() db.addProtocol(Code="R-1", Title="t", ExpiresOn=datetime(2028, 6, 1))
                "INSERT INTO lab.protocol (code, title, expires_on, created_by) VALUES ('R-1', 't', " + ...
                    "'2028-06-01', "
                @() db.updateProtocol("R-1", ExpiresOn=datetime(2029, 6, 1))
                "UPDATE lab.protocol SET expires_on = '2029-06-01' WHERE code = 'R-1' RETURNING code;"
                @() db.setProtocolSpeciesLimit("R-1", "meriones_unguiculatus", 120)
                ["INSERT INTO lab.protocol_species_limit (protocol_code, species_code, approved_n, " + ...
                    "created_by) VALUES ('R-1', 'meriones_unguiculatus', 120, ", ...
                    " ON CONFLICT (protocol_code, species_code) DO UPDATE SET " + ...
                    "approved_n = EXCLUDED.approved_n;"]
                @() db.setProtocolSpeciesLimit("R-1", "meriones_unguiculatus", 0, Clear="note")
                "DO UPDATE SET approved_n = EXCLUDED.approved_n, note = EXCLUDED.note;"};
            for i = 1:2:numel(want)
                conn.clearLog();
                try
                    want{i}();
                catch
                    % only the statement matters here
                end
                tc.assertNotEmpty(conn.Log, func2str(want{i}));
                for part = reshape(want{i + 1}, 1, [])
                    tc.verifySubstring(conn.Log(end), part, func2str(want{i}));
                end
            end
            % The pups of a litter: the ids, or a table; a weight keeps its digits.
            conn.clearLog();
            T = table(["SUBJ-ID-0501"; "SUBJ-ID-0502"], ["F"; missing], [2.9; 2/3], ...
                VariableNames=["subject_id", "sex", "birth_weight_g"]);
            try
                db.addLitterPups("L-1", T, ProjectId="p", SpeciesCode="meriones_unguiculatus");
            catch
                % only the statement matters here
            end
            tc.verifySubstring(conn.Log(end), "lab.fn_add_litter_pups('L-1', ");
            tc.verifySubstring(conn.Log(end), "[{""subject_id"":""SUBJ-ID-0501"",""sex"":""F"",""birth_weight_g"":2.9}," + ...
                "{""subject_id"":""SUBJ-ID-0502"",""birth_weight_g"":0.6666666666666666}]");
            tc.verifySubstring(conn.Log(end), "'p'::uuid, 'meriones_unguiculatus', ");
            % With the litter, in one statement: a refused pup's reason reaches the caller.
            conn.clearLog();
            try
                db.addLitter(LitterId="L-1", Pups="SUBJ-ID-0501", ProjectId="p");
            catch
                % only the statement matters here
            end
            sent = conn.Log(contains(conn.Log, "litter"));
            tc.assertSize(sent, [1 1]);
            tc.verifySubstring(sent, "WITH new_litter AS (INSERT INTO lab.litter");
            tc.verifySubstring(sent, "RETURNING litter_id) SELECT l.litter_id FROM new_litter l " + ...
                "CROSS JOIN LATERAL lab.fn_add_litter_pups(l.litter_id, ");
            % Refused before anything is sent.
            conn.clearLog();
            tc.verifyError(@() db.updateBreederPair("GG", Notes="x", Clear="notes"), ...
                "CarasLabDB:clearAndSet");
            tc.verifyError(@() db.updateLitter("L-1", Clear="litter_id"), "CarasLabDB:invalidValue");
            tc.verifyError(@() db.updateProtocol("R-1", Clear="code"), "CarasLabDB:invalidValue");
            tc.verifyError(@() db.setProtocolSpeciesLimit("R-1", "sp", -1), ?MException);
            tc.verifyError(@() db.addLitter(LitterId="L-2", NPups=1.5), ?MException);
            tc.verifyError(@() db.addLitter(LitterId="L-2", ProjectId="x"), "CarasLabDB:invalidValue");
            pid = string(java.util.UUID.randomUUID());
            for pups = {strings(0, 1), "", 5, ["SUBJ-ID-0501" ""], ...
                    table("SUBJ-ID-0501", "f", VariableNames=["subject_id", "sex"]), ...
                    table("SUBJ-ID-0501", 0, VariableNames=["subject_id", "birth_weight_g"]), ...
                    table("SUBJ-ID-0501", "x", VariableNames=["subject_id", "strain"]), ...
                    table("F", VariableNames="sex")}
                tc.verifyError(@() db.addLitterPups("L-2", pups{1}, ProjectId=pid), ...
                    "CarasLabDB:invalidValue");
            end
            tc.verifyError(@() db.addLitterPups("L-2", "SUBJ-ID-0501"), "CarasLabDB:invalidValue");
            tc.verifyEmpty(conn.Log, "SQL was sent: " + strjoin(conn.Log, newline));
        end

        function fetchedWritesAreInTransactionsAndReadsAreBare(tc)
            % As VariableTests checks for the other methods: a fetched write
            % runs inside a transaction, and a read has no trailing semicolon.
            [db, conn] = ProtocolTests.recordingDb();
            calls = {
                @() db.assignProtocol("S-1", "R-1")
                @() db.withdrawProtocolAssignment(42, "wrong animal")
                @() db.getProtocolAssignments(CurrentOnly=false)
                @() db.addLitterPups("L-1", "SUBJ-ID-0501", ProjectId="p")
                @() db.getProtocolUsage()
                @() db.getProtocols()
                @() db.getBreederPairs(SubjectId="BF-1")
                @() db.getLitters()};
            for i = 1:numel(calls)
                conn.clearLog();
                try
                    calls{i}();
                catch
                    % only what was sent matters here
                end
                tc.assertNotEmpty(conn.Log, func2str(calls{i}));
                for k = find(conn.LogVia == "fetch")'
                    sql = conn.Log(k);
                    if contains(sql, ["fn_assign_protocol(", "fn_withdraw_protocol_assignment(", ...
                            "fn_add_litter_pups("])
                        tc.verifyTrue(conn.LogInTransaction(k), ...
                            "a write fetched outside a transaction: " + sql);
                    else
                        tc.verifyFalse(endsWith(strtrim(sql), ";"), ...
                            "a read sent with a trailing semicolon: " + sql);
                    end
                end
            end
            tc.verifyEqual(string(conn.AutoCommit), "on");
        end

        function callerTextStaysInsideLiterals(tc)
            % No identifier is built from caller text.
            [db, conn] = ProtocolTests.recordingDb();
            bad = "x'); DROP TABLE lab.protocol_assignment; --";
            calls = {
                @() db.assignProtocol(bad, bad, Note=bad)
                @() db.withdrawProtocolAssignment(42, bad)
                @() db.getProtocolAssignments(SubjectId=bad, ProtocolCode=bad)
                @() db.getProtocolUsage(ProtocolCode=bad, SpeciesCode=bad)
                @() db.getProtocols(Code=bad)
                @() db.getBreederPairs(PairCode=bad, SubjectId=bad)
                @() db.getLitters(LitterId=bad, PairCode=bad)
                @() db.addBreederPair(PairCode=bad, DamSubjectId=bad, Notes=bad)
                @() db.updateBreederPair(bad, Notes=bad)
                @() db.addLitter(LitterId=bad, PairCode=bad)
                @() db.addLitterPups(bad, bad, ProjectId=bad, SpeciesCode=bad)
                @() db.updateLitter(bad, Notes=bad)
                @() db.addProtocol(Code=bad, Title=bad)
                @() db.updateProtocol(bad, Description=bad)
                @() db.setProtocolSpeciesLimit(bad, bad, 1, Note=bad)};
            for i = 1:numel(calls)
                try
                    calls{i}();
                catch
                    % The fake connection returns empty results; only the SQL matters.
                end
            end
            tc.assertSize(conn.Log, [numel(calls) 1]);
            tc.verifyTrue(all(contains(conn.Log, "DROP TABLE lab.protocol_assignment")), ...
                "the hostile text was sent");
            for sql = conn.Log'
                outside = regexprep(sql, "E?'(?:[^']|'')*'", "''");
                tc.verifyFalse(contains(outside, "DROP", IgnoreCase=true), sql);
            end
        end

        function defaultsPassValidationOnEveryRelease(tc)
            % No default value fails argument validation (R2024b validates
            % defaults eagerly).
            [db, ~] = ProtocolTests.recordingDb();
            calls = {
                @() db.getBreederPairs()
                @() db.getLitters()
                @() db.getProtocols()
                @() db.assignProtocol("S-1", "R-1")
                @() db.withdrawProtocolAssignment(42, "x")
                @() db.getProtocolAssignments()
                @() db.getProtocolUsage()
                @() db.addBreederPair(PairCode="A")
                @() db.updateBreederPair("A", Notes="x")
                @() db.addLitter(LitterId="L-1")
                @() db.updateLitter("L-1", Notes="x")
                @() db.addProtocol(Code="R-1")
                @() db.updateProtocol("R-1", Title="x")
                @() db.setProtocolSpeciesLimit("R-1", "sp", 1)};
            for i = 1:numel(calls)
                try
                    calls{i}();
                catch ME
                    isValidation = startsWith(string(ME.identifier), ...
                        ["MATLAB:validators:", "MATLAB:validation:"]) ...
                        || contains(ME.message, "default value");
                    tc.verifyFalse(isValidation, func2str(calls{i}) + ": " + ME.message);
                end
            end
        end
    end

    % =====================================================================
    % Against the scratch database
    % =====================================================================
    methods (Test, TestTags = {'Database'})
        function colonyRecordsAreRead(tc)
            % A pair, its litter and a protocol, written by a member in SQL,
            % read back by the getters; a birth names a litter that exists.
            fx = tc.requireDb();
            db = fx.Db;
            w = fx.makeWorld("colony", 0);
            q = @LabScratchDb.quote;
            dam = "BF-" + w.Key;
            sire = "BM-" + w.Key;
            pair = "P-" + w.Key;
            litter = "L-" + w.Key;
            code = "R-" + w.Key;
            db.addSubject(SubjectId=dam, ProjectId=w.ProjectId, SpeciesCode="meriones_unguiculatus", Sex="F");
            db.addSubject(SubjectId=sire, ProjectId=w.ProjectId, SpeciesCode="meriones_unguiculatus", Sex="M");
            db.runCommand("INSERT INTO lab.breeder_pair (pair_code, dam_subject_id, sire_subject_id) " + ...
                "VALUES (" + q(pair) + ", " + q(dam) + ", " + q(sire) + ")");
            db.runCommand("INSERT INTO lab.litter (litter_id, pair_code, litter_number, born_on, n_pups) " + ...
                "VALUES (" + q(litter) + ", " + q(pair) + ", 1, DATE '2025-05-01', 3)");
            db.runCommand("INSERT INTO lab.protocol (code, title, approved_on, expires_on) VALUES (" + ...
                q(code) + ", 'Test protocol', DATE '2019-06-26', DATE '2022-06-25')");

            tc.verifyEqual(LabScratchDb.column(db.getBreederPairs(SubjectId=sire), "pair_code"), pair);
            tc.verifyEqual(LabScratchDb.column(db.getBreederPairs(PairCode=pair), "dam_subject_id"), dam);
            L = db.getLitters(PairCode=pair);
            tc.verifyEqual(LabScratchDb.column(L, "litter_id"), litter);
            tc.verifyEqual(double(L.n_pups(1)), 3);
            tc.verifyEqual(string(fx.scalar("SELECT born_on::text AS v FROM lab.litter WHERE litter_id = " + ...
                q(litter))), "2025-05-01");
            P = db.getProtocols(Code=code);
            tc.assertEqual(height(P), 1);
            tc.verifyTrue(logical(P.is_expired(1)), "expired in 2022");

            t = datetime(2025, 5, 1, 12, 0, 0, "TimeZone", "America/New_York");
            eid = db.addBirthEvent(OccurredAt=t, SubjectId=w.SubjectId, LitterId=litter, ...
                DamSubjectId=dam, SireSubjectId=sire);
            tc.verifyEqual(LabScratchDb.column(db.getEventDetail(EventId=eid), "litter_id"), litter);
            err = tc.errorOf(@() db.addBirthEvent(OccurredAt=t, SubjectId=w.SubjectId, ...
                LitterId="NO-" + w.Key));
            tc.verifySubstring(string(err.message), "birth_event_litter_id_fkey");
            tc.verifyEqual(string(db.Connection.AutoCommit), "on");
        end

        function colonyRecordsAreWritten(tc)
            % A pair, its litter, a protocol and its approved number written
            % and changed through the class, read back as the database
            % stores them; what matches nothing is an error, not a success.
            fx = tc.requireDb();
            db = fx.Db;
            w = fx.makeWorld("colonyw", 0);
            q = @LabScratchDb.quote;
            dam = "BF-" + w.Key;
            sire = "BM-" + w.Key;
            pair = "PW-" + w.Key;
            litter = "LW-" + w.Key;
            code = "RW-" + w.Key;
            db.addSubject(SubjectId=dam, ProjectId=w.ProjectId, SpeciesCode="meriones_unguiculatus", Sex="F");
            db.addSubject(SubjectId=sire, ProjectId=w.ProjectId, SpeciesCode="meriones_unguiculatus", Sex="M");

            tc.verifyEqual(db.addBreederPair(PairCode=pair, DamSubjectId=dam, SireSubjectId=sire, ...
                ArrivedOn=datetime(2025, 1, 10), Notes="vendor"), pair);
            db.updateBreederPair(pair, RetiredOn=datetime(2026, 3, 1), Clear="notes");
            tc.verifyEqual(string(fx.scalar("SELECT arrived_on || '|' || retired_on || '|' || " + ...
                "coalesce(notes, '-') AS v FROM lab.breeder_pair WHERE pair_code = " + q(pair))), ...
                "2025-01-10|2026-03-01|-");
            err = tc.errorOf(@() db.updateBreederPair("NO-" + w.Key, Notes="x"));
            tc.verifyEqual(string(err.identifier), "CarasLabDB:breederPairNotFound");

            tc.verifyEqual(db.addLitter(LitterId=litter, PairCode=pair, LitterNumber=1, ...
                BornOn=datetime(2025, 5, 1), NPups=6), litter);
            db.updateLitter(litter, NPups=5, Notes="one lost");
            tc.verifyEqual(string(fx.scalar("SELECT n_pups || '|' || notes AS v FROM lab.litter " + ...
                "WHERE litter_id = " + q(litter))), "5|one lost");
            err = tc.errorOf(@() db.updateLitter("NO-" + w.Key, NPups=1));
            tc.verifyEqual(string(err.identifier), "CarasLabDB:litterNotFound");

            % A litter with its pups, and one more pup later; a refused pup
            % takes the litter with it.
            second = "LX-" + w.Key;
            ids = "SUBJ-ID-" + w.Key + ["-1"; "-2"; "-3"];
            add = @(pups) db.addLitter(LitterId=second, PairCode=pair, LitterNumber=2, ...
                BornOn=datetime(2026, 1, 15), NPups=6, Pups=pups, ProjectId=w.ProjectId);
            err = tc.errorOf(@() add([ids(1); dam]));
            tc.verifySubstring(string(err.message), "in the database already: " + dam);
            tc.verifyEqual(double(fx.scalar("SELECT (SELECT count(*) FROM lab.litter WHERE litter_id = " + ...
                q(second) + ") + (SELECT count(*) FROM lab.subject WHERE subject_id = " + q(ids(1)) + ") AS v")), 0);
            tc.verifyEqual(add(table(ids(1:2), ["F"; "M"], [2.9; NaN], ...
                VariableNames=["subject_id", "sex", "birth_weight_g"])), second);
            eid = db.addLitterPups(second, ids(3), ProjectId=w.ProjectId);
            tc.verifySize(eid, [1 1]);
            tc.verifyEqual(string(fx.scalar("SELECT string_agg(concat_ws('|', s.sex, s.date_of_birth, " + ...
                "s.species_code, b.dam_subject_id = " + q(dam) + ", b.sire_subject_id = " + q(sire) + ...
                ", coalesce(b.birth_weight_g::text, '-'), e.occurred_at = '2026-01-15 17:00Z'), ';' " + ...
                "ORDER BY s.subject_id) AS v FROM lab.birth_event b JOIN lab.event e USING (event_id) " + ...
                "JOIN lab.subject s USING (subject_id) WHERE b.litter_id = " + q(second))), ...
                "F|2026-01-15|meriones_unguiculatus|t|t|2.9|t;" + ...
                "M|2026-01-15|meriones_unguiculatus|t|t|-|t;" + ...
                "U|2026-01-15|meriones_unguiculatus|t|t|-|t");

            tc.verifyEqual(db.addProtocol(Code=code, Title="Test", ExpiresOn=datetime(2022, 6, 25)), code);
            P = db.getProtocols(Code=code);
            tc.verifyTrue(logical(P.is_expired(1)), "expired in 2022");
            db.updateProtocol(code, ExpiresOn=datetime(2099, 6, 25));
            P = db.getProtocols(Code=code);
            tc.verifyFalse(logical(P.is_expired(1)), "renewed to 2099");
            err = tc.errorOf(@() db.updateProtocol("NO-" + w.Key, Title="x"));
            tc.verifyEqual(string(err.identifier), "CarasLabDB:protocolNotFound");

            db.setProtocolSpeciesLimit(code, "meriones_unguiculatus", 10, Note="letter");
            db.setProtocolSpeciesLimit(code, "meriones_unguiculatus", 12);
            tc.verifyEqual(string(fx.scalar("SELECT approved_n || '|' || note AS v FROM " + ...
                "lab.protocol_species_limit WHERE protocol_code = " + q(code))), "12|letter");
            tc.verifyEqual(string(db.Connection.AutoCommit), "on");
        end

        function colonyWritesAreRefusedUntilCutOver(tc)
            % lab.colony_entry says 'master_log' (the administrator's to set): a member's write of a
            % colony record is CarasLabDB:colonyInMasterLog whichever way it is sent, nothing is
            % written, and everything else goes on
            fx = tc.requireDb();
            db = fx.Db;
            w = fx.makeWorld("cutover", 0);
            q = @LabScratchDb.quote;
            t = datetime(2026, 7, 2, 10, 0, 0, "TimeZone", "America/New_York");
            litter = "LC-" + w.Key;
            code = "RC-" + w.Key;
            new = "SUBJ-ID-" + w.Key;
            db.addLitter(LitterId=litter, BornOn=datetime(2026, 1, 15));
            db.addProtocol(Code=code);
            birth = db.addBirthEvent(OccurredAt=t, SubjectId=w.SubjectId);
            db.setVariable("subject", w.SubjectId, "marking", "L1");
            tc.verifyEqual(db.getColonyEntry(), "database");
            fx.Admin.runCommand("UPDATE lab.colony_entry SET entered_in = 'master_log'");
            tc.addTeardown(@() fx.Admin.runCommand("UPDATE lab.colony_entry SET entered_in = 'database'"));
            tc.verifyEqual(db.getColonyEntry(), "master_log");
            calls = {
                @() db.addSubject(SubjectId=new, ProjectId=w.ProjectId)
                @() db.updateSubject(w.SubjectId, Sex="F")
                @() db.addBreederPair(PairCode="PC-" + w.Key)
                @() db.addLitter(LitterId=litter + "-2")
                @() db.updateLitter(litter, NPups=3)
                @() db.addLitterPups(litter, new, ProjectId=w.ProjectId, SpeciesCode="meriones_unguiculatus")
                @() db.addProtocol(Code=code + "-2")
                @() db.assignProtocol(w.SubjectId, code)
                @() db.addEndpointEvent(OccurredAt=t, SubjectId=w.SubjectId)
                @() db.supersedeEvent(birth, Notes="x")
                @() db.retractEvent(birth, "wrong")
                @() db.setVariable("subject", w.SubjectId, "marking", "R1")
                @() db.unsetVariable("subject", w.SubjectId, "marking")
                };
            for k = 1:numel(calls)
                err = tc.errorOf(calls{k});
                tc.verifyEqual(string(err.identifier), "CarasLabDB:colonyInMasterLog", ...
                    func2str(calls{k}) + ": " + string(err.message));
                tc.verifySubstring(string(err.message), ...
                    "colony records are entered in the master log until cut-over: ");
                tc.verifySubstring(string(err.message), "Enter it in the master log", "the hint");
                tc.verifyEqual(string(db.Connection.AutoCommit), "on");
            end
            tc.verifyEqual(double(fx.scalar("SELECT count(*) AS n FROM lab.subject WHERE subject_id = " + q(new))), 0);
            db.addHusbandryEvent(OccurredAt=t, SubjectId=w.SubjectId, Measure="weight", WeightG=70);
            db.setVariable("subject", w.SubjectId, "baseline weight", 72, Units="g");
            err = tc.errorOf(@() db.addSession(SubjectId=w.SubjectId, Label="again", ...
                StorageRootId=fx.RootId, RelativePath="mt/" + w.Key));
            tc.verifyFalse(startsWith(string(err.identifier), "CarasLabDB:"), "another refusal is as it was");
            tc.verifySubstring(string(err.message), "duplicate key");
        end

        function theNextPupIdsAreTheDatabases(tc)
            fx = tc.requireDb();
            db = fx.Db;
            w = fx.makeWorld("nextpup", 0);
            first = db.nextPupIds(3);
            tc.assertSize(first, [3 1]);
            tc.verifyTrue(all(~cellfun(@isempty, regexp(cellstr(first), '^SUBJ-ID-[0-9]{4,}$', 'once'))));
            db.addSubject(SubjectId=first(2), ProjectId=w.ProjectId);
            tc.verifyEqual(db.nextPupIds(1), first(3), "after the highest: the gap before it is not filled");
        end

        function aWithdrawnFormEntryIsNotCorrected(tc)
            % a form's entry (an observation event) that was retracted does not come back by a correction
            fx = tc.requireDb();
            db = fx.Db;
            w = fx.makeWorld("withdrawnentry", 0);
            q = @LabScratchDb.quote;
            form = "mt form " + fx.next();
            db.runQuery("SELECT * FROM lab.fn_publish_form(" + q(form) + ", " + ...
                q("{""format"": 1, ""sections"": [{""fields"": [{""widget"": ""text"", ""variable"": """ + form + """}]}]}") + "::jsonb)");
            sf = string(fx.scalar("SELECT lab.fn_add_subject_form(" + q(w.SubjectId) + ", " + q(form) + ")::text AS v"));
            entry = labclient.Bundles.newId();
            db.runQuery("SELECT lab.fn_record_observation(" + q(entry) + "::uuid, " + q(sf) + ...
                "::uuid, '2026-07-02 10:00:00-04'::timestamptz, 's1', " + q("{""" + form + """: ""calm""}") + "::jsonb) AS v");
            db.retractEvent(entry, "entered twice");
            err = tc.errorOf(@() db.supersedeEvent(entry, Notes="after all"));
            tc.verifyEqual(string(err.identifier), "CarasLabDB:entryWithdrawn", string(err.message));
            tc.verifySubstring(string(err.message), "entry " + entry + " has been withdrawn, so ");
        end

        function assignmentsAreALogWithWithdrawals(tc)
            % Assigned, moved, refused, withdrawn; the usage per species and
            % the integrity report follow.
            fx = tc.requireDb();
            db = fx.Db;
            w = fx.makeWorld("protocol", 0);
            q = @LabScratchDb.quote;
            old = "R-OLD-" + w.Key;
            new = "R-NEW-" + w.Key;
            db.runCommand("INSERT INTO lab.protocol (code, expires_on) VALUES (" + q(old) + ", " + ...
                "DATE '2022-06-25'), (" + q(new) + ", DATE '2099-06-25')");
            db.runCommand("INSERT INTO lab.protocol_species_limit (protocol_code, species_code, " + ...
                "approved_n, note) VALUES (" + q(new) + ", 'meriones_unguiculatus', 1, 'letter')");

            % The Master Log gives no date: none is stored, and the source is.
            first = db.assignProtocol(w.SubjectId, old, ...
                Attributes=struct("import", struct("source_value", old)));
            second = db.assignProtocol(w.SubjectId, new, AssignedOn=datetime(2025, 7, 1), Note="moved");
            tc.verifyClass(first, "double");
            tc.verifyGreaterThan(second, first);
            tc.verifyEqual(string(fx.scalar("SELECT coalesce(assigned_on::text, 'not recorded') || '|' " + ...
                "|| (attributes -> 'import' ->> 'source_value') AS v FROM lab.protocol_assignment " + ...
                "WHERE assignment_id = " + string(first))), "not recorded|" + old);
            tc.verifyEqual(string(fx.scalar("SELECT assigned_on::text || '|' || assigned_login || '|' " + ...
                "|| assigned_by AS v FROM lab.protocol_assignment WHERE assignment_id = " + ...
                string(second))), "2025-07-01|" + LabScratchDb.RwRole + "|" + fx.PersonId);

            T = db.getProtocolAssignments(SubjectId=w.SubjectId);
            tc.assertEqual(height(T), 1);
            tc.verifyEqual(double(T.assignment_id(1)), second);
            tc.verifyEqual(LabScratchDb.column(T, "protocol_code"), new);
            tc.verifyEqual(LabScratchDb.column(db.getProtocolAssignments(ProtocolCode=new), ...
                "subject_id"), w.SubjectId);
            H = db.getProtocolAssignments(SubjectId=w.SubjectId, CurrentOnly=false);
            tc.verifyEqual(double(H.assignment_id), [first; second]);
            tc.verifyEqual(logical(H.is_current), [false; true]);

            % What the database refuses reaches the caller with its message.
            err = tc.errorOf(@() db.assignProtocol(w.SubjectId, new));
            tc.verifySubstring(string(err.message), "is already on protocol");
            err = tc.errorOf(@() db.assignProtocol(w.SubjectId, old, AssignedOn=datetime(2025, 6, 30)));
            tc.verifySubstring(string(err.message), "which is earlier");
            err = tc.errorOf(@() db.assignProtocol(w.SubjectId, lower(new)));
            tc.verifySubstring(string(err.message), "is not registered");

            % Withdrawn: it stays, marked; the one before is current again.
            wid = db.withdrawProtocolAssignment(second, "entered for the wrong animal");
            tc.verifyEqual(double(db.getProtocolAssignments(SubjectId=w.SubjectId).assignment_id), first);
            H = db.getProtocolAssignments(SubjectId=w.SubjectId, CurrentOnly=false);
            tc.verifyEqual(logical(H.is_withdrawn), [false; true]);
            tc.verifyEqual(double(H.withdrawal_id(2)), wid);
            tc.verifyEqual(string(fx.scalar("SELECT reason || '|' || withdrawn_login AS v FROM " + ...
                "lab.protocol_assignment_withdrawal WHERE withdrawal_id = " + string(wid))), ...
                "entered for the wrong animal|" + LabScratchDb.RwRole);
            err = tc.errorOf(@() db.withdrawProtocolAssignment(second, "again"));
            tc.verifySubstring(string(err.message), "already withdrawn");

            U = db.getProtocolUsage(ProtocolCode=new);
            tc.assertEqual(height(U), 1);
            tc.verifyEqual([double(U.approved_n(1)), double(U.n_ever_assigned(1)), ...
                double(U.n_current_alive(1)), double(U.n_remaining(1))], [1 0 0 1], ...
                "the withdrawn assignment is not counted");
            U = db.getProtocolUsage(ProtocolCode=old);
            tc.verifyEqual([double(U.n_ever_assigned(1)), double(U.n_current_alive(1))], [1 1]);

            % Alive, on a protocol that has expired.
            R = fx.integrity(w.SubjectId, "subject_protocol_expired");
            tc.assertEqual(height(R), 1);
            tc.verifyEqual(LabScratchDb.column(R, "severity"), "error");
            tc.verifyEqual(string(db.Connection.AutoCommit), "on");
        end

        function aRenameCarriesTheProtocolLog(tc)
            % lab.fn_rename_subject (the administrator's) moves the subject's
            % assignments and withdrawals with it: the log is append-only,
            % and the rename is the one change it admits.
            fx = tc.requireDb();
            db = fx.Db;
            w = fx.makeWorld("protocol-rename", 0);
            q = @LabScratchDb.quote;
            code = "R-REN-" + w.Key;
            db.runCommand("INSERT INTO lab.protocol (code) VALUES (" + q(code) + ")");
            id = db.assignProtocol(w.SubjectId, code);
            db.withdrawProtocolAssignment(id, "entered twice");
            id2 = db.assignProtocol(w.SubjectId, code);
            old = w.SubjectId;
            new = old + "-renamed";
            fx.Admin.runQuery("SELECT 1 AS ok FROM lab.fn_rename_subject(" + q(old) + ", " + q(new) + ")");
            H = db.getProtocolAssignments(SubjectId=new, CurrentOnly=false);
            tc.verifyEqual(double(H.assignment_id), [id; id2], "the same rows, relabelled");
            tc.verifyEqual(logical(H.is_withdrawn), [true; false]);
            tc.verifyEqual(height(db.getProtocolAssignments(SubjectId=old, CurrentOnly=false)), 0);
            tc.verifyEqual(double(db.getProtocolAssignments(SubjectId=new).assignment_id), id2);
        end
    end

    % =====================================================================
    % Helpers
    % =====================================================================
    methods (Access = private)
        function fx = requireDb(tc)
            tc.assumeTrue(tc.Fx.Available, tc.Fx.Reason);
            fx = tc.Fx;
        end

        function err = errorOf(tc, fn)
            %ERROROF The MException FN throws; a verification failure if none.
            err = [];
            try
                fn();
            catch err
            end
            if isempty(err)
                tc.verifyFail("expected an error from " + func2str(fn) + ", but it succeeded");
                err = MException("ProtocolTests:noError", "(no error)");
            end
        end
    end

    methods (Static, Access = private)
        function [db, conn] = recordingDb()
            conn = RecordingConnection();
            db = CarasLabDB(Connection=conn, PersonId="00000000-0000-0000-0000-000000000001");
            conn.clearLog();
        end
    end
end
