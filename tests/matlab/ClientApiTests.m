classdef (SharedTestFixtures = {LabScratchDb}) ClientApiTests < matlab.unittest.TestCase
%CLIENTAPITESTS Tests of what a client that may work offline needs from CarasLabDB.
%
%   results = runtests("tests/matlab/ClientApiTests.m")
%   results = runtests("tests/matlab", Tag="NoDatabase")  % no server needed
%
%   Covered: ids minted by the caller (EventId=, ArtifactId=, SessionId=),
%   recordEvent (its arguments checked, then one statement, the server's
%   lab.fn_record_event, in one transaction: the record as JSON with every
%   number's digits, its answer returned, its refusals named; against the
%   database safe to send again, an id reused for another record refused, a
%   file already registered not registered twice, inputs the database does
%   not have yet skipped and added later with addEventInput(IfExists="skip"); work that two
%   programs record named by WorkKey=, its second record answered "same_work" with the event
%   that records it and nothing written, or refused as CarasLabDB:workConflict), JSON text sent as written
%   (CarasLabDB.jsonText, CarasLabDBJson.withMember), the file-location
%   filters of getArtifacts / getSessions, file dispositions and
%   recordArtifactMove (a file found at another path), recordArtifactCopy
%   and markArtifactCopy (a copy kept alongside its source), the checks of a
%   file across its rows (getArtifactVerifications ByFile=), and the time
%   limits (ConnectTimeout=, StatementTimeout=, LockTimeout=).
%
%   Like TAGTESTS, the tests tagged "Database" run against the scratch
%   database of the shared fixture LABSCRATCHDB (opt-in; see "help
%   LabScratchDb") and are reported as Incomplete without it; the
%   "NoDatabase" ones check input validation and the SQL sent, against
%   RECORDINGCONNECTION.
%
%   See also TAGTESTS, VARIABLETESTS, LABSCRATCHDB, RECORDINGCONNECTION.

    properties
        Fx      % the LabScratchDb shared fixture
    end

    properties (Constant)
        PersonId = "00000000-0000-0000-0000-000000000001"
        EventId  = "0f8a2a5e-6c1b-4c1e-9d0e-3a1b2c3d4e01"
        InputId  = "0f8a2a5e-6c1b-4c1e-9d0e-3a1b2c3d4e02"
        OutputId = "0f8a2a5e-6c1b-4c1e-9d0e-3a1b2c3d4e03"
        Digest   = "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"
        Hash     = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        ColonyRefusal = "colony records are entered in the master log until cut-over: subject SUBJ-ID-0123 was not added"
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
        function jsonTextIsSentAsWritten(tc)
            % The text reaches the SQL unchanged; a struct is encoded, and
            % its doubles would lose the trailing zero and the digits.
            text = '{"fs": 30000.0, "big": 12345678901234567890, "s": "it''s"}';
            tc.verifyEqual(CarasLabDB.sqlLiteral(CarasLabDB.jsonText(text)), ...
                "'" + replace(string(text), "'", "''") + "'::jsonb");
            tc.verifyError(@() CarasLabDB.jsonText('{"a": '), "CarasLabDB:invalidJson");
            tc.verifyError(@() CarasLabDB.jsonText("  "), "CarasLabDB:invalidJson");
            tc.verifyTrue(CarasLabDB.jsonText('{"a": 1}').isObject());
            tc.verifyFalse(CarasLabDB.jsonText('[1, 2]').isObject());
        end

        function aSingleIsWrittenAsTheNumberOfItsOwnClass(tc)
            % single(71.9) is 71.9000015258789 as a double. What is written is the shortest decimal
            % that reads back as the same single, as a double is written as the shortest decimal
            % that reads back as that double.
            tc.verifyEqual(CarasLabDB.sqlLiteral(single(71.9)), "71.9");
            tc.verifyEqual(CarasLabDB.sqlLiteral(single(0.1)), "0.1");
            tc.verifyEqual(CarasLabDB.sqlLiteral(single(-4.2)), "-4.2");
            tc.verifyEqual(CarasLabDB.sqlLiteral(single(1) / single(3)), "0.33333334");
            tc.verifyEqual(CarasLabDB.sqlLiteral(single(0.1) + single(0.2)), "0.3");
            tc.verifyEqual(CarasLabDB.sqlLiteral(single(123456.79)), "123456.79");
            tc.verifyEqual(CarasLabDB.sqlLiteral(single(72)), "72", "a whole one as that whole number");
            tc.verifyEqual(CarasLabDB.sqlLiteral(single(16777216)), "16777216");
            tc.verifyEqual(CarasLabDB.sqlLiteral(single(NaN)), "NULL");
            tc.verifyError(@() CarasLabDB.sqlLiteral(single(Inf)), "CarasLabDB:nonFiniteValue");
            for x = single([1e-7, 3.4028235e38, 1.17549435e-38, 1e20, pi, 2.5e-3, 65504.5])
                txt = CarasLabDB.sqlLiteral(x);
                tc.verifyEqual(single(str2double(txt)), x, "reads back as the same single: " + txt);
                tc.verifyLessThanOrEqual(strlength(regexprep(extractBefore(txt + "e", "e"), '[^0-9]', '')), 9, txt);
            end
            % a double is written as before
            tc.verifyEqual(CarasLabDB.sqlLiteral(71.9), "71.9");
            tc.verifyEqual(CarasLabDB.sqlLiteral(double(single(71.9))), "71.9000015258789");
            tc.verifyEqual(CarasLabDB.sqlLiteral(0.1 + 0.2), "0.30000000000000004");
        end

        function aSingleKeepsItsNumberOnEveryPath(tc)
            % The value reaches sqlLiteral in the caller's class, never as a double.
            [db, conn] = ClientApiTests.recordingDb();
            conn.Results("INSERT INTO lab.event ") = table(ClientApiTests.EventId, 'VariableNames', {'event_id'});
            t = datetime(2026, 11, 14, 9, 0, 0, "TimeZone", "UTC");
            x = single(71.9);
            db.addHusbandryEvent(OccurredAt=t, SubjectId="S-1", Measure="weight", WeightG=x, WaterMl=single(2.6));
            tc.verifySubstring(conn.Log(end), "71.9, 2.6");
            db.addBirthEvent(OccurredAt=t, SubjectId="S-1", BirthWeightG=single(2.9));
            tc.verifySubstring(conn.Log(end), "2.9");
            db.addBehaviorEvent(OccurredAt=t, SubjectId="S-1", Performance=single(0.78));
            tc.verifySubstring(conn.Log(end), "0.78");
            db.addRecordingEvent(OccurredAt=t, SubjectId="S-1", SampleRateHz=single(24414.06), DurationS=single(0.1));
            tc.verifySubstring(conn.Log(end), "24414.06");
            tc.verifySubstring(conn.Log(end), "0.1");
            db.addSurgeryEvent(OccurredAt=t, SubjectId="S-1", StereotaxApMm=single(-4.2), ...
                StereotaxMlMm=single(1.7), StereotaxDvMm=single(0.3));
            tc.verifySubstring(conn.Log(end), "-4.2, 1.7, 0.3");
            tc.verifyFalse(any(contains(conn.Log, ["71.90", "2.599", "2.900", "0.779", "24414.0605", "4.199"])), ...
                "no binary expansion: " + strjoin(conn.Log, newline));
            % not given stays not given, in either class
            db.addHusbandryEvent(OccurredAt=t, SubjectId="S-1", Measure="weight", WeightG=single(NaN));
            tc.verifyFalse(contains(conn.Log(end), "weight_g"));
            conn.clearLog();
            tc.verifyError(@() db.addHusbandryEvent(OccurredAt=t, SubjectId="S-1", Measure="weight", ...
                WeightG=1 + 2i), ?MException);
            tc.verifyError(@() db.addHusbandryEvent(OccurredAt=t, SubjectId="S-1", Measure="weight", ...
                WeightG=[70 71]), ?MException);
            tc.verifyEmpty(conn.Log);

            % setVariable, and a record's detail
            conn.Results("fn_set_variable") = table(5, 'VariableNames', {'value_id'});
            db.setVariable("subject", "S-1", "baseline weight", x, Units="g");
            tc.verifySubstring(conn.Log(end), "p_number => 71.9, ");
            conn.Results("fn_record_event") = ClientApiTests.answer("inserted");
            db.recordEvent("husbandry", EventId=ClientApiTests.EventId, Digest=ClientApiTests.Digest, ...
                OccurredAt=t, SubjectId="S-1", Detail=struct("measure", "weight", "weight_g", x));
            [~, text] = ClientApiTests.sentRecord(conn);
            tc.verifySubstring(text, '"weight_g":71.9}');
        end

        function aStructIsWrittenWithEveryDigit(tc)
            % jsonencode writes 15 digits; a struct sent to a jsonb column keeps them all.
            [db, conn] = ClientApiTests.recordingDb();
            conn.Results("INSERT INTO lab.event ") = table(ClientApiTests.EventId, 'VariableNames', {'event_id'});
            conn.Results("INSERT INTO lab.artifact ") = table(ClientApiTests.OutputId, 'VariableNames', {'artifact_id'});
            t = datetime(2026, 11, 14, 9, 0, 0, "TimeZone", "UTC");
            s = struct("third", 2/3, "sum", 0.1 + 0.2, "one", single(71.9), ...
                "big", int64(9007199254740993), "in", struct("m", [1/3 2; 3 4], "none", struct()), "at", t);
            s.cell = {1/3, "it's", true};
            want = "'{""third"":0.6666666666666666,""sum"":0.30000000000000004,""one"":71.9," + ...
                """big"":9007199254740993,""in"":{""m"":[[0.3333333333333333,2],[3,4]],""none"":{}}," + ...
                """at"":""2026-11-14T09:00:00.000000+00:00""," + ...
                """cell"":[0.3333333333333333,""it''s"",true]}'::jsonb";
            db.addAnalysisEvent(OccurredAt=t, SubjectId="S-1", PipelineName="p", Parameters=s, Environment=s);
            tc.verifyEqual(count(conn.Log(end), want), 2);
            db.addArtifact(ProducedByEventId=ClientApiTests.EventId, StorageRootId=1, ...
                RelativePath="S-1/f.mat", Checksum=ClientApiTests.Hash, Attributes=s);
            tc.verifyEqual(count(conn.Log(end), want), 1);

            conn.clearLog();
            unzoned = struct("at", datetime(2026, 11, 14));
            tc.verifyError(@() db.addAnalysisEvent(OccurredAt=t, SubjectId="S-1", Attributes=unzoned), ...
                "CarasLabDB:unzonedTime");
            tc.verifyError(@() db.addArtifact(ProducedByEventId=ClientApiTests.EventId, StorageRootId=1, ...
                RelativePath="S-1/f.mat", Checksum=ClientApiTests.Hash, Attributes=unzoned), "CarasLabDB:unzonedTime");
            tc.verifyEmpty(conn.Log, "nothing is sent for a value that cannot be written");
        end

        function jsonShapesAreJsonencodes(tc)
            % Where jsonencode rounds nothing, the text is jsonencode's.
            values = {[], {}, zeros(0, 3), zeros(1, 0), '', "", strings(1, 0), 'abc', 5, {5}, [1 2 3], [1; 2], ...
                [1 2; 3 4], reshape(1:8, 2, 2, 2), true, [true false], ["a", "b"], ["a"; "b"], ...
                {1, "x", {2, 'y'}}, struct(), struct("a", {}), struct("a", {1, 2}), struct("a", {{}}), ...
                containers.Map({'b', 'a'}, {1, [2 3]}), "a ""quoted"" \ / text", string(missing)};
            for k = 1:numel(values)
                s = struct();
                s.v = values{k};
                want = "{""v"":" + string(jsonencode(values{k})) + "}";
                got = CarasLabDB.sqlLiteral(s);
                if startsWith(got, "E"); want = replace(want, "\", "\\"); end
                tc.verifyEqual(regexprep(got, "^E?'(.*)'::jsonb$", "$1"), want, "value " + k);
            end
            tc.verifyEqual(CarasLabDB.sqlLiteral(dictionary(["a", "b"], [1/3, 2])), ...
                "'{""a"":0.3333333333333333,""b"":2}'::jsonb");
            tc.verifyEqual(CarasLabDB.sqlLiteral(struct("t", table([1/3; 2], ["x"; "y"], ...
                'VariableNames', {'a', 'b'}))), ...
                "'{""t"":[{""a"":0.3333333333333333,""b"":""x""},{""a"":2,""b"":""y""}]}'::jsonb");
            tc.verifyEqual(CarasLabDB.sqlLiteral(struct("j", CarasLabDB.jsonText('{"fs": 30000.0}'))), ...
                "'{""j"":{""fs"": 30000.0}}'::jsonb");
            for bad = {NaN, Inf, single(-Inf), [1 NaN], 1 + 2i, seconds(3), @sin, NaT("TimeZone", "UTC")}
                s = struct();
                s.v = bad{1};
                tc.verifyError(@() CarasLabDB.sqlLiteral(s), "CarasLabDB:invalidJson", class(bad{1}));
            end
        end

        function withMemberEditsOnlyTheText(tc)
            j = CarasLabDB.jsonText('{"fs": 30000.0}');
            tc.verifyEqual(j.withMember("client_digest", "ab").Text, ...
                "{""client_digest"":""ab"",""fs"": 30000.0}");
            tc.verifyEqual(CarasLabDB.jsonText('{}').withMember("k", "v").Text, ...
                "{""k"":""v""}");
            tc.verifyEqual(CarasLabDB.jsonText(' { } ').withMember("k", "v").Text, ...
                "{""k"":""v"" }");
            tc.verifyEqual(j.withMember("ids", "x", Array=true).Text, ...
                "{""ids"":[""x""],""fs"": 30000.0}");
            tc.verifyEqual(j.withMember("ids", ["x", "y"], Array=true).Text, ...
                "{""ids"":[""x"",""y""],""fs"": 30000.0}");
            tc.verifyError(@() j.withMember("fs", "1"), "CarasLabDB:invalidJson");
            tc.verifyError(@() CarasLabDB.jsonText('[1]').withMember("k", "v"), ...
                "CarasLabDB:invalidJson");
            tc.verifyError(@() j.withMember("Bad Name", "v"), "CarasLabDB:invalidValue");
            tc.verifyError(@() j.withMember("ids", ["x", "y"]), "CarasLabDB:invalidValue");
        end

        function clientIdsReachTheInsert(tc)
            % A minted id is checked, lower-cased and inserted as the key;
            % a malformed one is refused before any SQL is sent.
            [db, conn] = ClientApiTests.recordingDb();
            conn.Results("RETURNING session_id") = table("1", 'VariableNames', {'session_id'});
            conn.Results("RETURNING event_id") = table("2", 'VariableNames', {'event_id'});
            conn.Results("RETURNING artifact_id") = table("3", 'VariableNames', {'artifact_id'});
            up = upper(ClientApiTests.EventId);
            t = datetime(2026, 11, 14, 9, 0, 0, "TimeZone", "UTC");

            db.addSession(SessionId=up, SubjectId="S-1", Label="s", StorageRootId=1, ...
                RelativePath="S-1/s");
            db.addAnalysisEvent(EventId=up, OccurredAt=t, PipelineName="p");
            db.addArtifact(ArtifactId=up, ProducedByEventId=ClientApiTests.EventId, ...
                StorageRootId=1, RelativePath="S-1/s/f.mat", Checksum=ClientApiTests.Hash);
            tc.assertSize(conn.Log, [4 1]);   % session, event, analysis_event, artifact
            for i = [1 2 4]
                tc.verifySubstring(conn.Log(i), "'" + ClientApiTests.EventId + "'");
            end
            tc.verifySubstring(conn.Log(1), "session_id");
            tc.verifySubstring(conn.Log(2), "event_id");
            tc.verifySubstring(conn.Log(4), "artifact_id");

            conn.clearLog();
            calls = {
                @() db.addSession(SessionId="not-a-uuid", SubjectId="S-1", Label="s", ...
                    StorageRootId=1, RelativePath="S-1/s")
                @() db.addRecordingEvent(EventId="1234", OccurredAt=t, SessionId=ClientApiTests.EventId)
                @() db.addArtifact(ArtifactId="x", ProducedByEventId=ClientApiTests.EventId, ...
                    StorageRootId=1, RelativePath="a", Checksum=ClientApiTests.Hash)};
            for i = 1:numel(calls)
                tc.verifyError(calls{i}, "CarasLabDB:invalidValue", "call " + i);
            end
            tc.verifyEmpty(conn.Log, "nothing was sent for a malformed id");
        end

        function locationFiltersReachTheSql(tc)
            [db, conn] = ClientApiTests.recordingDb();
            db.getArtifacts(StorageRootId=2, RelativePath="S-1/s/f.mat");
            db.getArtifacts(PathPrefix="S-1/it's/");
            db.getSessions(StorageRootId=2, RelativePath="S-1/s");
            tc.assertSize(conn.Log, [3 1]);
            tc.verifySubstring(conn.Log(1), "storage_root_id = 2");
            tc.verifySubstring(conn.Log(1), "relative_path = lab.fn_normalized_path('S-1/s/f.mat')", ...
                "a path is compared as the database writes it");
            tc.verifySubstring(conn.Log(2), "starts_with(relative_path, 'S-1/it''s/')");
            tc.verifySubstring(conn.Log(3), "relative_path = lab.fn_normalized_path('S-1/s')");
            tc.verifySubstring(conn.Log(3), "storage_root_id = 2");
        end

        function eventsWithDetailAreOneStatementOverTheTypesDetailTable(tc)
            % The events of one type with their detail rows: one read, the type's table from the
            % fixed list of nine (never a caller's text), GETEVENTS' filters, order and limit.
            [db, conn] = ClientApiTests.recordingDb();
            db.getEventsWithDetail("analysis");
            db.getEventsWithDetail("husbandry", EventId=ClientApiTests.EventId, SubjectId="it's", ...
                SessionId=ClientApiTests.InputId, Limit=7, ActiveOnly=false);
            tc.assertSize(conn.Log, [2 1]);
            tc.verifyEqual(conn.LogVia, ["fetch"; "fetch"]);
            tc.verifyFalse(any(conn.LogInTransaction), "a read is sent bare, in no transaction");
            tc.verifyEqual(conn.Log(1), "SELECT * FROM lab.event_active e JOIN lab.analysis_event d " + ...
                "USING (event_id, event_type) ORDER BY occurred_at DESC, event_id", ...
                "the active events, each with its detail row, newest first");
            tc.verifyTrue(startsWith(conn.Log(2), "SELECT * FROM lab.event_version e JOIN lab.husbandry_event d " + ...
                "USING (event_id, event_type) WHERE "), "every version of the events of the type: " + conn.Log(2));
            tc.verifySubstring(conn.Log(2), "event_id = '" + ClientApiTests.EventId + "'");
            tc.verifySubstring(conn.Log(2), "subject_id = 'it''s'", "a filter is a value, escaped");
            tc.verifySubstring(conn.Log(2), "session_id = '" + ClientApiTests.InputId + "'");
            tc.verifyTrue(endsWith(conn.Log(2), " ORDER BY occurred_at DESC, event_id LIMIT 7"), ...
                "the order is total before the limit: " + conn.Log(2));

            % A tag filter is the clause every getter uses, on the event's id.
            conn.clearLog();
            db.getEventsWithDetail("recording", Tags="qc:pass", NotTags="topic:pilot");
            tc.verifySubstring(conn.Log(end), "lab.event_active e JOIN lab.recording_event d USING (event_id, event_type) " + ...
                "WHERE event_id IN (SELECT f.entity_id::uuid FROM lab.fn_find_by_tags('event', ");
            tc.verifySubstring(conn.Log(end), ", false) f) ORDER BY occurred_at DESC, event_id");
            tc.verifyTrue(any(contains(conn.Log, "fn_tag_filter_problems")), "the filter is checked first, as everywhere");
            tc.verifyError(@() db.getEventsWithDetail("analysis", NotTags="bad tag"), "CarasLabDB:invalidTag");

            % Only the nine types that have a detail table: nothing else becomes a table name.
            conn.clearLog();
            for bad = ["analysis_event", "event; DROP TABLE lab.event", "", "Analysis"]
                tc.verifyError(@() db.getEventsWithDetail(bad), "CarasLabDB:unknownEventType", ...
                    "type '" + bad + "'");
            end
            tc.verifyEmpty(conn.Log, "nothing was sent for a type that has no detail table");
            for good = ["birth", "surgery", "recording", "behavior", "husbandry", "endpoint", ...
                    "histology", "analysis", "observation"]
                db.getEventsWithDetail(good);
                tc.verifySubstring(conn.Log(end), "JOIN lab." + good + "_event d USING (event_id, event_type)");
            end
        end

        function eventInputCanSkipAnExistingEdge(tc)
            [db, conn] = ClientApiTests.recordingDb();
            inserted = db.addEventInput(EventId=ClientApiTests.EventId, ...
                ArtifactId=ClientApiTests.InputId, IfExists="skip");
            tc.verifyFalse(inserted, "the fake returns no row: nothing was inserted");
            tc.assertSize(conn.Log, [1 1]);
            tc.verifySubstring(conn.Log(1), "ON CONFLICT (event_id, artifact_id) DO NOTHING");
            tc.verifyTrue(conn.LogInTransaction(1));
        end

        function timeoutsAreSetForTheSession(tc)
            conn = RecordingConnection();
            CarasLabDB(Connection=conn, PersonId=ClientApiTests.PersonId, ...
                StatementTimeout=5, LockTimeout=2.5);
            tc.verifyTrue(any(conn.Log == "SET statement_timeout = 5000;"));
            tc.verifyTrue(any(conn.Log == "SET lock_timeout = 2500;"));
            conn2 = RecordingConnection();
            CarasLabDB(Connection=conn2, PersonId=ClientApiTests.PersonId);
            tc.verifyFalse(any(contains(conn2.Log, "_timeout")), "no limit unless asked for");
            tc.verifyError(@() CarasLabDB(Connection=RecordingConnection(), ...
                PersonId=ClientApiTests.PersonId, StatementTimeout=-1), ?MException);
        end

        function recordEventChecksBeforeSending(tc)
            [db, conn] = ClientApiTests.recordingDb();
            t = datetime(2026, 11, 14, 9, 0, 0, "TimeZone", "UTC");
            ok = ClientApiTests.goodArgs(t);
            cases = {
                "CarasLabDB:invalidValue", setfield(ok, "EventId", "nope")
                "CarasLabDB:invalidValue", setfield(ok, "Digest", "xyz")
                "CarasLabDB:unzonedTime",  setfield(ok, "OccurredAt", datetime(2026, 11, 14))
                "CarasLabDB:invalidValue", setfield(ok, "Detail", struct("event_type", "x"))
                "CarasLabDB:unzonedTime",  setfield(ok, "Detail", struct("started_at", datetime(2026, 1, 1)))
                "CarasLabDB:invalidValue", setfield(ok, "Detail", struct("status", "done"))
                "CarasLabDB:invalidValue", setfield(ok, "Outputs", struct("storage_root_id", 1, "relative_path", "a"))
                "CarasLabDB:invalidValue", setfield(ok, "Outputs", struct("storage_root_id", {1, 1}, ...
                    "relative_path", {"a", "a"}, "checksum", {ClientApiTests.Hash, ClientApiTests.Hash}))
                "CarasLabDB:invalidValue", setfield(ok, "Outputs", struct("storage_root_id", 1, ...
                    "relative_path", "a", "checksum", ClientApiTests.Hash, "produced_by_event_id", "x"))
                "CarasLabDB:invalidValue", setfield(ok, "Inputs", struct("artifact_id", ...
                    {ClientApiTests.InputId, ClientApiTests.InputId}))
                "CarasLabDB:invalidValue", setfield(ok, "Attributes", struct("client_digest", "x"))
                "CarasLabDB:invalidJson",  setfield(ok, "Attributes", CarasLabDB.jsonText('{"client_digest": 1}'))
                "CarasLabDB:invalidJson",  setfield(ok, "Attributes", struct("max_rate", Inf))
                "CarasLabDB:invalidJson",  setfield(ok, "Detail", struct("pipeline_name", "p", ...
                    "parameters", struct("th", [9 NaN]), "status", "succeeded"))
                "CarasLabDB:invalidValue", setfield(ok, "Detail", struct("finished_at", "2026-11-14 09:30"))
                "CarasLabDB:invalidValue", setfield(ok, "Outputs", struct("storage_root_id", 1.5, ...
                    "relative_path", "a", "checksum", ClientApiTests.Hash))
                "CarasLabDB:invalidValue", setfield(ok, "Outputs", struct("storage_root_id", 1, ...
                    "relative_path", "a", "checksum", ClientApiTests.Hash, "size_bytes", 10.5))
                "CarasLabDB:invalidValue", setfield(ok, "Outputs", struct("storage_root_id", 1, ...
                    "relative_path", "a", "checksum", ClientApiTests.Hash, "size_bytes", "10"))
                };
            for i = 1:size(cases, 1)
                args = namedargs2cell(cases{i, 2});
                tc.verifyError(@() db.recordEvent("analysis", args{:}), cases{i, 1}, "case " + i);
            end
            tc.verifyError(@() db.recordEvent("surgery", ...
                EventId=ClientApiTests.EventId, Digest=ClientApiTests.Digest, OccurredAt=t), ?MException);
            % A count is a whole number: PostgreSQL would round 64.6 to 65.
            for type = ["recording", "behavior"]
                detail = struct("n_channels", 64.6);
                if type == "behavior"; detail = struct("trials_completed", 64.6); end
                tc.verifyError(@() db.recordEvent(type, EventId=ClientApiTests.EventId, ...
                    Digest=ClientApiTests.Digest, OccurredAt=t, SubjectId="S-1", Detail=detail), ...
                    "CarasLabDB:invalidValue", type);
            end
            tc.verifyEmpty(conn.Log, "nothing is sent for a record that fails its checks");
        end

        function recordEventRefusesSeveralValuesForOneColumn(tc)
            % A string or cell array where a column takes one value is
            % refused before anything is sent: it was once left out of the
            % INSERT without a word (the columns stored NULL).
            [db, conn] = ClientApiTests.recordingDb();
            t = datetime(2026, 11, 14, 9, 0, 0, "TimeZone", "UTC");
            ok = ClientApiTests.goodArgs(t);
            out1 = ok.Outputs;
            out1.role = ["lfp", "spikes"];
            out2 = ok.Outputs;
            out2.format = {'mat', 'bin'};
            in1 = ok.Inputs;
            in1.role = ["raw", "lfp"];
            cases = {
                setfield(ok, "Detail", struct("pipeline_name", "p", ...
                    "status", ["succeeded", "failed"], "code_version", ["v1", "v2"]))
                setfield(ok, "Detail", struct("pipeline_name", "p", "code_version", {{'v1', 'v2'}}))
                setfield(ok, "Detail", struct("pipeline_name", ["p", "q"]))
                setfield(ok, "Outputs", out1)
                setfield(ok, "Outputs", out2)
                setfield(ok, "Inputs", in1)
                };
            for i = 1:numel(cases)
                args = namedargs2cell(cases{i});
                tc.verifyError(@() db.recordEvent("analysis", args{:}), ...
                    "CarasLabDB:scalarExpected", "case " + i);
            end
            tc.verifyEmpty(conn.Log, "nothing is sent for a record that fails its checks");

            % What is not a list still passes: a char row, a struct for a
            % jsonb column (with an array in it), JSON text, an empty value.
            conn.Results("fn_record_event") = ClientApiTests.answer("inserted", ClientApiTests.OutputId);
            fine = ok;
            fine.Detail = struct("pipeline_name", 'test/run', "code_version", [], ...
                "parameters", struct("th", [9 3]), ...
                "environment", CarasLabDB.jsonText('{"os": "linux"}'), "status", 'succeeded');
            args = namedargs2cell(fine);
            out = db.recordEvent("analysis", args{:});
            tc.verifyEqual(out.Outcome, "inserted");
            [rec, text] = ClientApiTests.sentRecord(conn);
            tc.verifyEqual(string(rec.detail.pipeline_name), "test/run");
            tc.verifySubstring(text, '"parameters":{"th":[9,3]}');
            tc.verifySubstring(text, '"environment":{"os": "linux"}', "JSON text goes in as written");
            tc.verifyFalse(isfield(rec.detail, "code_version"), "an empty value is not given");
        end

        function recordEventHusbandryChecksItsColumns(tc)
            [db, conn] = ClientApiTests.recordingDb();
            t = datetime(2026, 11, 14, 9, 0, 0, "TimeZone", "UTC");
            base = {"EventId", ClientApiTests.EventId, "Digest", ClientApiTests.Digest, "OccurredAt", t, ...
                "SubjectId", "MT-1"};
            tc.verifyError(@() db.recordEvent("husbandry", base{:}, "Detail", struct("bogus", 1)), ...
                "CarasLabDB:invalidValue", "a column of no husbandry table");
            tc.verifyError(@() db.recordEvent("husbandry", base{:}, "Detail", struct("task", "x")), ...
                "CarasLabDB:invalidValue", "a behavior column");
            tc.verifyEmpty(conn.Log, "nothing is sent for a record that fails its checks");
            conn.Results("fn_record_event") = ClientApiTests.answer("inserted");
            out = db.recordEvent("husbandry", base{:}, "Detail", ...
                struct("measure", "weight", "weight_g", 24.5, "water_ml", 1.25, "health_status", "good"));
            tc.verifyEqual(out.Outcome, "inserted");
            [rec, text] = ClientApiTests.sentRecord(conn);
            tc.verifyEqual(string(rec.event_type), "husbandry");
            tc.verifyEqual(string(rec.subject_id), "MT-1");
            tc.verifySubstring(text, '"detail":{"measure":"weight","weight_g":24.5,"water_ml":1.25,"health_status":"good"}');
        end

        function recordEventSendsOneStatementInOneTransaction(tc)
            % The writing is the server's: lab.fn_record_event, one statement, one transaction.
            [db, conn] = ClientApiTests.recordingDb();
            conn.Results("fn_record_event") = ClientApiTests.answer("inserted", ClientApiTests.OutputId);
            t = datetime(2026, 11, 14, 9, 0, 0, "TimeZone", "UTC");
            args = namedargs2cell(ClientApiTests.goodArgs(t));
            out = db.recordEvent("analysis", args{:});

            tc.verifyEqual(out.Outcome, "inserted");
            tc.verifyEqual(out.EventId, ClientApiTests.EventId);
            tc.verifyEqual(out.OutputIds, ClientApiTests.OutputId);
            tc.verifyEqual(out.Unchanged, false);
            tc.assertSize(conn.Log, [1 1]);
            tc.verifyTrue(contains(conn.Log(1), "lab.fn_record_event("), "the one statement");
            tc.verifyTrue(all(conn.LogInTransaction), "inside the transaction");
            tc.verifyEqual(conn.Commits, 1);
            tc.verifyEqual(conn.Rollbacks, 0);
            [rec, text, digest, skip] = ClientApiTests.sentRecord(conn);
            tc.verifyEqual(digest, ClientApiTests.Digest);
            tc.verifyFalse(skip);
            tc.verifyEqual(string(rec.event_id), ClientApiTests.EventId);
            tc.verifyEqual(string(rec.event_type), "analysis");
            tc.verifyEqual(string(rec.occurred_at), "2026-11-14T09:00:00.000000+00:00", "a time states its offset");
            tc.verifyEqual(string(rec.detail.finished_at), "2026-11-14T09:01:00.000000+00:00");
            tc.verifyEqual(string(rec.recorded_by), ClientApiTests.PersonId, "the current person");
            tc.verifySubstring(text, '"parameters":{"fs": 30000.0}', "parameters sent as written");
            tc.verifyEqual(string(rec.inputs.artifact_id), ClientApiTests.InputId);
            tc.verifyEqual(string(rec.outputs.artifact_id), ClientApiTests.OutputId);
            tc.verifyEqual(string(rec.outputs.checksum), ClientApiTests.Hash);
            tc.verifyEqual(rec.outputs.size_bytes, 3);
            tc.verifyFalse(isfield(rec, "attributes"), "none given: none sent (the digest is a parameter)");
            tc.verifyFalse(contains(text, "client_digest"));

            % MissingInputs="skip" is the function's third argument
            conn.clearLog();
            db.recordEvent("analysis", args{:}, MissingInputs="skip");
            [~, ~, ~, skip] = ClientApiTests.sentRecord(conn);
            tc.verifyTrue(skip);
        end

        function recordEventReturnsWhatTheFunctionAnswers(tc)
            % existing: the file's row in order given, what the first send left out said again
            [db, conn] = ClientApiTests.recordingDb();
            other = "0f8a2a5e-6c1b-4c1e-9d0e-3a1b2c3d4eff";
            old = "0f8a2a5e-6c1b-4c1e-9d0e-3a1b2c3d4e10";
            conn.Results("fn_record_event") = ClientApiTests.answer("existing", [ClientApiTests.OutputId, other], ...
                [false true], ClientApiTests.InputId, old);
            t = datetime(2026, 11, 14, 9, 0, 0, "TimeZone", "UTC");
            a = ClientApiTests.goodArgs(t);
            a.Outputs(2) = struct("artifact_id", other, "storage_root_id", 1, "relative_path", "S-1/s/g.mat", ...
                "checksum", string(repmat('b', 1, 64)), "size_bytes", 4, "role", "derived", "format", "mat");
            a.Outputs(1).replaces = old;
            args = namedargs2cell(a);
            out = db.recordEvent("analysis", args{:}, MissingInputs="skip");
            tc.verifyEqual(out.Outcome, "existing");
            tc.verifyEqual(out.OutputIds, [ClientApiTests.OutputId; other]);
            tc.verifyEqual(out.Unchanged, [false; true]);
            tc.verifyEqual(out.SkippedInputs, ClientApiTests.InputId);
            tc.verifyEqual(out.SkippedReplaces, old);
            [rec, ~, ~, skip] = ClientApiTests.sentRecord(conn);
            tc.verifyTrue(skip);
            tc.verifyEqual(string(rec.outputs{1}.replaces), old, "replaces is a member of the output");

            % nothing left out, and a file with no row in force (an empty list, a null)
            conn.Results("fn_record_event") = ClientApiTests.answer("existing", ClientApiTests.OutputId);
            out = ClientApiTests.send(db, ClientApiTests.goodArgs(t));
            tc.verifyEmpty(out.SkippedInputs);
            tc.verifyEmpty(out.SkippedReplaces);
            conn.Results("fn_record_event") = table('{"event_id":"' + ClientApiTests.EventId + ...
                '","outcome":"existing","outputs":[{"artifact_id":null,"unchanged":false}],"skipped_inputs":[],"skipped_replaces":[]}', ...
                'VariableNames', {'answer'});
            out = ClientApiTests.send(db, ClientApiTests.goodArgs(t));
            tc.verifyEqual(out.OutputIds, "");
        end

        function recordEventNamesItsWorkOnlyWhenGiven(tc)
            % WorkKey= is a member of the record, work_key, sent only when given; a key of another
            % shape is refused before anything is sent, as is one put among the attributes
            [db, conn] = ClientApiTests.recordingDb();
            conn.Results("fn_record_event") = ClientApiTests.answer("inserted", ClientApiTests.OutputId);
            t = datetime(2026, 11, 14, 9, 0, 0, "TimeZone", "UTC");
            a = ClientApiTests.goodArgs(t);
            ClientApiTests.send(db, a);
            [rec, text] = ClientApiTests.sentRecord(conn);
            tc.verifyFalse(isfield(rec, "work_key"), "none given: none sent");
            tc.verifyFalse(contains(text, "work_key"));
            a.WorkKey = string(missing);
            ClientApiTests.send(db, a);
            rec = ClientApiTests.sentRecord(conn);
            tc.verifyFalse(isfield(rec, "work_key"), "a missing string is not given");

            key = "curation:0f8a2a5e:2026-11-14T14:00:00.000+00:00";
            a.WorkKey = key;
            ClientApiTests.send(db, a);
            rec = ClientApiTests.sentRecord(conn);
            tc.verifyEqual(string(rec.work_key), key, "sent as given");
            tc.verifyFalse(isfield(rec, "attributes"), "a member of the record itself, not of its attributes");
            a.WorkKey = string(repmat('k', 1, 200));
            ClientApiTests.send(db, a);
            rec = ClientApiTests.sentRecord(conn);
            tc.verifyEqual(strlength(string(rec.work_key)), 200, "200 characters are a key");

            conn.clearLog();
            for bad = ["two words", "", " lead", "caf" + char(233), "tab" + char(9) + "x", string(repmat('k', 1, 201))]
                a.WorkKey = bad;
                tc.verifyError(@() ClientApiTests.send(db, a), "CarasLabDB:invalidValue", "'" + bad + "'");
            end
            a = ClientApiTests.goodArgs(t);
            a.Attributes = struct("work_key", "mine");
            tc.verifyError(@() ClientApiTests.send(db, a), "CarasLabDB:invalidValue");
            a.Attributes = CarasLabDB.jsonText('{"work_key": "mine"}');
            tc.verifyError(@() ClientApiTests.send(db, a), "CarasLabDB:invalidJson");
            tc.verifyEmpty(conn.Log, "nothing is sent for a record that fails its checks");
        end

        function recordEventReturnsTheEventThatRecordsTheWork(tc)
            % same_work: another record of the work is the event already. The answer's event is
            % that one, not the id this record minted; a file no active row describes is ""
            [db, conn] = ClientApiTests.recordingDb();
            first = "0f8a2a5e-6c1b-4c1e-9d0e-3a1b2c3d4e20";
            other = "0f8a2a5e-6c1b-4c1e-9d0e-3a1b2c3d4eff";
            conn.Results("fn_record_event") = table('{"event_id":"' + first + '","outcome":"same_work","outputs":[' + ...
                '{"artifact_id":"' + ClientApiTests.OutputId + '","unchanged":true},{"artifact_id":null,"unchanged":false}],' + ...
                '"skipped_inputs":["' + ClientApiTests.InputId + '"],"skipped_replaces":[]}', 'VariableNames', {'answer'});
            t = datetime(2026, 11, 14, 9, 0, 0, "TimeZone", "UTC");
            a = ClientApiTests.goodArgs(t);
            a.Outputs(2) = struct("artifact_id", other, "storage_root_id", 1, "relative_path", "S-1/s/g.mat", ...
                "checksum", string(repmat('b', 1, 64)), "size_bytes", 4, "role", "derived", "format", "mat");
            a.WorkKey = "curation:0f8a2a5e";
            out = ClientApiTests.send(db, a);
            tc.verifyEqual(out.Outcome, "same_work");
            tc.verifyEqual(out.EventId, first, "the event that records the work");
            tc.verifyNotEqual(out.EventId, ClientApiTests.EventId);
            tc.verifyEqual(out.OutputIds, [ClientApiTests.OutputId; ""]);
            tc.verifyEqual(out.Unchanged, [true; false]);
            tc.verifyEqual(out.SkippedInputs, ClientApiTests.InputId);
            tc.verifyEmpty(out.SkippedReplaces);
            tc.assertSize(conn.Log, [1 1]);
            tc.verifyEqual(conn.Commits, 1);
        end

        function recordEventSendsEveryNumberWithAllItsDigits(tc)
            [db, conn] = ClientApiTests.recordingDb();
            conn.Results("fn_record_event") = ClientApiTests.answer("inserted", ClientApiTests.OutputId);
            t = datetime(2026, 11, 14, 9, 0, 0, "TimeZone", "UTC");
            a = ClientApiTests.goodArgs(t);
            a.Detail = struct("pipeline_name", "p", ...
                "parameters", struct("small", 1e-7, "third", 0.1 + 0.2, "whole", 72, "neg", -3.5, ...
                    "big", int64(9007199254740993), "huge", uint64(18446744073709551615), "list", [0.1 + 0.2 2]));
            a.Outputs.size_bytes = int64(9007199254740993);
            a.Outputs.storage_root_id = uint8(7);
            args = namedargs2cell(a);
            db.recordEvent("analysis", args{:});
            [~, text] = ClientApiTests.sentRecord(conn);
            tc.verifySubstring(text, '"third":0.30000000000000004', "17 digits where the double needs them");
            tc.verifySubstring(text, '"big":9007199254740993', "an int64 from its own class, not through a double");
            tc.verifySubstring(text, '"huge":18446744073709551615', "a uint64 above intmax(int64)");
            tc.verifySubstring(text, '"whole":72,', "72, not 72.0");
            tc.verifySubstring(text, '"neg":-3.5');
            tc.verifySubstring(text, '"list":[0.30000000000000004,2]');
            tc.verifySubstring(text, '"size_bytes":9007199254740993');
            tc.verifySubstring(text, '"storage_root_id":7');
            tc.verifyTrue(contains(text, '"small":1e-07') || contains(text, '"small":1e-7'), "a small number as a number");
            tc.verifyEqual(str2double(extractBetween(text, '"small":', ',')), 1e-7);
        end

        function recordEventNamesTheServersRefusalsAndKeepsItsReason(tc)
            t = datetime(2026, 11, 14, 9, 0, 0, "TimeZone", "UTC");
            args = namedargs2cell(ClientApiTests.goodArgs(t));
            id = ClientApiTests.EventId;
            cases = {
                "the record cannot be stored: detail.pipeline_id: must be a uuid", "CLB02", "CarasLabDB:invalidValue"
                "event " + id + " is in the database already as a different record (digest 00, not 11)", "CLB01", "CarasLabDB:idConflict"
                "outputs[0]: no active row describes the file S-1/s/f.mat (storage root 1)", "CLB04", "CarasLabDB:fileWithdrawn"
                "the work is recorded already as event " + id + ", and this record cannot join it: that event was retracted", "CLB14", "CarasLabDB:workConflict"
                };
            for k = 1:size(cases, 1)
                % the identifier carries the SQLSTATE, or only the message tells (as with the driver)
                for withCode = [true false]
                    [db, conn] = ClientApiTests.recordingDb();
                    code = "";
                    if withCode; code = ":" + cases{k, 2}; end
                    conn.Errors("fn_record_event") = MException("MATLAB:database:" + "error" + code, "%s", ...
                        "ERROR: " + cases{k, 1});
                    err = [];
                    try
                        db.recordEvent("analysis", args{:});
                    catch err
                    end
                    tc.assertNotEmpty(err, cases{k, 2});
                    tc.verifyEqual(string(err.identifier), cases{k, 3}, cases{k, 2} + " " + withCode);
                    tc.verifySubstring(string(err.message), cases{k, 1}, "the database's reason stays");
                    tc.verifyEqual(conn.Commits, 0);
                    tc.verifyEqual(conn.Rollbacks, 1);
                end
            end
            % any other error reaches the caller as it is
            [db, conn] = ClientApiTests.recordingDb();
            conn.Errors("fn_record_event") = MException("MATLAB:database:error", "%s", ...
                'ERROR: insert or update on table "event" violates foreign key constraint');
            err = [];
            try
                db.recordEvent("analysis", args{:});
            catch err
            end
            tc.assertNotEmpty(err);
            tc.verifyEqual(string(err.identifier), "MATLAB:database:error");
            tc.verifySubstring(string(err.message), "violates foreign key constraint");
        end

        function recordEventSendsThePathAsGiven(tc)
            % the function compares paths as lab.fn_normalized_path writes them; the client does not rewrite one
            [db, conn] = ClientApiTests.recordingDb();
            conn.Results("fn_record_event") = ClientApiTests.answer("inserted", ClientApiTests.OutputId);
            t = datetime(2026, 11, 14, 9, 0, 0, "TimeZone", "UTC");
            a = ClientApiTests.goodArgs(t);
            a.Outputs.relative_path = "S-1\s\f.mat";
            args = namedargs2cell(a);
            db.recordEvent("analysis", args{:});
            rec = ClientApiTests.sentRecord(conn);
            tc.verifyEqual(string(rec.outputs.relative_path), "S-1\s\f.mat");
            % two outputs the database writes as one path are refused by the function; the client refuses
            % the same two spelled alike
            two = a;
            two.Outputs = struct("storage_root_id", {1, 1}, "relative_path", {"S-1/s/f.mat", "S-1/s/f.mat"}, ...
                "checksum", {ClientApiTests.Hash, string(repmat('b', 1, 64))});
            args = namedargs2cell(two);
            conn.clearLog();
            tc.verifyError(@() db.recordEvent("analysis", args{:}), "CarasLabDB:invalidValue");
            tc.verifyEmpty(conn.Log);
        end

        function recordEventHoldsAttributesToWhatTheDatabaseDoesNotSet(tc)
            [db, conn] = ClientApiTests.recordingDb();
            conn.Results("fn_record_event") = ClientApiTests.answer("inserted", ClientApiTests.OutputId);
            t = datetime(2026, 11, 14, 9, 0, 0, "TimeZone", "UTC");
            a = ClientApiTests.goodArgs(t);
            a.Attributes = struct("step", "spikes", "n", 3);
            ClientApiTests.send(db, a);
            rec = ClientApiTests.sentRecord(conn);
            tc.verifyEqual(string(rec.attributes.step), "spikes");
            a.Attributes = struct("unchanged_outputs", "x");
            tc.verifyError(@() ClientApiTests.send(db, a), "CarasLabDB:invalidValue");
            a.Attributes = 5;
            tc.verifyError(@() ClientApiTests.send(db, a), "CarasLabDB:invalidValue");
        end

        function recordArtifactMoveChecksItsArgumentsFirst(tc)
            % Wrong arguments are refused before anything is sent.
            [db, conn] = ClientApiTests.recordingDb();
            t = datetime(2026, 11, 3, 9, 0, 0, "TimeZone", "UTC");
            tc.verifyError(@() db.recordArtifactMove("x", StorageRootId=1, RelativePath="a/b.dat", ...
                OccurredAt=t), "CarasLabDB:invalidValue");
            tc.verifyError(@() db.recordArtifactMove(ClientApiTests.OutputId, StorageRootId=1, ...
                RelativePath="a/b.dat", OccurredAt=t, ObservedChecksum=ClientApiTests.Hash), ...
                "CarasLabDB:invalidValue", "a checksum needs the time it was computed");
            tc.verifyError(@() db.recordArtifactMove(ClientApiTests.OutputId, StorageRootId=1, ...
                RelativePath="a/b.dat", OccurredAt=t, VerifiedAt=t), ...
                "CarasLabDB:invalidValue", "a check time needs the checksum");
            tc.verifyError(@() db.recordArtifactMove(ClientApiTests.OutputId, StorageRootId=1, ...
                RelativePath=" ", OccurredAt=t), "CarasLabDB:invalidValue");
            tc.verifyEmpty(conn.Log, "nothing was sent");
            tc.verifyError(@() db.getArtifactVerifications(ByFile=true), "CarasLabDB:invalidValue");
            db.getArtifactVerifications(ArtifactId=ClientApiTests.OutputId, ByFile=true);
            tc.verifySubstring(conn.Log(end), "a.relative_path = f.relative_path");
            tc.verifySubstring(conn.Log(end), "a.artifact_id = '" + ClientApiTests.OutputId + "'::uuid");
        end

        function recordArtifactCopyChecksItsArgumentsFirst(tc)
            % Wrong arguments are refused before anything is sent.
            [db, conn] = ClientApiTests.recordingDb();
            t = datetime(2026, 11, 3, 9, 0, 0, "TimeZone", "UTC");
            tc.verifyError(@() db.recordArtifactCopy("x", StorageRootId=1, RelativePath="a/b.dat"), ...
                "CarasLabDB:invalidValue");
            tc.verifyError(@() db.recordArtifactCopy(ClientApiTests.OutputId, StorageRootId=1, ...
                RelativePath="a/b.dat", ObservedChecksum=ClientApiTests.Hash), ...
                "CarasLabDB:invalidValue", "a checksum needs the time it was computed");
            tc.verifyError(@() db.recordArtifactCopy(ClientApiTests.OutputId, StorageRootId=1, ...
                RelativePath="a/b.dat", VerifiedAt=t), ...
                "CarasLabDB:invalidValue", "a check time needs the checksum");
            tc.verifyError(@() db.recordArtifactCopy(ClientApiTests.OutputId, StorageRootId=1, ...
                RelativePath=" "), "CarasLabDB:invalidValue");
            tc.verifyError(@() db.markArtifactCopy("x", SourceArtifactId=ClientApiTests.OutputId), ...
                "CarasLabDB:invalidValue");
            tc.verifyEmpty(conn.Log, "nothing was sent");
            db.getArtifactCopies(SourceArtifactId=ClientApiTests.OutputId);
            tc.verifySubstring(conn.Log(end), "artifact_copy");
            tc.verifySubstring(conn.Log(end), "source_artifact_id = '" + ClientApiTests.OutputId + "'");
        end

        function aCorrectionOfAnEventIsOneCall(tc)
            % supersedeEvent sends the changes, an add*Event with Supersedes= the whole new record;
            % the reading and the carrying are the server's.
            [db, conn] = ClientApiTests.recordingDb();
            conn.Results("fn_supersede_event") = ClientApiTests.jsonAnswer("{""event_id"": """ + ...
                ClientApiTests.OutputId + """, ""inputs_carried"": 0, ""tags_carried"": [], " + ...
                """retired_tags"": [], ""artifacts"": []}");
            old = ClientApiTests.EventId;
            id = db.supersedeEvent(upper(old), Notes="x", ...
                DetailOverrides=struct("weight_g", 71.9, "water_ml", missing));
            tc.verifyEqual(id, ClientApiTests.OutputId);
            tc.assertSize(conn.Log, [1 1], "one statement");
            tc.verifyTrue(startsWith(conn.Log(1), "SELECT lab.fn_supersede_event('" + old + "'::uuid, "), conn.Log(1));
            tc.verifyTrue(endsWith(conn.Log(1), ", true, true, '" + ClientApiTests.PersonId + ...
                "'::uuid)::text AS answer;"), conn.Log(1));
            tc.verifyEqual(ClientApiTests.sentJson(conn), ["{""notes"":""x""}", "{""weight_g"":71.9,""water_ml"":null}"]);
            tc.verifyEqual([conn.Commits conn.Rollbacks], [1 0]);

            conn.clearLog();
            t = datetime(2026, 7, 2, 10, 0, 0, "TimeZone", "UTC");
            id = db.addHusbandryEvent(OccurredAt=t, SubjectId="SUBJ-ID-0123", Measure="weight", WeightG=single(71.9), ...
                Supersedes=old, CarryInputs=false);
            tc.verifyEqual(id, ClientApiTests.OutputId);
            tc.assertSize(conn.Log, [1 1], "one statement");
            tc.verifyTrue(endsWith(conn.Log(1), ", false, false, '" + ClientApiTests.PersonId + ...
                "'::uuid)::text AS answer;"), conn.Log(1));
            tc.verifyEqual(ClientApiTests.sentJson(conn), ["{""event_type"":""husbandry""," + ...
                """occurred_at"":""2026-07-02T10:00:00.000000+00:00"",""subject_id"":""SUBJ-ID-0123""," + ...
                """recorded_by"":""" + ClientApiTests.PersonId + """}", "{""measure"":""weight"",""weight_g"":71.9}"]);

            % the tags the function left out are said, the event's and each file's
            conn.Results("fn_supersede_event") = ClientApiTests.jsonAnswer("{""event_id"": """ + ...
                ClientApiTests.OutputId + """, ""retired_tags"": [""topic:a"", ""topic:b""], ""artifacts"": [" + ...
                "{""artifact_id"": ""n1"", ""retired_tags"": [], ""old_artifact_id"": ""o1""}, " + ...
                "{""artifact_id"": ""n2"", ""retired_tags"": [""topic:c""], ""old_artifact_id"": ""o2""}]}");
            lastwarn("");
            db.supersedeEvent(old);
            [msg, warned] = lastwarn();
            tc.verifyEqual(string(warned), "CarasLabDB:retiredTagsNotCarried");
            tc.verifySubstring(string(msg), "artifact n2 supersedes o2, whose retired tag(s) topic:c were not carried");
        end

        function theOverridesOfACorrectionTravelAsGiven(tc)
            % Every digit; no value as null; JSON text as written; and what is refused is refused before anything is sent.
            [db, conn] = ClientApiTests.recordingDb();
            conn.Results("fn_supersede_event") = ClientApiTests.jsonAnswer("{""event_id"": """ + ...
                ClientApiTests.OutputId + """, ""retired_tags"": [], ""artifacts"": []}");
            t = datetime(2026, 7, 2, 10, 0, 0, 250, "TimeZone", "UTC");
            ev = struct("event_id", ClientApiTests.InputId, "recorded_at", t, "subject_id", 'SUBJ-ID-0123', ...
                "session_id", string(missing), "attributes", '{"gain": 0.19500}');
            d = struct("sample_rate_hz", 0.1 + 0.2, "duration_s", single(0.1), "n_channels", int64(64), ...
                "probe_id", NaN, "modality", [], "stimulus_protocol", "it's a\b", ...
                "hardware_config", CarasLabDB.jsonText('{"fs": 30000.0}'));
            db.supersedeEvent(ClientApiTests.EventId, EventOverrides=ev, DetailOverrides=d);
            sent = ClientApiTests.sentJson(conn);
            tc.verifyEqual(sent(1), "{""event_id"":""" + ClientApiTests.InputId + """," + ...
                """recorded_at"":""2026-07-02T10:00:00.250000+00:00"",""subject_id"":""SUBJ-ID-0123""," + ...
                """session_id"":null,""attributes"":""{\""gain\"": 0.19500}""}");
            tc.verifyEqual(sent(2), "{""sample_rate_hz"":0.30000000000000004,""duration_s"":0.1,""n_channels"":64," + ...
                """probe_id"":null,""modality"":null,""stimulus_protocol"":""it's a\\b""," + ...
                """hardware_config"":{""fs"": 30000.0}}");

            conn.clearLog();
            id = ClientApiTests.EventId;
            cases = {
                "CarasLabDB:invalidValue", @() db.supersedeEvent("nope")
                "CarasLabDB:invalidValue", @() db.supersedeArtifact("nope")
                "CarasLabDB:invalidValue", @() db.supersedeEvent(string(missing))
                "CarasLabDB:supersedesNotOverridable", @() db.supersedeEvent(id, EventOverrides=struct("supersedes", id))
                "CarasLabDB:supersedesNotOverridable", @() db.supersedeArtifact(id, Overrides=struct("supersedes", id))
                "CarasLabDB:unzonedTime", @() db.supersedeEvent(id, EventOverrides=struct("occurred_at", datetime(2026, 7, 2)))
                "CarasLabDB:invalidValue", @() db.supersedeEvent(id, EventOverrides=struct("occurred_at", "2026-07-02 10:00"))
                "CarasLabDB:invalidValue", @() db.supersedeEvent(id, DetailOverrides=struct("n_channels", 64.6))
                "CarasLabDB:invalidJson", @() db.supersedeEvent(id, DetailOverrides=struct("parameters", struct("x", Inf)))
                "CarasLabDB:nonFiniteValue", @() db.supersedeEvent(id, DetailOverrides=struct("weight_g", Inf))
                "CarasLabDB:scalarExpected", @() db.supersedeEvent(id, DetailOverrides=struct("weight_g", [70 71]))
                "CarasLabDB:scalarExpected", @() db.supersedeEvent(id, DetailOverrides=struct("task", ["a" "b"]))
                };
            for k = 1:size(cases, 1)
                tc.verifyError(cases{k, 2}, cases{k, 1}, "case " + k);
            end
            tc.verifyEmpty(conn.Log, "nothing is sent for a correction that fails its checks");
        end

        function aCorrectionOfAnArtifactIsOneCall(tc)
            [db, conn] = ClientApiTests.recordingDb();
            conn.Results("fn_supersede_artifact") = ClientApiTests.jsonAnswer("{""artifact_id"": """ + ...
                ClientApiTests.EventId + """, ""tags_carried"": [], ""retired_tags"": [""topic:x""]}");
            old = ClientApiTests.OutputId;
            id = tc.verifyWarning(@() db.supersedeArtifact(old, Overrides=struct("format", missing)), ...
                "CarasLabDB:retiredTagsNotCarried");
            tc.verifyEqual(id, ClientApiTests.EventId);
            tc.assertSize(conn.Log, [1 1], "one statement");
            tc.verifyTrue(startsWith(conn.Log(1), "SELECT lab.fn_supersede_artifact('" + old + "'::uuid, "), conn.Log(1));
            tc.verifyTrue(endsWith(conn.Log(1), ", true, '" + ClientApiTests.PersonId + "'::uuid)::text AS answer;"), conn.Log(1));
            tc.verifyEqual(ClientApiTests.sentJson(conn), "{""format"":null}");

            conn.Results("fn_supersede_artifact") = ClientApiTests.jsonAnswer("{""artifact_id"": """ + ...
                ClientApiTests.EventId + """, ""tags_carried"": [""topic:x""], ""retired_tags"": []}");
            conn.clearLog();
            id = db.addArtifact(ProducedByEventId=ClientApiTests.EventId, StorageRootId=3, RelativePath="f.dat", ...
                Checksum=ClientApiTests.Hash, SizeBytes=10, Supersedes=old);
            tc.verifyEqual(id, ClientApiTests.EventId);
            tc.assertSize(conn.Log, [1 1], "one statement");
            tc.verifyTrue(endsWith(conn.Log(1), ", false, '" + ClientApiTests.PersonId + "'::uuid)::text AS answer;"), conn.Log(1));
            tc.verifyEqual(ClientApiTests.sentJson(conn), "{""produced_by_event_id"":""" + ClientApiTests.EventId + ...
                """,""storage_root_id"":3,""relative_path"":""f.dat"",""checksum"":""" + ClientApiTests.Hash + ...
                """,""size_bytes"":10,""created_by"":""" + ClientApiTests.PersonId + """}");
        end

        function aMoveAndACopyAreOneCallEach(tc)
            [db, conn] = ClientApiTests.recordingDb();
            id = ClientApiTests.OutputId;
            new = ClientApiTests.EventId;
            t = datetime(2026, 7, 2, 10, 0, 0, "TimeZone", "UTC");
            stamp = "2026-07-02T10:00:00.000000+00:00";
            conn.Results("fn_record_artifact_move") = ClientApiTests.jsonAnswer("{""registered"": true, " + ...
                """not_carried"": [], ""tags_carried"": [""tag:pilot""], ""disposition_id"": 3, " + ...
                """verification_id"": 7, ""variables_carried"": 2, ""successor_artifact_id"": """ + new + """}");
            out = db.recordArtifactMove(id, StorageRootId=3, RelativePath="a\b.dat", OccurredAt=t, ...
                ObservedChecksum=" " + upper(ClientApiTests.Hash), VerifiedAt=t);
            tc.verifyEqual(out, struct("SuccessorArtifactId", new, "Registered", true, "VerificationId", 7, ...
                "DispositionId", 3, "TagsCarried", "tag:pilot", "VariablesCarried", 2, "NotCarried", strings(0, 1)));
            tc.assertSize(conn.Log, [1 1], "one statement");
            tc.verifyTrue(startsWith(conn.Log(1), "SELECT lab.fn_record_artifact_move(") & ...
                endsWith(conn.Log(1), "'::jsonb)::text AS answer;"), conn.Log(1));
            rec = jsondecode(char(ClientApiTests.sentJson(conn)));
            tc.verifyEqual(string(fieldnames(rec)), ["artifact_id"; "storage_root_id"; "relative_path"; "occurred_at"; ...
                "observed_checksum"; "verified_at"; "recorded_by"]);
            tc.verifyEqual([string(rec.artifact_id), string(rec.relative_path), string(rec.occurred_at), ...
                lower(string(rec.observed_checksum)), string(rec.verified_at), string(rec.recorded_by)], ...
                [id, "a\b.dat", stamp, ClientApiTests.Hash, stamp, ClientApiTests.PersonId], "the path as given");
            tc.verifyEqual(rec.storage_root_id, 3);

            % no check given; what was left out is listed, and said in one warning
            conn.clearLog();
            conn.Results("fn_record_artifact_copy") = ClientApiTests.jsonAnswer("{""registered"": false, " + ...
                """not_carried"": [""tag stage:raw: x"", ""variable side: y""], ""tags_carried"": [], ""copy_id"": 4, " + ...
                """verification_id"": null, ""variables_carried"": 0, ""copy_artifact_id"": """ + new + """}");
            out = tc.verifyWarning(@() db.recordArtifactCopy(id, StorageRootId=3, RelativePath="b.dat", Note="backup"), ...
                "CarasLabDB:notCarried");
            tc.verifyEqual(out, struct("CopyArtifactId", new, "Registered", false, "VerificationId", NaN, ...
                "CopyId", 4, "TagsCarried", strings(1, 0), "VariablesCarried", 0, ...
                "NotCarried", ["tag stage:raw: x"; "variable side: y"]));
            tc.assertSize(conn.Log, [1 1], "one statement");
            tc.verifyEqual(ClientApiTests.sentJson(conn), "{""source_artifact_id"":""" + id + ...
                """,""storage_root_id"":3,""relative_path"":""b.dat"",""note"":""backup"",""recorded_by"":""" + ...
                ClientApiTests.PersonId + """}");

            % a time names its zone
            conn.clearLog();
            tc.verifyError(@() db.recordArtifactMove(id, StorageRootId=3, RelativePath="b.dat", ...
                OccurredAt=datetime(2026, 7, 2)), "CarasLabDB:unzonedTime");
            tc.verifyError(@() db.recordArtifactCopy(id, StorageRootId=3, RelativePath="b.dat", ...
                ObservedChecksum=ClientApiTests.Hash, VerifiedAt=datetime(2026, 7, 2)), "CarasLabDB:unzonedTime");
            tc.verifyEmpty(conn.Log);
        end

        function correctionsNameTheServersRefusalsAndKeepItsReason(tc)
            t = datetime(2026, 7, 2, 10, 0, 0, "TimeZone", "UTC");
            id = ClientApiTests.EventId;
            event = @(db) db.supersedeEvent(id);
            file = @(db) db.supersedeArtifact(id);
            move = @(db) db.recordArtifactMove(id, StorageRootId=1, RelativePath="b.dat", OccurredAt=t);
            copy = @(db) db.recordArtifactCopy(id, StorageRootId=1, RelativePath="b.dat");
            cases = {
                event, "fn_supersede_event", "CLB02", "CarasLabDB:invalidValue", ...
                    "the record cannot be stored: event.note: is not a column of lab.event"
                event, "fn_supersede_event", "CLB05", "CarasLabDB:eventNotFound", "no event with id " + id
                event, "fn_supersede_event", "CLB09", "CarasLabDB:detailNotFound", ...
                    "no detail row for event " + id + " (type husbandry): it cannot be corrected"
                event, "fn_supersede_event", "CLB10", "CarasLabDB:entryWithdrawn", ...
                    "entry " + id + " has been withdrawn, so it cannot be corrected"
                event, "fn_supersede_event", "CLB11", "CarasLabDB:colonyInMasterLog", ClientApiTests.ColonyRefusal
                file, "fn_supersede_artifact", "CLB06", "CarasLabDB:artifactNotFound", "no artifact with id " + id
                move, "fn_record_artifact_move", "CLB06", "CarasLabDB:artifactNotFound", ...
                    "no active artifact with id " + id + ": a move is recorded against the current row"
                move, "fn_record_artifact_move", "CLB07", "CarasLabDB:checksumMismatch", ...
                    "the file at b.dat has checksum aa, not the bb of artifact " + id + ": it is not the same bytes"
                copy, "fn_record_artifact_copy", "CLB08", "CarasLabDB:fileRecordedGone", ...
                    "the file is recorded as gone: artifact " + id + " describes these bytes at b.dat"
                };
            for k = 1:size(cases, 1)
                for withCode = [true false]
                    [db, conn] = ClientApiTests.recordingDb();
                    code = "";
                    if withCode; code = ":" + cases{k, 3}; end
                    conn.Errors(char(cases{k, 2})) = MException("MATLAB:database:error" + code, "%s", ...
                        "ERROR: " + cases{k, 5});
                    err = [];
                    try
                        cases{k, 1}(db);
                    catch err
                    end
                    tc.assertNotEmpty(err, cases{k, 5});
                    tc.verifyEqual(string(err.identifier), cases{k, 4}, cases{k, 3} + " " + withCode);
                    tc.verifySubstring(string(err.message), cases{k, 5}, "the database's reason stays");
                    tc.verifyEqual([conn.Commits conn.Rollbacks], [0 1]);
                end
            end
            % any other error reaches the caller as it is
            [db, conn] = ClientApiTests.recordingDb();
            conn.Errors("fn_supersede_event") = MException("MATLAB:database:error", "%s", ...
                'ERROR: duplicate key value violates unique constraint "uq_event_supersedes"');
            tc.verifyError(@() db.supersedeEvent(id), "MATLAB:database:error");
        end

        function aRefusedColonyWriteHasOneNameWhateverSentIt(tc)
            % While colony records are entered in the master log the database refuses any write of
            % one, a plain INSERT or UPDATE as well as a function: every method that meets the
            % refusal raises CarasLabDB:colonyInMasterLog, with the database's sentence and its hint
            id = ClientApiTests.EventId;
            t = datetime(2026, 7, 2, 10, 0, 0, "TimeZone", "UTC");
            calls = {
                "INSERT INTO lab.subject", @(db) db.addSubject(SubjectId="SUBJ-ID-0123", ProjectId=id)
                "UPDATE lab.subject", @(db) db.updateSubject("SUBJ-ID-0123", Sex="F")
                "INSERT INTO lab.breeder_pair", @(db) db.addBreederPair(PairCode="GG")
                "UPDATE lab.breeder_pair", @(db) db.updateBreederPair("GG", Notes="x")
                "INSERT INTO lab.litter", @(db) db.addLitter(LitterId="L-1")
                "WITH new_litter", @(db) db.addLitter(LitterId="L-1", Pups="SUBJ-ID-0124", ProjectId=id)
                "UPDATE lab.litter", @(db) db.updateLitter("L-1", NPups=3)
                "fn_add_litter_pups", @(db) db.addLitterPups("L-1", "SUBJ-ID-0124", ProjectId=id)
                "INSERT INTO lab.protocol", @(db) db.addProtocol(Code="R-1")
                "UPDATE lab.protocol", @(db) db.updateProtocol("R-1", Title="x")
                "fn_assign_protocol", @(db) db.assignProtocol("SUBJ-ID-0123", "R-1")
                "fn_withdraw_protocol_assignment", @(db) db.withdrawProtocolAssignment(4, "wrong")
                "INSERT INTO lab.event", @(db) db.addBirthEvent(OccurredAt=t, SubjectId="SUBJ-ID-0123")
                "fn_supersede_event", @(db) db.addEndpointEvent(OccurredAt=t, SubjectId="SUBJ-ID-0123", Supersedes=id)
                "fn_supersede_event", @(db) db.supersedeEvent(id)
                "fn_retract", @(db) db.retractEvent(id, "wrong")
                "fn_set_variable", @(db) db.setVariable("subject", "SUBJ-ID-0123", "marking", "L1")
                "fn_unset_variable", @(db) db.unsetVariable("subject", "SUBJ-ID-0123", "marking")
                "INSERT INTO lab.litter", @(db) db.runCommand("INSERT INTO lab.litter (litter_id) VALUES ('L-1')")
                "fn_assign_protocol", @(db) db.runQuery("SELECT lab.fn_assign_protocol('SUBJ-ID-0123', 'R-1')")
                };
            nl = string(newline);
            hint = "Enter it in the master log; the scheduled copy brings it into the database.";
            for k = 1:size(calls, 1)
                label = func2str(calls{k, 2});
                for withCode = [true false]
                    [db, conn] = ClientApiTests.recordingDb();
                    code = "";
                    if withCode; code = ":CLB11"; end
                    conn.Errors(char(calls{k, 1})) = MException("MATLAB:database:error" + code, "%s", ...
                        "Driver Error: ERROR:  " + ClientApiTests.ColonyRefusal + nl + "HINT:  " + hint);
                    err = ClientApiTests.caught(@() calls{k, 2}(db));
                    tc.assertNotEmpty(err, label);
                    tc.verifyEqual(string(err.identifier), "CarasLabDB:colonyInMasterLog", label);
                    tc.verifySubstring(string(err.message), ClientApiTests.ColonyRefusal, label);
                    tc.verifySubstring(string(err.message), hint, label);
                    tc.verifyEqual(conn.Commits, 0, label);
                    tc.verifyEqual(string(conn.AutoCommit), "on", label);
                end
            end
        end

        function anyOtherDatabaseErrorIsPassedOnAsItIs(tc)
            % ... also one that quotes the refusal, or its code, from a value
            nl = string(newline);
            messages = [ ...
                "Driver Error: ERROR:  duplicate key value violates unique constraint ""subject_pkey"""
                "Driver Error: ERROR:  new row for relation ""subject"" violates check constraint ""subject_time_range_ck""" + ...
                    nl + "DETAIL:  Failing row contains (SUBJ-ID-0123, " + ClientApiTests.ColonyRefusal + ")."
                "Driver Error: ERROR:  value too long: ERROR:  " + ClientApiTests.ColonyRefusal
                "Driver Error: ERROR:  permission denied for table subject (CLB11, CLB10)"
                "Driver Error: ERROR:  no event with id " + ClientApiTests.EventId
                "server closed the connection unexpectedly"];
            for m = reshape(messages, 1, [])
                for call = {@(db) db.addSubject(SubjectId="SUBJ-ID-0123", ProjectId=ClientApiTests.EventId), ...
                        @(db) db.updateSubject("SUBJ-ID-0123", Sex="F"), @(db) db.getSubjects()}
                    [db, conn] = ClientApiTests.recordingDb();
                    conn.Errors("lab.subject") = MException("MATLAB:database:error", "%s", m);
                    err = ClientApiTests.caught(@() call{1}(db));
                    tc.assertNotEmpty(err, m);
                    tc.verifyEqual(string(err.identifier), "MATLAB:database:error", m);
                    tc.verifyEqual(string(err.message), m);
                end
            end
        end

        function theColonySwitchAndTheNextPupIdsAreRead(tc)
            [db, conn] = ClientApiTests.recordingDb();
            conn.Results("lab.colony_entry") = table("master_log", 'VariableNames', {'entered_in'});
            tc.verifyEqual(db.getColonyEntry(), "master_log");
            tc.verifyEqual(conn.Log, "SELECT entered_in FROM lab.colony_entry");
            conn.clearLog();
            conn.Results("fn_next_pup_ids") = table([1; 2], ["SUBJ-ID-0502"; "SUBJ-ID-0503"], ...
                'VariableNames', {'ordinal', 'subject_id'});
            tc.verifyEqual(db.nextPupIds(2), ["SUBJ-ID-0502"; "SUBJ-ID-0503"]);
            tc.verifyEqual(conn.Log, ...
                "SELECT ordinal, subject_id FROM lab.fn_next_pup_ids(2::integer) ORDER BY ordinal");
            conn.clearLog();
            for n = {0, -1, 1.5, NaN}
                tc.verifyError(@() db.nextPupIds(n{1}), ?MException);
            end
            tc.verifyEmpty(conn.Log, "nothing was sent for a number of ids that is none");
        end

        function aTimeWithoutItsZoneSendsNothing(tc)
            % every argument that is a moment, as the Python client: an unzoned one is not taken for
            % this computer's local time
            [db, conn] = ClientApiTests.recordingDb();
            id = ClientApiTests.EventId;
            t = datetime(2026, 7, 2, 10, 0, 0, "TimeZone", "America/New_York");
            bare = datetime(2026, 7, 2, 10, 0, 0);
            calls = {};
            for type = ["Birth" "Surgery" "Recording" "Behavior" "Husbandry" "Endpoint" "Histology" "Analysis"]
                f = @(varargin) db.("add" + type + "Event")(varargin{:});
                more = {"SubjectId", "S-1"};
                if type == "Husbandry"; more = [more, {"Measure", "weight"}]; end %#ok<AGROW>
                calls{end + 1} = @() f("OccurredAt", bare, more{:}); %#ok<AGROW>
                calls{end + 1} = @() f("OccurredAt", t, "RecordedAt", bare, more{:}); %#ok<AGROW>
                calls{end + 1} = @() f("OccurredAt", bare, "Supersedes", id, more{:}); %#ok<AGROW>
            end
            calls = [calls, { ...
                @() db.addAnalysisEvent(OccurredAt=t, StartedAt=bare), ...
                @() db.addAnalysisEvent(OccurredAt=t, FinishedAt=bare), ...
                @() db.supersedeEvent(id, OccurredAt=bare), ...
                @() db.addHusbandryBatch(table("S-1", 70, 'VariableNames', {'subject_id', 'weight_g'}), OccurredAt=bare), ...
                @() db.addSession(SubjectId="S-1", Label="s", StorageRootId=1, RelativePath="a", StartedAt=bare), ...
                @() db.addSession(SubjectId="S-1", Label="s", StorageRootId=1, RelativePath="a", EndedAt=bare), ...
                @() db.updateSession(id, StartedAt=bare), ...
                @() db.updateSession(id, EndedAt=bare), ...
                @() db.addArtifactVerification(ArtifactId=id, Status="ok", VerifiedAt=bare), ...
                @() db.addArtifactDisposition(ArtifactId=id, Disposition="deleted", OccurredAt=bare)}];
            for k = 1:numel(calls)
                err = ClientApiTests.caught(calls{k});
                tc.assertNotEmpty(err, "call " + k);
                tc.verifyEqual(string(err.identifier), "CarasLabDB:unzonedTime", "call " + k);
                tc.verifySubstring(string(err.message), "TimeZone=""America/New_York""", "it says how to give one");
            end
            tc.verifyEmpty(conn.Log, "nothing was sent");

            % NaT is still "not given", and a zoned time is sent as its instant
            conn.Results("fn_supersede_event") = ClientApiTests.jsonAnswer( ...
                "{""event_id"": """ + id + """, ""retired_tags"": [], ""artifacts"": []}");
            db.supersedeEvent(id, OccurredAt=NaT);
            tc.verifyFalse(contains(conn.Log(end), "occurred_at"));
            db.supersedeEvent(id, OccurredAt=t);
            tc.verifySubstring(conn.Log(end), "2026-07-02T10:00:00");
            tc.verifySubstring(conn.Log(end), "-04:00");
        end

        function presentOnlyReadsArtifactPresent(tc)
            [db, conn] = ClientApiTests.recordingDb();
            db.getArtifacts(PresentOnly=true);
            tc.verifySubstring(conn.Log(1), "FROM lab.artifact_present");
            tc.verifyError(@() db.getArtifacts(PresentOnly=true, ActiveOnly=false), ...
                "CarasLabDB:invalidValue");
            conn.clearLog();
            db.getArtifactDispositions(ArtifactId=ClientApiTests.OutputId, LatestPerFile=true);
            db.getArtifactDispositions(Disposition="moved");
            tc.verifySubstring(conn.Log(1), "FROM lab.artifact_disposition_latest");
            tc.verifySubstring(conn.Log(2), "disposition = 'moved'");
            tc.verifyError(@() db.getArtifactDispositions(Disposition="lost"), "CarasLabDB:invalidValue");
            tc.verifyError(@() db.addArtifactDisposition(ArtifactId="x", Disposition="deleted", ...
                OccurredAt=datetime("now", "TimeZone", "UTC")), "CarasLabDB:invalidValue");
        end
    end

    % =====================================================================
    % Against the scratch database
    % =====================================================================
    methods (Test, TestTags = {'Database'})
        function clientIdsAreTheRowIds(tc)
            db = tc.requireDb();
            fx = tc.Fx;
            w = fx.makeWorld("ids", 0);
            sid = ClientApiTests.newId(fx);
            got = db.addSession(SessionId=sid, SubjectId=w.SubjectId, Label="ids-" + sid, ...
                StorageRootId=fx.RootId, RelativePath="mt/ids/" + sid);
            tc.verifyEqual(got, sid);
            eid = ClientApiTests.newId(fx);
            got = db.addRecordingEvent(EventId=eid, SubjectId=w.SubjectId, SessionId=sid, ...
                OccurredAt=datetime(2026, 11, 1, 9, 0, 0, "TimeZone", "UTC"));
            tc.verifyEqual(got, eid);
            aid = ClientApiTests.newId(fx);
            got = db.addArtifact(ArtifactId=aid, ProducedByEventId=eid, StorageRootId=fx.RootId, ...
                RelativePath="mt/ids/" + sid + "/raw.dat", Checksum=fx.checksum(fx.next()));
            tc.verifyEqual(got, aid);
            T = db.getArtifacts(StorageRootId=fx.RootId, RelativePath="mt/ids/" + sid + "/raw.dat");
            tc.verifyEqual(LabScratchDb.column(T, "artifact_id"), aid);
            T = db.getArtifacts(PathPrefix="mt/ids/" + sid + "/");
            tc.verifyEqual(LabScratchDb.column(T, "artifact_id"), aid);
            T = db.getSessions(StorageRootId=fx.RootId, RelativePath="mt/ids/" + sid);
            tc.verifyEqual(LabScratchDb.column(T, "session_id"), sid);
        end

        function recordEventWritesOnceAndCanBeSentAgain(tc)
            db = tc.requireDb();
            fx = tc.Fx;
            w = fx.makeWorld("rec", 1);
            [args, ids] = ClientApiTests.analysisRecord(fx, w);
            before = fx.counts();
            out = db.recordEvent("analysis", args{:});
            tc.verifyEqual(out.Outcome, "inserted");
            tc.verifyEqual(out.EventId, ids.EventId);
            tc.verifyEqual(out.OutputIds, ids.OutputId);
            after = fx.counts();
            tc.verifyEqual(after.events - before.events, 1);
            tc.verifyEqual(after.artifacts - before.artifacts, 1);
            tc.verifyEqual(after.event_inputs - before.event_inputs, 1);

            % The stored row: digest, parameters as written, the file filed
            % under the event's session, the input edge.
            tc.verifyEqual(string(fx.scalar("SELECT attributes->>'client_digest' FROM lab.event " + ...
                "WHERE event_id = " + LabScratchDb.quote(ids.EventId))), ids.Digest);
            par = string(fx.scalar("SELECT parameters::text FROM lab.analysis_event " + ...
                "WHERE event_id = " + LabScratchDb.quote(ids.EventId)));
            tc.verifySubstring(par, "12345678901234567890", "digits a double would lose");
            tc.verifySubstring(par, "30000.0", "the trailing zero numeric keeps");
            A = db.getArtifacts(ArtifactId=ids.OutputId);
            tc.verifyEqual(LabScratchDb.column(A, "session_id"), w.SessionId);
            tc.verifyEqual(LabScratchDb.column(A, "produced_by_event_id"), ids.EventId);
            I = db.getEventInputs(EventId=ids.EventId);
            tc.verifyEqual(LabScratchDb.column(I, "artifact_id"), w.ArtifactIds(1));

            % Sent again: nothing new.
            again = db.recordEvent("analysis", args{:});
            tc.verifyEqual(again.Outcome, "existing");
            tc.verifyEqual(again.OutputIds, ids.OutputId);
            tc.verifyEqual(fx.counts(), after);

            % The same id for another record: refused, nothing written.
            other = args;
            at = find(cellfun(@(x) isequal(string(x), "Digest"), other(1:2:end)));
            other{2 * at} = string(repmat('1', 1, 64));
            tc.verifyError(@() db.recordEvent("analysis", other{:}), "CarasLabDB:idConflict");
            tc.verifyEqual(fx.counts(), after);
        end

        function eventsWithDetailOfOneTypeInOneRead(tc)
            % getEventsWithDetail against the database: the rows GETEVENTS gives for the type, the
            % columns GETEVENTDETAIL gives, one statement for all of them.
            db = tc.requireDb();
            fx = tc.Fx;
            w = fx.makeWorld("evd");
            at = @(h) datetime(2026, 11, 14, h, 0, 0, "TimeZone", "UTC");
            first = db.addAnalysisEvent(OccurredAt=at(9), SubjectId=w.SubjectId, SessionId=w.SessionId, ...
                PipelineName="kilosort4", CodeVersion="v4.0.1", Status="succeeded", ...
                Parameters=CarasLabDB.jsonText('{"Th": [9, 3], "gain": 0.19500}'));
            second = db.addAnalysisEvent(OccurredAt=at(10), SubjectId=w.SubjectId, SessionId=w.SessionId, ...
                PipelineName="review", Status="succeeded");
            third = db.addAnalysisEvent(OccurredAt=at(11), SubjectId=w.SubjectId, SessionId=w.SessionId, ...
                PipelineName="kilosort4", Status="failed");
            weighing = db.addHusbandryEvent(OccurredAt=at(8), SubjectId=w.SubjectId, Measure="weight", ...
                WeightG=single(71.9));
            col = @(T, name) LabScratchDb.column(T, name);

            T = db.getEventsWithDetail("analysis", SubjectId=w.SubjectId);
            tc.verifyClass(T, "table");
            tc.verifyEqual(col(T, "event_id"), [third; second; first], "newest first");
            tc.verifyEqual(col(T, "pipeline_name"), ["kilosort4"; "review"; "kilosort4"]);
            names = string(T.Properties.VariableNames);
            tc.verifyEqual(names(1:2), ["event_id", "event_type"]);
            tc.verifyTrue(all(ismember(["subject_id", "session_id", "occurred_at", "recorded_by", "attributes", ...
                "pipeline_id", "code_version", "parameters", "status"], names)), "the event's columns and the detail's");
            tc.verifyFalse(any(ismember(["superseded_by", "is_current", "is_retracted"], names)));
            tc.verifyEqual(numel(unique(names)), numel(names), "no column twice");
            D = db.getEventDetail(EventId=first);
            tc.verifyEqual(names, string(D.Properties.VariableNames), "the columns getEventDetail gives");
            tc.verifyEqual(col(T(3, :), "code_version"), col(D, "code_version"));
            tc.verifyEqual(col(T(3, :), "session_id"), w.SessionId);
            tc.verifyEqual(col(T, "event_id"), ...
                col(db.getEvents(EventType="analysis", SubjectId=w.SubjectId), "event_id"), "the rows getEvents gives");

            % Another type has its own columns; the world's recording is one of that type.
            H = db.getEventsWithDetail("husbandry", SubjectId=w.SubjectId);
            tc.verifyEqual(col(H, "event_id"), weighing);
            tc.verifyEqual(col(H, "measure"), "weight");
            tc.verifyEqual(col(db.getEventsWithDetail("recording", SubjectId=w.SubjectId), "event_id"), w.EventId);
            tc.verifyEqual(double(db.getEventsWithDetail("recording", SubjectId=w.SubjectId).n_channels(1)), 32);
            tc.verifyEqual(height(db.getEventsWithDetail("surgery", SubjectId=w.SubjectId)), 0);

            % The filters, the limit and the order are getEvents'.
            tc.verifyEqual(col(db.getEventsWithDetail("analysis", SessionId=w.SessionId), "event_id"), ...
                [third; second; first]);
            tc.verifyEqual(col(db.getEventsWithDetail("analysis", EventId=second), "event_id"), second);
            tc.verifyEqual(height(db.getEventsWithDetail("recording", EventId=second)), 0, "an event of another type");
            tc.verifyEqual(col(db.getEventsWithDetail("analysis", SubjectId=w.SubjectId, Limit=2), "event_id"), ...
                [third; second]);
            tc.verifyEqual(height(db.getEventsWithDetail("analysis", SubjectId="MT-nobody-" + w.Key)), 0);

            % Tags: the events' own.
            topic = "topic:evd_" + fx.next();
            db.addTag("event", first, ["qc:pass", topic]);
            db.addTag("event", third, topic);
            db.addTag("event", w.EventId, topic);
            tagged = @(varargin) col(db.getEventsWithDetail("analysis", "SubjectId", w.SubjectId, varargin{:}), "event_id");
            tc.verifyEqual(tagged("Tags", topic), [third; first]);
            tc.verifyEqual(tagged("Tags", [topic, "qc:pass"]), first);
            tc.verifyEqual(tagged("NotTags", topic), second);
            tc.verifyEmpty(tagged("AnyTags", "qc:*", "NotTags", topic));
            tc.verifyError(@() db.getEventsWithDetail("analysis", NotTags="qc:fial"), "CarasLabDB:tagFilterProblem");

            % A correction: the active rows, or every version with what became of it.
            corrected = db.supersedeEvent(first, DetailOverrides=struct("code_version", "v4.0.2"));
            tc.verifyEqual(tagged(), [third; second; corrected]);
            A = db.getEventsWithDetail("analysis", SubjectId=w.SubjectId, ActiveOnly=false);
            tc.verifyTrue(all(ismember(["superseded_by", "is_current", "is_retracted"], ...
                string(A.Properties.VariableNames))));
            tc.verifyEqual(sort(col(A, "event_id")), sort([first; second; third; corrected]));
            old = A(col(A, "event_id") == first, :);
            tc.verifyEqual(col(old, "superseded_by"), corrected);
            tc.verifyFalse(logical(old.is_current(1)));
            tc.verifyEqual(col(old, "code_version"), "v4.0.1", "the version as it was recorded");
            new = A(col(A, "event_id") == corrected, :);
            tc.verifyTrue(logical(new.is_current(1)));
            tc.verifyEqual(col(new, "code_version"), "v4.0.2");
            db.retractEvent(second, "entered in error");
            tc.verifyEqual(tagged(), [third; corrected]);
            A = db.getEventsWithDetail("analysis", SubjectId=w.SubjectId, ActiveOnly=false);
            tc.verifyTrue(logical(A.is_retracted(col(A, "event_id") == second)));

            % What is stored, as the text the database prints: the read changed nothing.
            tc.verifyEqual(string(fx.scalar("SELECT parameters::text FROM lab.analysis_event WHERE event_id = " + ...
                LabScratchDb.quote(first))), "{""Th"": [9, 3], ""gain"": 0.19500}");
            tc.verifyEqual(string(fx.scalar("SELECT weight_g::text FROM lab.husbandry_event WHERE event_id = " + ...
                LabScratchDb.quote(weighing))), "71.9");
            tc.verifyError(@() db.getEventsWithDetail("analysis_event"), "CarasLabDB:unknownEventType");
        end

        function recordEventOfWorkAnotherRecordRecorded(tc)
            % Two records of one piece of work, each under an id of its own, are one event: the
            % second writes nothing and is told the first one's event and what that event lacks.
            db = tc.requireDb();
            fx = tc.Fx;
            w = fx.makeWorld("work", 2);
            work = "mtest:" + w.Key + ":2026-11-14T14:00:00.000+00:00";
            [args, ids] = ClientApiTests.analysisRecord(fx, w);
            args = [args, {"WorkKey", work, "Attributes", struct("client", "first")}];
            out = db.recordEvent("analysis", args{:});
            tc.verifyEqual(out.Outcome, "inserted");
            tc.verifyEqual(out.EventId, ids.EventId);
            tc.verifyEqual(string(fx.scalar("SELECT attributes->>'work_key' FROM lab.event " + ...
                "WHERE event_id = " + LabScratchDb.quote(ids.EventId))), work, "the event keeps the key of its work");

            % The second record: the first one's file (with a row it says it replaced), a file the
            % first did not name, and an input the first event has no edge to.
            [args2, ids2] = ClientApiTests.analysisRecord(fx, w, Path=ids.Path, Checksum=ids.Checksum, ...
                InputId=w.ArtifactIds(2), Replaces=w.ArtifactIds(1));
            at = 2 * find(cellfun(@(x) isequal(string(x), "Outputs"), args2(1:2:end)));
            extra = args2{at};
            extra.artifact_id = ClientApiTests.newId(fx);
            extra.relative_path = "mt/" + w.Key + "/info-" + fx.next() + ".tsv";
            extra.checksum = string(fx.checksum(fx.next()));
            extra.replaces = [];   % it took no file's place
            args2{at} = [args2{at}, extra];
            args2 = [args2, {"WorkKey", work, "Attributes", struct("client", "second"), "Notes", "found afterwards"}];
            before = fx.counts();
            second = db.recordEvent("analysis", args2{:});
            tc.verifyEqual(second.Outcome, "same_work");
            tc.verifyEqual(second.EventId, ids.EventId, "the event that records the work");
            tc.verifyEqual(second.OutputIds, [ids.OutputId; ""], "the row of the file that is there; none for the other");
            tc.verifyEqual(second.Unchanged, [true; false]);
            tc.verifyEqual(second.SkippedInputs, w.ArtifactIds(2), "the input that event has no edge to");
            tc.verifyEqual(second.SkippedReplaces, w.ArtifactIds(1), "the replacement nobody recorded");
            tc.verifyEqual(fx.counts(), before, "nothing was written");
            tc.verifyEmpty(db.getEvents(EventId=ids2.EventId, ActiveOnly=false), "no second event");
            tc.verifyEqual(string(fx.scalar("SELECT attributes->>'client' FROM lab.event " + ...
                "WHERE event_id = " + LabScratchDb.quote(ids.EventId))), "first", "the first record stands");
            tc.verifyEqual(db.recordEvent("analysis", args2{:}), second, "the same answer every time");
            tc.verifyEqual(db.recordEvent("analysis", args{:}).Outcome, "existing", ...
                "the first record, sent again, is its own event");

            % The key is per type of event.
            behavior = db.recordEvent("behavior", EventId=ClientApiTests.newId(fx), Digest=string(fx.checksum(fx.next())), ...
                OccurredAt=datetime(2026, 11, 14, 10, 0, 0, "TimeZone", "UTC"), SubjectId=w.SubjectId, WorkKey=work);
            tc.verifyEqual(behavior.Outcome, "inserted");

            % A record of the work that names another session is refused, with the reason.
            elsewhere = db.addSession(SubjectId=w.SubjectId, Label="sess2-" + w.Key, ...
                StorageRootId=fx.RootId, RelativePath="mt/" + w.Key + "-2");
            other = args2;
            at = 2 * find(cellfun(@(x) isequal(string(x), "SessionId"), other(1:2:end)));
            other{at} = elsewhere;
            before = fx.counts();
            err = ClientApiTests.caught(@() db.recordEvent("analysis", other{:}));
            tc.assertNotEmpty(err, "a record of the work that names another session");
            tc.verifyEqual(string(err.identifier), "CarasLabDB:workConflict");
            tc.verifySubstring(string(err.message), "the work is recorded already as event " + ids.EventId + ...
                ", and this record cannot join it: that event is of session " + w.SessionId + ...
                ", this record of session " + elsewhere);
            tc.verifyEqual(fx.counts(), before, "nothing was written");

            % A correction of the event is still that work; a retraction refuses it.
            corrected = string(db.supersedeEvent(ids.EventId));
            again = db.recordEvent("analysis", args2{:});
            tc.verifyEqual(again.Outcome, "same_work");
            tc.verifyEqual(again.EventId, corrected, "the version in force");
            tc.verifyNotEqual(again.OutputIds(1), "", "the file's row in force");
            tc.verifyEqual(again.OutputIds(2), "");
            db.retractEvent(corrected, "ClientApiTests: entered in error");
            err = ClientApiTests.caught(@() db.recordEvent("analysis", args2{:}));
            tc.assertNotEmpty(err, "a record of work whose event was retracted");
            tc.verifyEqual(string(err.identifier), "CarasLabDB:workConflict");
            tc.verifySubstring(string(err.message), "that event was retracted");
            tc.verifyEmpty(db.getEvents(EventId=ids2.EventId, ActiveOnly=false), "and nothing of it was written");
        end

        function recordEventReusesARegisteredFile(tc)
            db = tc.requireDb();
            fx = tc.Fx;
            w = fx.makeWorld("same", 1);
            [args, ids] = ClientApiTests.analysisRecord(fx, w);
            db.recordEvent("analysis", args{:});
            % A second run that wrote the same bytes to the same path.
            [args2, ids2] = ClientApiTests.analysisRecord(fx, w, Path=ids.Path, Checksum=ids.Checksum);
            before = fx.counts();
            out = db.recordEvent("analysis", args2{:});
            tc.verifyEqual(out.Unchanged, true);
            tc.verifyEqual(out.OutputIds, ids.OutputId, "the existing row describes the file");
            after = fx.counts();
            tc.verifyEqual(after.events - before.events, 1);
            tc.verifyEqual(after.artifacts, before.artifacts, "no second row for the same file");
            listed = string(fx.scalar("SELECT attributes->'unchanged_outputs'->>0 FROM lab.event " + ...
                "WHERE event_id = " + LabScratchDb.quote(ids2.EventId)));
            tc.verifyEqual(listed, ids.OutputId);
        end

        function missingInputsCanBeAddedLater(tc)
            db = tc.requireDb();
            fx = tc.Fx;
            w = fx.makeWorld("late", 0);
            later = ClientApiTests.newId(fx);
            [args, ids] = ClientApiTests.analysisRecord(fx, w, InputId=later);
            tc.verifyError(@() db.recordEvent("analysis", args{:}), ?MException, ...
                "an input the database does not have is an error by default");
            tc.verifyEmpty(db.getEvents(EventId=ids.EventId), "and nothing was written");
            out = db.recordEvent("analysis", args{:}, MissingInputs="skip");
            tc.verifyEqual(out.SkippedInputs, later);
            tc.verifyEmpty(db.getEventInputs(EventId=ids.EventId));
            % Sent again (the answer to the first send was lost): the input is
            % still left out, and said to be, so the caller can add it later.
            again = db.recordEvent("analysis", args{:}, MissingInputs="skip");
            tc.verifyEqual(again.Outcome, "existing");
            tc.verifyEqual(again.SkippedInputs, later);

            eid = fx.addEvent(w);
            db.addArtifact(ArtifactId=later, ProducedByEventId=eid, StorageRootId=fx.RootId, ...
                RelativePath="mt/" + w.Key + "/late.dat", Checksum=fx.checksum(fx.next()));
            tc.verifyTrue(db.addEventInput(EventId=ids.EventId, ArtifactId=later, IfExists="skip"));
            tc.verifyFalse(db.addEventInput(EventId=ids.EventId, ArtifactId=later, IfExists="skip"));
            tc.verifyEqual(LabScratchDb.column(db.getEventInputs(EventId=ids.EventId), "artifact_id"), later);
            done = db.recordEvent("analysis", args{:}, MissingInputs="skip");
            tc.verifyEmpty(done.SkippedInputs, "the edge is there now");
        end

        function recordEventFindsAFileByThePathTheDatabaseWrites(tc)
            % A path is compared as lab.fn_normalized_path writes it; a file
            % whose only row was withdrawn is refused; values keyed by column
            % are held to the column's kind.
            db = tc.requireDb();
            fx = tc.Fx;
            w = fx.makeWorld("spell", 1);
            path = "mt/" + w.Key + "/spelt/out.mat";
            [args, ids] = ClientApiTests.analysisRecord(fx, w, Path=strrep(path, "/", "\"));
            db.recordEvent("analysis", args{:});
            tc.verifyEqual(LabScratchDb.column(db.getArtifacts(ArtifactId=ids.OutputId), "relative_path"), path);
            again = db.recordEvent("analysis", args{:});
            tc.verifyEqual(again.OutputIds, ids.OutputId, "found under the path as given");
            [args2, ~] = ClientApiTests.analysisRecord(fx, w, Path=path + "/", Checksum=ids.Checksum);
            out = db.recordEvent("analysis", args2{:});
            tc.verifyEqual(out.OutputIds, ids.OutputId);
            tc.verifyTrue(out.Unchanged, "the same file, spelt another way");
            tc.verifyEqual(LabScratchDb.column(db.getArtifacts(StorageRootId=fx.RootId, ...
                RelativePath=strrep(path, "/", "\")), "artifact_id"), ids.OutputId);

            db.retractArtifact(ids.OutputId, "a bad run");
            [args3, ~] = ClientApiTests.analysisRecord(fx, w, Path=path, Checksum=ids.Checksum);
            before = fx.counts();
            tc.verifyError(@() db.recordEvent("analysis", args3{:}), "CarasLabDB:fileWithdrawn");
            tc.verifyEqual(fx.counts(), before, "nothing written for a withdrawn file");

            aid = w.ArtifactIds(1);
            stored = LabScratchDb.column(db.getArtifacts(ArtifactId=aid), "relative_path");
            t = datetime(2026, 11, 3, 9, 0, 0, "TimeZone", "UTC");
            tc.verifyError(@() db.recordArtifactMove(aid, StorageRootId=fx.RootId, ...
                RelativePath=strrep(stored, "/", "\"), OccurredAt=t), "CarasLabDB:invalidValue", ...
                "the path it has, spelt another way, is not a move");
            tc.verifyError(@() db.supersedeArtifact(aid, Overrides=struct("size_bytes", 10.5)), ...
                "CarasLabDB:invalidValue", "a size is a whole number");
            tc.verifyError(@() db.supersedeEvent(ids.EventId, ...
                EventOverrides=struct("occurred_at", "2026-11-14 09:30")), "CarasLabDB:invalidValue", ...
                "text is not an instant");
            tc.verifyEqual(fx.counts(), before, "nothing written");
        end

        function recordEventIsAllOrNothing(tc)
            % An output under a storage root that does not exist fails the
            % foreign key after the event was inserted: nothing remains.
            db = tc.requireDb();
            fx = tc.Fx;
            w = fx.makeWorld("atomic", 1);
            [args, ids] = ClientApiTests.analysisRecord(fx, w, RootId=32000);
            before = fx.counts();
            tc.verifyError(@() db.recordEvent("analysis", args{:}), ?MException);
            tc.verifyEqual(fx.counts(), before);
            tc.verifyEmpty(db.getEvents(EventId=ids.EventId, ActiveOnly=false));
        end

        function theOverridesOfACorrectionAreStoredAsGiven(tc)
            % What an override stores, against the database: the value as given, NULL for no value,
            % the caller's own event id; what the database sets itself, a name that is no column and a
            % value its column does not take are refused together, with nothing written.
            db = tc.requireDb();
            fx = tc.Fx;
            w = fx.makeWorld("ovr", 1);
            minted = ClientApiTests.newId(fx);
            newE = db.supersedeEvent(w.EventId, EventOverrides=struct("event_id", minted, ...
                "attributes", '{"gain": 0.19500}'), DetailOverrides=struct("sample_rate_hz", single(24414.06), ...
                "duration_s", NaN, "hardware_config", struct("third", 1/3)));
            tc.verifyEqual(newE, minted);
            tc.verifyEqual(string(fx.scalar("SELECT concat_ws('|', e.attributes, d.sample_rate_hz, " + ...
                "d.duration_s IS NULL, d.hardware_config) FROM lab.event e JOIN lab.recording_event d USING (event_id) " + ...
                "WHERE e.event_id = " + LabScratchDb.quote(minted))), ...
                "{""gain"": 0.19500}|24414.06|t|{""third"": 0.3333333333333333}");
            before = fx.counts();
            err = [];
            try
                db.supersedeEvent(newE, EventOverrides=struct("note", "x"), ...
                    DetailOverrides=struct("probe", 1, "probe_id", "x"));
            catch err
            end
            tc.assertNotEmpty(err);
            tc.verifyEqual(string(err.identifier), "CarasLabDB:invalidValue");
            for name = ["event.note:", "detail.probe:", "detail.probe_id:"]
                tc.verifySubstring(string(err.message), name);
            end
            tc.verifyError(@() db.supersedeEvent(newE, EventOverrides=struct("recorded_login", "x")), ...
                "CarasLabDB:invalidValue", "stamped by the database");
            tc.verifyError(@() db.supersedeEvent(newE, DetailOverrides=struct("hardware_config", "not JSON")), ...
                "CarasLabDB:invalidValue");
            nobody = ClientApiTests.newId(fx);
            tc.verifyError(@() db.supersedeEvent(nobody), "CarasLabDB:eventNotFound");
            tc.verifyError(@() db.supersedeArtifact(nobody), "CarasLabDB:artifactNotFound");
            tc.verifyError(@() db.recordArtifactCopy(nobody, StorageRootId=fx.RootId, RelativePath="mt/x.dat"), ...
                "CarasLabDB:artifactNotFound");
            t = datetime(2026, 11, 3, 9, 0, 0, "TimeZone", "UTC");
            tc.verifyError(@() db.addRecordingEvent(OccurredAt=t, SubjectId=w.SubjectId, SessionId=w.SessionId, ...
                Supersedes=nobody), "CarasLabDB:eventNotFound");
            tc.verifyError(@() db.supersedeEvent(w.EventId), ?MException, "corrected already");
            tc.verifyEqual(fx.counts(), before, "nothing written");
        end

        function dispositionsSayWhereAFileIs(tc)
            db = tc.requireDb();
            fx = tc.Fx;
            w = fx.makeWorld("disp", 1);
            aid = w.ArtifactIds(1);
            t = datetime(2026, 11, 2, 9, 0, 0, "TimeZone", "UTC");
            tc.verifyNumElements(LabScratchDb.column(db.getArtifacts(ArtifactId=aid, PresentOnly=true), ...
                "artifact_id"), 1);
            id = db.addArtifactDisposition(ArtifactId=aid, Disposition="deleted", OccurredAt=t, ...
                Note="cleaned up");
            tc.verifyGreaterThan(id, 0);
            tc.verifyEmpty(db.getArtifacts(ArtifactId=aid, PresentOnly=true), "a deleted file is not present");
            tc.verifyNumElements(LabScratchDb.column(db.getArtifacts(ArtifactId=aid), "artifact_id"), 1, ...
                "its row is still active");
            L = db.getArtifactDispositions(ArtifactId=aid, LatestPerFile=true);
            tc.verifyEqual(LabScratchDb.column(L, "disposition"), "deleted");
            tc.verifyError(@() db.addArtifactDisposition(ArtifactId=aid, Disposition="deleted", ...
                OccurredAt=t), ?MException, "a file already gone cannot be deleted again");
            db.addArtifactDisposition(ArtifactId=aid, Disposition="restored", OccurredAt=t + days(1));
            tc.verifyNumElements(LabScratchDb.column(db.getArtifacts(ArtifactId=aid, PresentOnly=true), ...
                "artifact_id"), 1, "restored: present again");
            T = db.getArtifactDispositions(ArtifactId=aid);
            tc.verifyEqual(LabScratchDb.column(T, "disposition"), ["restored"; "deleted"], "newest first");
            % When a disposition happened reads back as the instant written. The shared client
            % tells which of two versions of a file is the newer by it (labclient.Sync.replaceFile,
            % whenOf), reading a time that comes back with no zone as this computer's, which is
            % the zone the class gives the session.
            at = T.occurred_at(1);
            tc.assertClass(at, "datetime", "occurred_at comes back as a datetime");
            if isempty(at.TimeZone); at.TimeZone = "local"; end
            tc.verifyTrue(at == t + days(1), "the instant that was written: " + string(at));
        end

        function moveRecordsTheFileAtItsNewPlace(tc)
            % recordArtifactMove: the new row (copied from the old one), the
            % check made of it and the 'moved' disposition, in one
            % transaction; a row already registered there is used; a wrong
            % checksum, the same path, or a file already gone write nothing.
            db = tc.requireDb();
            fx = tc.Fx;
            w = fx.makeWorld("move", 2);
            aid = w.ArtifactIds(1);
            chk = LabScratchDb.column(db.getArtifacts(ArtifactId=aid), "checksum");
            db.addTag("artifact", aid, ["pilot", "stage:raw"]);
            depth = "move depth " + w.Key;
            db.setVariable("artifact", aid, depth, 1350.5, Units="um");
            t = datetime(2026, 11, 3, 9, 0, 0, "TimeZone", "UTC");
            newRel = "mt/" + w.Key + "/archive/f.dat";
            before = fx.counts();
            tc.verifyError(@() db.recordArtifactMove(aid, StorageRootId=fx.RootId, RelativePath=newRel, ...
                OccurredAt=t, ObservedChecksum=fx.checksum(fx.next()), VerifiedAt=t), ...
                "CarasLabDB:checksumMismatch");
            tc.verifyError(@() db.recordArtifactMove(aid, StorageRootId=fx.RootId, ...
                RelativePath=LabScratchDb.column(db.getArtifacts(ArtifactId=aid), "relative_path"), ...
                OccurredAt=t), "CarasLabDB:invalidValue", "a move is to another path");
            tc.verifyEqual(fx.counts(), before, "nothing written");

            out = db.recordArtifactMove(aid, StorageRootId=fx.RootId, RelativePath=newRel, ...
                OccurredAt=t, ObservedChecksum=upper(chk), VerifiedAt=t + hours(1), ...
                Note="found by its checksum");
            tc.verifyTrue(out.Registered);
            tc.verifyEqual(fx.counts().artifacts - before.artifacts, 1);
            S = db.getArtifacts(ArtifactId=out.SuccessorArtifactId, PresentOnly=true);
            tc.assertEqual(height(S), 1);
            tc.verifyEqual(LabScratchDb.column(S, "relative_path"), newRel);
            tc.verifyEqual(LabScratchDb.column(S, "checksum"), chk);
            tc.verifyEqual(LabScratchDb.column(S, "produced_by_event_id"), w.EventId);
            tc.verifyEqual(LabScratchDb.column(S, "role"), "raw");
            tc.verifyEqual(LabScratchDb.column(S, "subject_id"), w.SubjectId);
            tc.verifyEqual(LabScratchDb.column(S, "session_id"), w.SessionId);
            tc.verifyTrue(ismissing(string(S.supersedes(1))) || string(S.supersedes(1)) == "", ...
                "the new row is not a correction of the old one");
            tc.verifyEmpty(db.getArtifacts(ArtifactId=aid, PresentOnly=true), "the old file is not present");
            tc.verifyNumElements(LabScratchDb.column(db.getArtifacts(ArtifactId=aid), "artifact_id"), 1, ...
                "the old row is still active");
            L = db.getArtifactDispositions(ArtifactId=aid);
            tc.verifyEqual(LabScratchDb.column(L, "disposition"), "moved");
            tc.verifyEqual(LabScratchDb.column(L, "successor_artifact_id"), out.SuccessorArtifactId);
            tc.verifyEqual(LabScratchDb.column(L, "note"), "found by its checksum");
            V = db.getArtifactVerifications(ArtifactId=out.SuccessorArtifactId);
            tc.verifyEqual(LabScratchDb.column(V, "status"), "ok");
            tc.verifyEqual(LabScratchDb.column(V, "observed_checksum"), chk);
            tc.verifyEqual(double(V.verification_id(1)), out.VerificationId);
            % The tags and the variables follow the file; the old row keeps its own.
            tc.verifyEqual(sort(LabScratchDb.column(db.getEntityTags("artifact", out.SuccessorArtifactId), ...
                "tag")), ["stage:raw"; "tag:pilot"]);
            tc.verifyEqual(out.TagsCarried, ["stage:raw", "tag:pilot"]);
            tc.verifyEqual(out.VariablesCarried, 1);
            tc.verifyEmpty(out.NotCarried);
            tc.verifyEqual(sort(LabScratchDb.column(db.getEntityTags("artifact", aid), "tag")), ...
                ["stage:raw"; "tag:pilot"]);
            C = db.getVariables("artifact", out.SuccessorArtifactId);
            O = db.getVariables("artifact", aid);
            tc.verifyEqual(LabScratchDb.column(C, "value"), "1350.5");
            tc.verifyEqual(LabScratchDb.column(C, "note"), "carried forward from " + aid);
            tc.verifyEqual(LabScratchDb.column(C, "set_by"), LabScratchDb.column(O, "set_by"));
            tc.verifyEqual(string(fx.scalar("SELECT (n.set_at = o.set_at)::text FROM lab.variable_current n, " + ...
                "lab.variable_current o WHERE n.entity_id = " + LabScratchDb.quote(out.SuccessorArtifactId) + ...
                " AND o.entity_id = " + LabScratchDb.quote(aid))), "true", "the value keeps when it was set");

            before = fx.counts();
            tc.verifyError(@() db.recordArtifactMove(aid, StorageRootId=fx.RootId, ...
                RelativePath="mt/" + w.Key + "/elsewhere.dat", OccurredAt=t), ?MException, ...
                "a file recorded as moved cannot move again");
            tc.verifyEqual(fx.counts(), before, "the new row of the refused move was rolled back");

            % The bytes are registered at the new path already: that row is used.
            a2 = w.ArtifactIds(2);
            chk2 = LabScratchDb.column(db.getArtifacts(ArtifactId=a2), "checksum");
            copyRel = "mt/" + w.Key + "/copy2.dat";
            there = db.addArtifact(ProducedByEventId=w.EventId, StorageRootId=fx.RootId, ...
                RelativePath=copyRel, Checksum=chk2, SubjectId=w.SubjectId, SessionId=w.SessionId);
            out2 = db.recordArtifactMove(a2, StorageRootId=fx.RootId, RelativePath=copyRel, OccurredAt=t);
            tc.verifyFalse(out2.Registered);
            tc.verifyEqual(out2.SuccessorArtifactId, there);
            tc.verifyTrue(isnan(out2.VerificationId), "no checksum given: no check recorded");
        end

        function copyRecordsTheCopyAndItsSource(tc)
            % recordArtifactCopy: the copy's row (copied from the source, as
            % stored), the check made of it and the lab.artifact_copy record,
            % in one transaction; the source and its file stay as they are; a
            % row already registered there is used; a wrong checksum, the
            % source's own place, or a file that already has a source write
            % nothing. markArtifactCopy records two registered files.
            db = tc.requireDb();
            fx = tc.Fx;
            w = fx.makeWorld("copy", 1);
            aid = w.ArtifactIds(1);
            chk = LabScratchDb.column(db.getArtifacts(ArtifactId=aid), "checksum");
            db.addTag("artifact", aid, ["pilot", "stage:raw"]);
            side = "copy side " + w.Key;
            db.setVariable("artifact", aid, side, "left");
            t = datetime(2026, 11, 3, 9, 0, 0, "TimeZone", "UTC");
            newRel = "mt/" + w.Key + "/backup/f.dat";
            before = fx.counts();
            tc.verifyError(@() db.recordArtifactCopy(aid, StorageRootId=fx.RootId, RelativePath=newRel, ...
                ObservedChecksum=fx.checksum(fx.next()), VerifiedAt=t), "CarasLabDB:checksumMismatch");
            tc.verifyError(@() db.recordArtifactCopy(aid, StorageRootId=fx.RootId, ...
                RelativePath=LabScratchDb.column(db.getArtifacts(ArtifactId=aid), "relative_path")), ...
                "CarasLabDB:invalidValue", "a copy is at another path");
            tc.verifyEqual(fx.counts(), before, "nothing written");

            out = db.recordArtifactCopy(aid, StorageRootId=fx.RootId, RelativePath=newRel, ...
                ObservedChecksum=upper(chk), VerifiedAt=t + hours(1), Note="backup");
            tc.verifyTrue(out.Registered);
            tc.verifyEqual(fx.counts().artifacts - before.artifacts, 1);
            S = db.getArtifacts(ArtifactId=out.CopyArtifactId, PresentOnly=true);
            tc.assertEqual(height(S), 1);
            tc.verifyEqual(LabScratchDb.column(S, "relative_path"), newRel);
            tc.verifyEqual(LabScratchDb.column(S, "checksum"), chk);
            tc.verifyEqual(LabScratchDb.column(S, "produced_by_event_id"), w.EventId);
            tc.verifyEqual(LabScratchDb.column(S, "role"), "raw");
            tc.verifyEqual(LabScratchDb.column(S, "subject_id"), w.SubjectId);
            tc.verifyEqual(LabScratchDb.column(S, "session_id"), w.SessionId);
            tc.verifyTrue(ismissing(string(S.supersedes(1))) || string(S.supersedes(1)) == "", ...
                "the copy's row is not a correction of the source");
            tc.verifyNumElements(LabScratchDb.column(db.getArtifacts(ArtifactId=aid, PresentOnly=true), ...
                "artifact_id"), 1, "the source's file is still present");
            tc.verifyEmpty(db.getArtifactDispositions(ArtifactId=aid), "a copy disposes of nothing");
            V = db.getArtifactVerifications(ArtifactId=out.CopyArtifactId);
            tc.verifyEqual(LabScratchDb.column(V, "status"), "ok");
            tc.verifyEqual(LabScratchDb.column(V, "observed_checksum"), chk);
            tc.verifyEqual(double(V.verification_id(1)), out.VerificationId);
            C = db.getArtifactCopies(ArtifactId=out.CopyArtifactId);
            tc.assertEqual(height(C), 1);
            tc.verifyEqual(double(C.copy_id(1)), out.CopyId);
            tc.verifyEqual(LabScratchDb.column(C, "source_artifact_id"), aid);
            tc.verifyEqual(LabScratchDb.column(C, "note"), "backup");
            tc.verifyEqual(LabScratchDb.column(db.getArtifactCopies(SourceArtifactId=aid), "artifact_id"), ...
                out.CopyArtifactId);
            E = db.getProvenanceEdges(FromId=out.CopyArtifactId, EdgeType="copy_of");
            tc.verifyEqual(LabScratchDb.column(E, "to_id"), aid, "a copy_of edge from the copy to its source");
            tc.verifyEqual(out.TagsCarried, ["stage:raw", "tag:pilot"]);
            tc.verifyEqual(out.VariablesCarried, 1);
            tc.verifyEqual(LabScratchDb.column(db.getVariables("artifact", out.CopyArtifactId), "value"), "left");

            % The bytes are registered at the new path already: that row is used.
            otherRel = "mt/" + w.Key + "/mirror/f.dat";
            there = db.addArtifact(ProducedByEventId=w.EventId, StorageRootId=fx.RootId, ...
                RelativePath=otherRel, Checksum=chk, SubjectId=w.SubjectId, SessionId=w.SessionId);
            db.addTag("artifact", there, "stage:sorted");
            db.setVariable("artifact", there, side, "right");
            out2 = tc.verifyWarning(@() db.recordArtifactCopy(aid, StorageRootId=fx.RootId, ...
                RelativePath=otherRel), "CarasLabDB:notCarried", "nothing of the row there is overwritten");
            tc.verifyEqual(out2.TagsCarried, "tag:pilot");
            tc.verifyEqual(out2.NotCarried, [ ...
                "tag stage:raw: the row at the new place has stage:sorted in that single-valued namespace"; ...
                "variable " + lower(side) + ": the row at the new place has right (kept), not left"]);
            tc.verifyEqual(sort(LabScratchDb.column(db.getEntityTags("artifact", there), "tag")), ...
                ["stage:sorted"; "tag:pilot"]);
            tc.verifyEqual(LabScratchDb.column(db.getVariables("artifact", there), "value"), "right");
            tc.verifyFalse(out2.Registered);
            tc.verifyEqual(out2.CopyArtifactId, there);
            tc.verifyTrue(isnan(out2.VerificationId), "no checksum given: no check recorded");

            % A file that already has a source: the database refuses, nothing is written.
            before = fx.counts();
            tc.verifyError(@() db.recordArtifactCopy(out.CopyArtifactId, StorageRootId=fx.RootId, ...
                RelativePath=otherRel), ?MException, "a file is a copy of one file");
            tc.verifyEqual(fx.counts(), before);
            tc.verifyNumElements(LabScratchDb.column(db.getArtifactCopies(ArtifactId=there), "copy_id"), 1);

            % markArtifactCopy: two registered files; a chain back to its start is refused.
            chainRel = "mt/" + w.Key + "/chain/f.dat";
            third = db.addArtifact(ProducedByEventId=w.EventId, StorageRootId=fx.RootId, ...
                RelativePath=chainRel, Checksum=chk, SubjectId=w.SubjectId, SessionId=w.SessionId);
            id = db.markArtifactCopy(third, SourceArtifactId=out.CopyArtifactId, Note="chain");
            tc.verifyEqual(double(LabScratchDb.column(db.getArtifactCopies(ArtifactId=third), "copy_id")), id);
            tc.verifyError(@() db.markArtifactCopy(aid, SourceArtifactId=third), ?MException, ...
                "a chain of copies back to its start");
        end

        function verificationsByFileFollowACorrection(tc)
            % A check recorded against a row is a check of its file: the
            % row that corrects it shares it (ByFile=true), its own rows do not.
            db = tc.requireDb();
            fx = tc.Fx;
            w = fx.makeWorld("vbyfile", 1);
            aid = w.ArtifactIds(1);
            first = db.addArtifactVerification(ArtifactId=aid, Status="missing");
            fixed = db.supersedeArtifact(aid, Overrides=struct("format", "bin"));
            tc.verifyEmpty(db.getArtifactVerifications(ArtifactId=fixed));
            % The same result again, through the row that corrects it: a
            % repeat of the result's row, counted, not a new row.
            tc.verifyEqual(db.addArtifactVerification(ArtifactId=fixed, Status="missing"), first);
            V = db.getArtifactVerifications(ArtifactId=fixed, ByFile=true);
            tc.verifyEqual(LabScratchDb.column(V, "artifact_id"), aid);
            tc.verifyEqual(LabScratchDb.column(V, "status"), "missing");
            tc.verifyEqual(double(LabScratchDb.column(V, "n_checks")), 2);
            other = fx.makeWorld("vbyfile", 1);
            db.addArtifactVerification(ArtifactId=other.ArtifactIds(1), Status="ok");
            tc.verifyNumElements(LabScratchDb.column(db.getArtifactVerifications(ArtifactId=fixed, ...
                ByFile=true), "verification_id"), 1, "another file's checks are not listed");
        end

        function recordEventHusbandryWritesOnceAndFeedsTheSubjectView(tc)
            % A weight, as the behavior rig records it: for a subject, no session; sent twice, written once.
            db = tc.requireDb();
            fx = tc.Fx;
            w = fx.makeWorld("hb", 1);
            eid = ClientApiTests.newId(fx);
            digest = string(fx.checksum(fx.next()));
            t = datetime(2026, 11, 14, 9, 0, 0, "TimeZone", "UTC");
            args = {"EventId", eid, "Digest", digest, "OccurredAt", t, "SubjectId", w.SubjectId, ...
                "Detail", struct("measure", "weight", "weight_g", 23.75, "health_status", "ok")};
            before = fx.counts();
            out = db.recordEvent("husbandry", args{:});
            tc.verifyEqual(out.Outcome, "inserted");
            tc.verifyEqual(fx.counts().events - before.events, 1);
            again = db.recordEvent("husbandry", args{:});
            tc.verifyEqual(again.Outcome, "existing");
            tc.verifyEqual(fx.counts().events - before.events, 1, "sent again: written once");
            other = args; other{4} = string(repmat('2', 1, 64));
            tc.verifyError(@() db.recordEvent("husbandry", other{:}), "CarasLabDB:idConflict");
            E = db.getEvents(EventId=eid);
            tc.verifyEqual(LabScratchDb.column(E, "subject_id"), w.SubjectId);
            tc.verifyTrue(ismissing(string(E.session_id(1))) || string(E.session_id(1)) == "", "no session");
            tc.verifyEqual(double(fx.scalar("SELECT weight_g FROM lab.husbandry_event WHERE event_id = " + ...
                LabScratchDb.quote(eid))), 23.75);
            S = db.getSubjectCurrent(SubjectId=w.SubjectId);
            tc.verifyEqual(double(S.latest_weight_g(1)), 23.75, "the subject's latest weight");
            tc.verifyError(@() db.recordEvent("husbandry", "EventId", ClientApiTests.newId(fx), ...
                "Digest", digest, "OccurredAt", t, "Detail", struct("measure", "weight")), ?MException, ...
                "a husbandry event with no subject is an entry error");
        end

        function recordEventRecordsReplacedAndRestoredFiles(tc)
            % v1 at a path; v2 overwrites it (replaces v1); v3 writes v1's
            % bytes again (replaces v2): v1's row is reused and restored.
            db = tc.requireDb();
            fx = tc.Fx;
            w = fx.makeWorld("rr", 1);
            [a1, v1] = ClientApiTests.analysisRecord(fx, w);
            db.recordEvent("analysis", a1{:});
            [a2, v2] = ClientApiTests.analysisRecord(fx, w, Path=v1.Path, Replaces=v1.OutputId);
            db.recordEvent("analysis", a2{:});
            present = @() LabScratchDb.column(db.getArtifacts(RelativePath=v1.Path, ...
                StorageRootId=fx.RootId, PresentOnly=true), "artifact_id");
            tc.verifyEqual(present(), v2.OutputId, "v2 is at the path; v1 was replaced");
            tc.verifyEqual(LabScratchDb.column(db.getArtifactDispositions(ArtifactId=v1.OutputId), ...
                "successor_artifact_id"), v2.OutputId);
            [a3, ~] = ClientApiTests.analysisRecord(fx, w, Path=v1.Path, Checksum=v1.Checksum, ...
                Replaces=v2.OutputId);
            out = db.recordEvent("analysis", a3{:});
            tc.verifyEqual(out.OutputIds, v1.OutputId, "the same bytes: v1's row");
            tc.verifyTrue(out.Unchanged);
            tc.verifyEqual(present(), v1.OutputId, "v1 restored, v2 replaced");
            tc.verifyEqual(LabScratchDb.column(db.getArtifactDispositions(ArtifactId=v1.OutputId), ...
                "disposition"), ["restored"; "replaced"]);
            dup = fx.Db.runQuery("SELECT * FROM lab.fn_check_integrity() WHERE check_name = " + ...
                "'duplicate_active_path' AND subject = " + ...
                LabScratchDb.quote(string(fx.RootId) + ":" + v1.Path));
            tc.verifyEqual(height(dup), 0, "one present file at the path");
        end

        function recordEventSentAgainAfterACorrectionKnowsTheReplacedFile(tc)
            % The 'replaced' disposition names the output's row at the time;
            % once the event is corrected the file's current row is a new
            % row of its correction chain. Sent again, the record still
            % finds the disposition and reports nothing left out.
            db = tc.requireDb();
            fx = tc.Fx;
            w = fx.makeWorld("rrfix", 1);
            [a1, v1] = ClientApiTests.analysisRecord(fx, w);
            db.recordEvent("analysis", a1{:});
            [a2, v2] = ClientApiTests.analysisRecord(fx, w, Path=v1.Path, Replaces=v1.OutputId);
            first = db.recordEvent("analysis", a2{:});
            tc.verifyEmpty(first.SkippedReplaces);
            db.supersedeEvent(v2.EventId, DetailOverrides=struct("code_version", "v2"));
            again = db.recordEvent("analysis", a2{:});
            tc.verifyEqual(again.Outcome, "existing");
            tc.verifyNotEqual(again.OutputIds, v2.OutputId, "the file's row of the corrected event");
            tc.verifyEmpty(again.SkippedReplaces, "the replaced file was recorded");
        end

        function statementTimeoutStopsALongStatement(tc)
            tc.requireDb();
            s = tc.Fx.connectionSettings();
            args = namedargs2cell(s);
            db2 = CarasLabDB(args{:}, StatementTimeout=1, LockTimeout=2);
            tc.addTeardown(@() delete(db2));
            tc.verifyEqual(string(db2.runQuery( ...
                "SELECT current_setting('statement_timeout') AS v").v), "1s");
            tc.verifyEqual(string(db2.runQuery( ...
                "SELECT current_setting('lock_timeout') AS v").v), "2s");
            t0 = tic;
            tc.verifyError(@() db2.runQuery("SELECT pg_sleep(5)"), ?MException);
            tc.verifyLessThan(toc(t0), 4.5, "stopped by the limit, not by the sleep ending");
        end

        function connectTimeoutBoundsAnUnansweredConnection(tc)
            % A server that accepts the TCP connection and never answers:
            % without a limit libpq waits for minutes.
            tc.requireDb();
            % A listening socket that never accepts: the kernel completes the
            % TCP handshake into its backlog, so the client connects and
            % then waits for a reply that never comes.
            tc.assumeTrue(usejava("jvm"), "a Java listening socket needs the JVM");
            server = java.net.ServerSocket(0, 5, java.net.InetAddress.getByName("127.0.0.1"));
            tc.addTeardown(@() server.close());
            port = double(server.getLocalPort());
            had = isenv("PGCONNECT_TIMEOUT");
            old = string(getenv("PGCONNECT_TIMEOUT"));
            t0 = tic;
            failed = false;
            try
                CarasLabDB(Username="nobody", Password="x", Server="127.0.0.1", ...
                    Port=port, DatabaseName="lab", ConnectTimeout=2);
            catch
                failed = true;
            end
            elapsed = toc(t0);
            tc.verifyTrue(failed, "a server that never answers is not a connection");
            tc.verifyLessThan(elapsed, 20, "ConnectTimeout=2 bounds the wait");
            tc.verifyEqual(isenv("PGCONNECT_TIMEOUT"), had, "PGCONNECT_TIMEOUT put back");
            tc.verifyEqual(string(getenv("PGCONNECT_TIMEOUT")), old);
        end
    end

    % =====================================================================
    % Helpers
    % =====================================================================
    methods (Access = private)
        function db = requireDb(tc)
            tc.assumeTrue(tc.Fx.Available, tc.Fx.Reason);
            db = tc.Fx.Db;
        end
    end

    methods (Static, Access = private)
        function [db, conn] = recordingDb()
            conn = RecordingConnection();
            db = CarasLabDB(Connection=conn, PersonId=ClientApiTests.PersonId);
            conn.clearLog();
        end

        function err = caught(call)
            %CAUGHT The error CALL() raises ([] when it raises none).
            err = [];
            try
                call();
            catch err
            end
        end

        function out = send(db, a)
            %SEND db.recordEvent("analysis", ...) with the fields of struct A as Name=Value arguments.
            args = namedargs2cell(a);
            out = db.recordEvent("analysis", args{:});
        end

        function T = jsonAnswer(text)
            %JSONANSWER A server function's jsonb answer TEXT, as the fetch of its one statement returns it.
            T = table(string(text), 'VariableNames', {'answer'});
        end

        function texts = sentJson(conn)
            %SENTJSON The jsonb arguments of the statement a connection was sent last, as the JSON text of each, in order.
            stmt = char(conn.Log(end));
            found = regexp(stmt, "(E?'(?:[^']|'')*')::jsonb", "tokens");
            texts = strings(1, numel(found));
            for k = 1:numel(found)
                lit = string(found{k}{1});
                isEscaped = startsWith(lit, "E");
                if isEscaped; lit = extractAfter(lit, 1); end
                text = replace(extractBetween(lit, 2, strlength(lit) - 1), "''", "'");
                if isEscaped; text = replace(text, "\\", "\"); end
                texts(k) = text;
            end
        end

        function T = answer(outcome, outputs, unchanged, skippedInputs, skippedReplaces)
            %ANSWER What lab.fn_record_event answers, as the fetch of its one statement returns it.
            arguments
                outcome (1,1) string
                outputs (1,:) string = strings(1, 0)
                unchanged (1,:) logical = false(1, numel(outputs))
                skippedInputs (1,:) string = strings(1, 0)
                skippedReplaces (1,:) string = strings(1, 0)
            end
            o = cell(1, numel(outputs));
            for k = 1:numel(outputs)
                o{k} = struct("artifact_id", outputs(k), "unchanged", unchanged(k));
            end
            txt = string(jsonencode(struct("event_id", ClientApiTests.EventId, "outcome", outcome, "outputs", {o}, ...
                "skipped_inputs", {cellstr(skippedInputs)}, "skipped_replaces", {cellstr(skippedReplaces)})));
            T = table(txt, 'VariableNames', {'answer'});
        end

        function [rec, text, digest, skip] = sentRecord(conn)
            %SENTRECORD The record, digest and skip flag of the lab.fn_record_event statement a connection was sent last.
            stmt = conn.Log(find(contains(conn.Log, "lab.fn_record_event("), 1, "last"));
            tok = regexp(char(stmt), "fn_record_event\((E?)'(.*)'::jsonb, '([0-9a-f]*)', (true|false)\)", "tokens", "once");
            assert(~isempty(tok), "no lab.fn_record_event statement was sent");
            text = replace(string(tok{2}), "''", "'");
            if tok{1} == "E"; text = replace(text, "\\", "\"); end
            rec = jsondecode(char(text));
            digest = string(tok{3});
            skip = string(tok{4}) == "true";
        end

        function s = goodArgs(t)
            %GOODARGS recordEvent's Name=Value arguments for one analysis run, as a struct.
            s = struct("EventId", ClientApiTests.EventId, "Digest", ClientApiTests.Digest, ...
                "OccurredAt", t, ...
                "Detail", struct("pipeline_name", "test/run", ...
                    "parameters", CarasLabDB.jsonText('{"fs": 30000.0}'), ...
                    "started_at", t, "finished_at", t + minutes(1), "status", "succeeded"), ...
                "Inputs", struct("artifact_id", ClientApiTests.InputId, "role", "raw"), ...
                "Outputs", struct("artifact_id", ClientApiTests.OutputId, "storage_root_id", 1, ...
                    "relative_path", "S-1/s/f.mat", "checksum", ClientApiTests.Hash, ...
                    "size_bytes", 3, "role", "derived", "format", "mat"));
        end

        function id = newId(fx)
            %NEWID A uuid unique within this run of the fixture.
            id = string(sprintf("0f8a2a5e-6c1b-4c1e-9d0e-%012x", fx.next()));
        end

        function [args, ids] = analysisRecord(fx, w, opts)
            %ANALYSISRECORD recordEvent arguments for an analysis of world W's first file.
            arguments
                fx
                w
                opts.Path (1,1) string = string(missing)
                opts.Checksum (1,1) string = string(missing)
                opts.InputId (1,1) string = string(missing)
                opts.RootId double = []
                opts.Replaces (1,1) string = string(missing)
            end
            ids.EventId = ClientApiTests.newId(fx);
            ids.OutputId = ClientApiTests.newId(fx);
            ids.Digest = string(fx.checksum(fx.next()));
            ids.Path = opts.Path;
            if ismissing(ids.Path)
                ids.Path = "mt/" + w.Key + "/out-" + fx.next() + ".mat";
            end
            ids.Checksum = opts.Checksum;
            if ismissing(ids.Checksum)
                ids.Checksum = string(fx.checksum(fx.next()));
            end
            input = opts.InputId;
            if ismissing(input)
                input = w.ArtifactIds(1);
            end
            root = opts.RootId;
            if isempty(root)
                root = fx.RootId;
            end
            t = datetime(2026, 11, 14, 9, 0, 0, "TimeZone", "UTC");
            output = struct("artifact_id", ids.OutputId, "storage_root_id", root, ...
                "relative_path", ids.Path, "checksum", ids.Checksum, ...
                "size_bytes", 10, "role", "derived", "format", "mat");
            if ~ismissing(opts.Replaces)
                output.replaces = opts.Replaces;
            end
            args = {"EventId", ids.EventId, "Digest", ids.Digest, "OccurredAt", t, ...
                "SessionId", w.SessionId, ...
                "Detail", struct("pipeline_name", "mtest/run", "code_version", "abc", ...
                    "parameters", CarasLabDB.jsonText( ...
                        '{"fs": 30000.0, "big": 12345678901234567890}'), ...
                    "started_at", t, "finished_at", t + minutes(2), "status", "succeeded"), ...
                "Inputs", struct("artifact_id", input, "role", "raw"), ...
                "Outputs", output};
        end
    end
end
