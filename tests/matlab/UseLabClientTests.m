classdef UseLabClientTests < matlab.unittest.TestCase
%USELABCLIENTTESTS Tests of useLabClient, the one function a program calls to put this client on the path.
%
%   results = runtests("tests/matlab/UseLabClientTests.m")
%
%   No database, no server. MATLAB's path is changed for the length of a test
%   and put back after it (never genpath): the folders that hold a +labclient
%   are taken off it, or other copies of useLabClient.m (each in a folder of
%   its own, with the matlab/ folder a complete copy has) are put in front of
%   the real one. Covered: nothing on the path (this copy is added, once); this
%   copy already there (never added twice) and new enough, or too old; another
%   copy there, new enough, too old, or from before labclient.Api; an
%   incomplete folder; two copies on the path already (a third is never
%   added); a bad argument. useLabClient never throws.
%
%   See also USELABCLIENT, LABCLIENTTESTS.

    properties (Access = private)
        SavedPath
        Top = ""
        RealFunction = ""
        RealMatlab = ""
    end

    methods (TestMethodSetup)
        function isolate(tc)
            tc.SavedPath = path;
            tc.Top = string(tempname);
            mkdir(tc.Top);
            tc.addTeardown(@() rmdir(tc.Top, "s"));              % runs after the path is back (last in, first out)
            % the folder as which() names what is in it: macOS's temporary folder is under /var, a
            % link to /private/var (and Windows' may be spelled with short names)
            tc.Top = string(char(java.io.File(char(tc.Top)).getCanonicalPath()));
            tc.addTeardown(@() path(tc.SavedPath));
            tc.RealFunction = string(which("useLabClient"));
            tc.assertNotEqual(tc.RealFunction, "", "useLabClient.m of this repository is on the path");
            tc.RealMatlab = string(fullfile(fileparts(tc.RealFunction), "matlab"));
            tc.assertTrue(isfolder(fullfile(tc.RealMatlab, "+labclient")));
        end
    end

    methods (Access = private)
        function takeOffPath(~)
            %takeOffPath  Every folder that holds a +labclient leaves the path (it is put back after the test).
            keep = strings(1, 0);
            for p = reshape(string(strsplit(path, pathsep)), 1, [])
                if p ~= "" && ~isfolder(fullfile(p, "+labclient")); keep(end + 1) = p; end %#ok<AGROW>
            end
            path(char(strjoin(keep, pathsep)));
        end

        function n = copiesOnPath(~)
            n = 0;
            for p = reshape(string(strsplit(path, pathsep)), 1, [])
                if p ~= "" && isfolder(fullfile(p, "+labclient")); n = n + 1; end
            end
        end

        function folder = programCopy(tc, name, opts)
            %programCopy  A folder holding useLabClient.m, as a program's submodule does, and its matlab/ unless Incomplete.
            %   With Complete the matlab/ is the real Api.m and a @CarasLabDB folder (what useLabClient looks for);
            %   Foreign makes its +labclient a copy from before labclient.Api (a function file only).
            arguments
                tc
                name (1,1) string
                opts.Incomplete (1,1) logical = false
                opts.Foreign (1,1) logical = false
            end
            folder = string(fullfile(tc.Top, name));
            mkdir(folder);
            copyfile(tc.RealFunction, fullfile(folder, "useLabClient.m"));
            if opts.Incomplete; return; end
            mkdir(fullfile(folder, "matlab", "@CarasLabDB"));
            mkdir(fullfile(folder, "matlab", "+labclient"));
            if opts.Foreign
                fid = fopen(fullfile(folder, "matlab", "+labclient", "older.m"), "w");
                fprintf(fid, "function older()\nend\n");
                fclose(fid);
            else
                copyfile(fullfile(tc.RealMatlab, "+labclient", "Api.m"), fullfile(folder, "matlab", "+labclient", "Api.m"));
            end
        end

        function [ok, why] = callCopy(tc, folder, needed)
            %callCopy  Call the useLabClient.m of FOLDER (put first on the path, as a program's addpath does).
            addpath(char(folder));
            tc.assertEqual(string(which("useLabClient")), string(fullfile(folder, "useLabClient.m")));
            [ok, why] = useLabClient(needed);
        end
    end

    methods (Test)
        function thisCopyIsAddedWhenNoneIsOnThePath(tc)
            tc.takeOffPath();
            tc.assertEqual(tc.copiesOnPath(), 0);
            [ok, why] = useLabClient(10);
            tc.verifyTrue(ok, why);
            tc.verifyEqual(why, "");
            tc.verifyEqual(tc.copiesOnPath(), 1, "this copy, once");
            onPath = string(strsplit(path, pathsep));
            tc.verifyTrue(any(onPath == tc.RealMatlab), "matlab/ of the copy beside useLabClient.m");
            [ok, why] = useLabClient(10);   % again: nothing is added a second time
            tc.verifyTrue(ok, why);
            tc.verifyEqual(tc.copiesOnPath(), 1);
            tc.verifyEqual(nnz(string(strsplit(path, pathsep)) == tc.RealMatlab), 1);
        end

        function aCopyThatIsOnThePathAlreadyIsUsedWhenNewEnough(tc)
            tc.assertEqual(tc.copiesOnPath(), 1);
            before = path;
            [ok, why] = useLabClient(1);
            tc.verifyTrue(ok, why);
            [ok, why] = useLabClient(labclient.Api.Version);
            tc.verifyTrue(ok, why);
            tc.verifyEqual(string(path), string(before), "the path is not touched");
        end

        function aCopyThatIsTooOldIsRefusedAndNamed(tc)
            before = path;
            needed = labclient.Api.Version + 1;
            [ok, why] = useLabClient(needed);
            tc.verifyFalse(ok);
            tc.verifySubstring(why, "version " + labclient.Api.Version);
            tc.verifySubstring(why, "needs version " + needed);
            tc.verifySubstring(why, tc.RealMatlab, "the folder of the copy in use");
            tc.verifyEqual(string(path), string(before));
        end

        function anotherCopyThatIsNewEnoughIsUsedAndTheProgramsOwnIsNotAdded(tc)
            program = tc.programCopy("progA");
            [ok, why] = tc.callCopy(program, labclient.Api.Version);
            tc.verifyTrue(ok, why);
            tc.verifyFalse(any(string(strsplit(path, pathsep)) == fullfile(program, "matlab")), "never a second copy");
            tc.verifyEqual(tc.copiesOnPath(), 1);
        end

        function anotherCopyThatIsTooOldNamesBothFolders(tc)
            program = tc.programCopy("progB");
            needed = labclient.Api.Version + 1;
            [ok, why] = tc.callCopy(program, needed);
            tc.verifyFalse(ok);
            tc.verifySubstring(why, tc.RealMatlab, "the copy in use");
            tc.verifySubstring(why, fullfile(program, "matlab"), "the program's own copy");
            tc.verifySubstring(why, "version " + labclient.Api.Version);
            tc.verifyFalse(any(string(strsplit(path, pathsep)) == fullfile(program, "matlab")), "never a second copy");
            tc.verifyEqual(tc.copiesOnPath(), 1);
        end

        function aCopyFromBeforeTheVersionClassIsRefused(tc)
            program = tc.programCopy("progC");
            old = tc.programCopy("older", Foreign=true);
            tc.takeOffPath();
            addpath(char(fullfile(old, "matlab")));
            tc.assertEqual(tc.copiesOnPath(), 1);
            % the class labclient.Api is still known to this MATLAB from before; the old copy is what the path says
            [ok, why] = tc.callCopy(program, 10);
            if exist("labclient.Api", "class") == 8
                tc.assumeFail("this MATLAB still has labclient.Api loaded: run in a MATLAB that has not loaded it");
            end
            tc.verifyFalse(ok);
            tc.verifySubstring(why, "too old");
            tc.verifySubstring(why, fullfile(old, "matlab"));
            tc.verifyEqual(tc.copiesOnPath(), 1);
        end

        function anIncompleteFolderIsRefusedAndNothingIsAdded(tc)
            program = tc.programCopy("progD", Incomplete=true);
            tc.takeOffPath();
            [ok, why] = tc.callCopy(program, 10);
            tc.verifyFalse(ok);
            tc.verifySubstring(why, "incomplete");
            tc.verifySubstring(why, "git submodule update --init");
            tc.verifyEqual(tc.copiesOnPath(), 0);
            % a matlab/ without the class folder is incomplete too
            program2 = tc.programCopy("progE");
            rmdir(fullfile(program2, "matlab", "@CarasLabDB"));
            [ok, why] = tc.callCopy(program2, 10);
            tc.verifyFalse(ok);
            tc.verifySubstring(why, "incomplete");
            tc.verifyEqual(tc.copiesOnPath(), 0);
        end

        function aProgramsCompleteCopyIsAddedWhenNoneIsOnThePath(tc)
            program = tc.programCopy("progF");
            tc.takeOffPath();
            [ok, why] = tc.callCopy(program, 10);
            tc.verifyTrue(ok, why);
            tc.verifyEqual(tc.copiesOnPath(), 1);
            tc.verifyTrue(any(string(strsplit(path, pathsep)) == fullfile(program, "matlab")));
        end

        function twoCopiesOnThePathAreRefusedAndNoThirdIsAdded(tc)
            other = tc.programCopy("progG");
            addpath(char(fullfile(other, "matlab")));
            tc.assertEqual(tc.copiesOnPath(), 2);
            third = tc.programCopy("progH");
            before = path;
            [ok, why] = tc.callCopy(third, 10);
            tc.verifyFalse(ok);
            tc.verifySubstring(why, "More than one copy");
            tc.verifySubstring(why, fullfile(other, "matlab"));
            tc.verifySubstring(why, tc.RealMatlab);
            after = string(strsplit(path, pathsep));
            tc.verifyFalse(any(after == fullfile(third, "matlab")));
            tc.verifyEqual(numel(after), numel(string(strsplit(before, pathsep))) + 1, "only the folder that was put in front");
        end

        function itNeverThrows(tc)
            for bad = {"x", 0, -3, 1.5, [], [1 2], NaN, Inf, {}, struct()}
                try
                    [ok, why] = useLabClient(bad{1});
                catch ME
                    tc.verifyFail("useLabClient threw " + string(ME.identifier) + " for " + class(bad{1}) + ": " + ME.message);
                    continue
                end
                tc.verifyFalse(ok);
                tc.verifyGreaterThan(strlength(why), 0);
            end
            tc.takeOffPath();   % and with nothing on the path and a path that cannot be searched
            [ok, why] = useLabClient(10);
            tc.verifyTrue(ok, why);
        end
    end
end
