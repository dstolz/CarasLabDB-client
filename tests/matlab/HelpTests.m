classdef HelpTests < matlab.unittest.TestCase
%HELPTESTS Tests of labclient.Help and of the Help button and F1 of the package's windows.
%
%   results = runtests("tests/matlab/HelpTests.m")
%
%   No database, no Database Toolbox, no network and no web browser: a
%   function of the test stands in for the browser (labclient.Help.useBrowser)
%   for every test, the preferences are a temporary file and the client
%   folder a temporary one.

    properties (Access = private)
        Restore = {}
        Opened (1,:) string = strings(1, 0)   % the addresses the stand-in browser was given
        Status = 0                            % what it answers (0 = opened)
    end

    methods (TestMethodSetup)
        function isolate(tc)
            tc.Opened = strings(1, 0);
            tc.Status = 0;
            tc.Restore = {labclient.Prefs.useTemporary(), labclient.DB.useTemporary(), ...
                labclient.Sync.useManual(), labclient.Help.useBrowser(@(u) tc.browse(u))};
            tc.addTeardown(@() tc.cleanUp());
        end
    end

    methods (Access = private)
        function status = browse(tc, url)
            tc.Opened(end + 1) = url;
            status = tc.Status;
        end

        function status = broken(~, ~)
            status = 0;
            error("HelpTests:noBrowser", "none here");
        end

        function cleanUp(tc)
            delete(findall(groot, "Tag", "LabClientPanel"));
            delete(findall(groot, "Tag", "LabClientCachePanel"));
            delete(findall(groot, "Tag", "LabClientText"));
            for k = numel(tc.Restore):-1:1
                tc.Restore{k} = [];
            end
        end

        function pressHelp(tc, fig, topic)
            %pressHelp  The Help button and F1 of window FIG each open the page of TOPIC.
            want = labclient.Help.url(topic);
            b = findall(fig, "Type", "uibutton", "Text", "Help");
            tc.assertNumElements(b, 1);
            tc.Opened = strings(1, 0);
            press = b.ButtonPushedFcn;
            press(b, []);
            tc.verifyEqual(tc.Opened, want, "the Help button");
            tc.Opened = strings(1, 0);
            key = fig.KeyPressFcn;
            key(fig, struct("Key", "f1", "Modifier", {{}}, "Character", ""));
            tc.verifyEqual(tc.Opened, want, "F1");
        end
    end

    methods (Test)
        function eachTopicsAddressIsTheMaps(tc)
            map = jsondecode(fileread(labclient.Help.mapFile()));
            tc.verifyEqual(string(map.base_url), labclient.Help.Base);
            topics = reshape(string(fieldnames(map.topics)), 1, []);
            tc.assertNotEmpty(topics);
            for topic = topics
                t = map.topics.(topic);
                want = labclient.Help.Base + "/" + string(t.page);
                if ~isempty(t.anchor); want = want + "#" + string(t.anchor); end
                tc.verifyEqual(labclient.Help.url(topic), want, topic);
            end
            tc.verifyEqual(labclient.Help.url("database_window"), ...
                "https://github.com/dstolz/CarasLabDB-client/wiki/Setting-Up-a-Computer#the-database-window");
        end

        function anUnknownTopicGivesHome(tc)
            home = labclient.Help.Base + "/Home";
            tc.verifyEqual(labclient.Help.url("no_such_topic"), home);
            tc.verifyEqual(labclient.Help.url("not.a name"), home);
            tc.verifyEqual(labclient.Help.url(string(missing)), home);
        end

        function theWikiCanBeElsewhereButOnlyOnHttps(tc)
            labclient.Help.settings(BaseURL="https://wiki.example/copy/");
            tc.verifyEqual(labclient.Help.url("lamp"), ...
                "https://wiki.example/copy/Recording-and-the-Outbox#the-lamp");
            tc.verifyError(@() labclient.Help.settings(BaseURL="http://wiki.example"), "labclient:Help:BadAddress");
            tc.verifyError(@() labclient.Help.settings(BaseURL="file:///tmp/x"), "labclient:Help:BadAddress");
            tc.verifyEqual(labclient.Help.settings().BaseURL, "https://wiki.example/copy/");
            tc.verifyTrue(startsWith(labclient.Help.url("lamp", "http://elsewhere.example"), labclient.Help.Base));
            labclient.Help.settings(BaseURL="");
            tc.verifyTrue(startsWith(labclient.Help.url("lamp"), labclient.Help.Base));
        end

        function openGivesTheBrowserTheAddress(tc)
            [ok, message] = labclient.Help.open("local_cache");
            tc.verifyTrue(ok);
            tc.verifyEqual(message, "");
            tc.verifyEqual(tc.Opened, labclient.Help.url("local_cache"));
        end

        function switchedOffNothingIsOpenedAndThePageIsNamed(tc)
            labclient.Help.settings(Enabled=false);
            [ok, message] = labclient.Help.open("local_cache");
            tc.verifyFalse(ok);
            tc.verifyEmpty(tc.Opened);
            tc.verifySubstring(message, labclient.Help.url("local_cache"));
        end

        function aBrowserThatDoesNotOpenIsNoError(tc)
            tc.Status = 1;
            [ok, message] = labclient.Help.open("lamp");
            tc.verifyFalse(ok);
            tc.verifySubstring(message, labclient.Help.url("lamp"));
            restore = labclient.Help.useBrowser(@(u) tc.broken(u)); %#ok<NASGU>
            [ok, message] = labclient.Help.open("lamp");
            tc.verifyFalse(ok);
            tc.verifySubstring(message, "none here");
        end

        function theDatabaseAndCacheWindowsOpenTheirPages(tc)
            p = labclient.Panel.open(Visible=false);
            tc.pressHelp(p.Fig, "database_window");
            c = labclient.CachePanel.open(Visible=false);
            tc.pressHelp(c.Fig, "local_cache");
            f = labclient.Panel.showText("Record", "text");
            f.Visible = "off";
            tc.pressHelp(f, "record_details");
        end

        function everyWindowOfThePackageHasHelp(tc)
            % read from the source, so that a window no test can open is held to it too
            here = fileparts(mfilename("fullpath"));
            package = fullfile(here, "..", "..", "matlab", "+labclient");
            files = dir(fullfile(package, "*.m"));
            windows = 0;
            for k = 1:numel(files)
                lines = strtrim(splitlines(string(fileread(fullfile(package, files(k).name)))));
                code = strjoin(lines(~startsWith(lines, "%")), newline);
                n = count(code, "uifigure(");
                windows = windows + n;
                name = string(files(k).name);
                tc.verifyEqual(count(code, """Text"", ""Help"""), n, name + ": a Help button for each window");
                tc.verifyEqual(count(code, "key == ""f1"""), n, name + ": F1 in each key handler");
                tc.verifyEqual(count(code, "'F1       Help"), n, name + ": F1 in each list of shortcuts");
            end
            tc.verifyEqual(windows, 5);
        end
    end
end
