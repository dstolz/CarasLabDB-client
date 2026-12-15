classdef GuideTests < matlab.unittest.TestCase
%GUIDETESTS The MATLAB code INTEGRATING.md tells a program to write, run as it stands there.
%
%   results = runtests("tests/matlab/GuideTests.m")
%
%   The code blocks are read from INTEGRATING.md, so the guide cannot drift
%   from the package. No server, no database: labclient.FakeBackend, a
%   temporary preference store, client folder and vault, and sending by hand.
%   It is also the small complete example the guide's step 8 points at.
%
%   See also LABCLIENTTESTS, USELABCLIENT.

    properties (Access = private)
        Restore = {}
        Fake
        Top = ""
        Guide = ""
    end

    methods (TestMethodSetup)
        function isolate(tc)
            here = string(fileparts(mfilename("fullpath")));
            tc.Guide = replace(string(fileread(fullfile(here, "..", "..", "INTEGRATING.md"))), char([13 10]), newline);
            tc.Top = string(tempname);
            mkdir(tc.Top);
            tc.addTeardown(@() tc.cleanUp());
            % step 8, as the guide writes it
            eval(tc.block("labclient.Prefs.useTemporary"));
            tc.Restore = {prefs, folder, vault, manual, stand};
            tc.Fake = fake;
            fake.Roots = table(1, "nas", "", 'VariableNames', {'root_id', 'name', 'description'});
            fake.Subjects = table("SUBJ-ID-0421", "P1", "meriones_unguiculatus", "F", ...
                'VariableNames', {'subject_id', 'project_id', 'species_code', 'sex'});
            s = labclient.Settings.defaults();
            s.Enabled = true;
            s.Server = "labdb.test";
            s.Username = "jdoe";
            s.Roots = struct("Name", "nas", "Path", tc.Top);
            labclient.Settings.save(s);
            labclient.Secrets.setFake(labclient.Settings.load(), fake.Password);
            eval(tc.block("labclient.Sync.registerTool"));          % step 3
            tc.addTeardown(@() labclient.Sync.unregisterTool("my_program"));
        end
    end

    methods (Access = private)
        function code = block(tc, containing)
            %block  The one MATLAB code block of the guide that contains CONTAINING.
            all = string(regexp(tc.Guide, '(?<=```matlab\n).*?(?=\n```)', 'match'));
            code = all(contains(all, containing));
            tc.assertNumElements(code, 1, "one MATLAB block of INTEGRATING.md contains " + containing);
        end

        function cleanUp(tc)
            while ~isempty(tc.Restore)
                tc.Restore(end) = [];
            end
            rmdir(tc.Top, "s");
        end

        function record(tc, resultFile)
            %record  Run the guide's step 4 for RESULTFILE, as a function of a program.
            file = fullfile(tc.Top, "guideRecord.m");
            fid = fopen(file, "w");
            fprintf(fid, "%s\n", "function guideRecord(resultFile, commitHash)", tc.block("labclient.Bundles.event("), "end");
            fclose(fid);
            addpath(tc.Top);
            off = onCleanup(@() rmpath(tc.Top));
            rehash
            guideRecord(resultFile, "abc1234");
        end
    end

    methods (Test)
        function aRecordIsKeptAndSentOnce(tc)
            f = fullfile(tc.Top, "result.mat");
            x = 1; save(f, "x");
            tc.verifyWarningFree(@() tc.record(f));
            T = labclient.Outbox.list(State="pending");
            tc.assertEqual(height(T), 1);
            tc.verifyTrue(T.sealed);
            tc.verifyEqual(T.tool, "my_program");
            held = labclient.Sync.suspend();
            labclient.Sync.tick();
            tc.verifyEmpty(tc.Fake.Events, "the timer sends nothing while a run is going");
            clear held
            fig = []; %#ok<NASGU> used by the guide's code
            eval(tc.block("labclient.Sync.flush"));                 % step 5
            tc.assertNumElements(tc.Fake.Events, 1);
            tc.verifyEqual(string(tc.Fake.Events.subject_id), "SUBJ-ID-0421");
            tc.verifyEqual(height(labclient.Outbox.list(State="done")), 1);
            labclient.Sync.flush(Budget=10);
            tc.verifyNumElements(tc.Fake.Events, 1);
        end

        function turnedOffNothingIsKept(tc)
            s = labclient.Settings.load();
            s.Enabled = false;
            labclient.Settings.save(s);
            f = fullfile(tc.Top, "result.mat");
            x = 1; save(f, "x");
            tc.record(f);
            tc.verifyEqual(height(labclient.Outbox.list()), 0);
        end

        function readingNeverFails(tc)
            ids = "SUBJ-ID-0421"; %#ok<NASGU> used by the guide's code
            eval(tc.block("labclient.SubjectCache.status"));        % step 7
            tc.verifyEqual(height(T), 1);
            tc.Fake.Reachable = false;
            labclient.DB.disconnect();
            eval(tc.block("labclient.SubjectCache.status"));
            tc.verifyEmpty(b);
        end
    end
end
