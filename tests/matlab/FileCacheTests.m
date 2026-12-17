classdef FileCacheTests < matlab.unittest.TestCase
%FILECACHETESTS Tests of the local cache of registered files, labclient.FileCache and labclient.MemoryCache.
%
%   results = runtests("tests/matlab/FileCacheTests.m")
%
%   Everything runs against labclient.FakeBackend, in a temporary preference
%   store (labclient.Prefs), a fake password vault, a temporary client folder
%   (labclient.DB.useTemporary, so the cache folder, filecache in it, is
%   temporary too) and a temporary folder mapped as storage root "nas": no
%   server, no Database Toolbox, nothing of the user's touched.
%
%   Covered: a fetch (the bytes, the entry, format.json) and a hit that needs
%   no storage root; the cache off, the memory layer alone and "prefetch
%   only"; bytes other than the database says (a Mismatch, nothing kept);
%   the rechecks "size", "size+mtime" and "hash"; eviction (stale first, then
%   least recently used, never a pinned entry) and what the settings refuse
%   (LimitGB, MaxFileGB, IncludeRoles, ExcludeRoles); tidy (MaxAgeDays, copies
%   left in tmp); the same bytes at another path taken from the local copy;
%   blake3, a root not mapped and a root whose marker names another root
%   refused; refresh marking an entry stale, a stale entry served only to a
%   request naming its artifact id, a row still present gaining its id;
%   lookups offline (by row and by artifact id), by artifact id alone and by
%   storage root id alone; a claim held by another MATLAB (busy) and by one
%   that stopped (taken over); a folder fetched with every present file; the
%   Windows path length; folderProblem (macOS's synced folders too); the
%   default memory limit; the memory layer (load, bytes,
%   labclient.MemoryCache); pin, unpin, remove, removeAll, verify, status and
%   list; the Cache field of labclient.Settings.
%
%   See also LABCLIENTTESTS.

    properties (Access = private)
        Fake
        Restore = {}
        Top = ""            % the folder mapped as storage root "nas"
        Extra = strings(1, 0)   % other folders a test made, deleted afterwards
    end

    methods (TestMethodSetup)
        function isolate(tc)
            tc.Restore = {labclient.Prefs.useTemporary(), labclient.Secrets.useFake(), ...
                labclient.DB.useTemporary(), labclient.Sync.useManual()};
            tc.Fake = labclient.FakeBackend();
            tc.Fake.Roots = table(1, "nas", "the lab's NAS", 'VariableNames', {'root_id', 'name', 'description'});
            tc.Fake.Subjects = table("SUBJ-1", "P1", "mus_musculus", "F", ...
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
            labclient.MemoryCache.instance().reset();
            tc.addTeardown(@() tc.cleanUp());
        end
    end

    methods (Access = private)
        function cleanUp(tc)
            try
                labclient.FileCache.removeAll();
            catch
            end
            try
                labclient.MemoryCache.instance().reset();
            catch
            end
            folders = [tc.cache(), tc.Extra];
            for k = 1:numel(folders)
                if isfolder(folders(k))
                    try
                        fileattrib(char(folders(k)), '+w', '', 's');   % cached files are read-only
                    catch
                    end
                end
            end
            for k = numel(tc.Restore):-1:1
                tc.Restore{k} = [];
            end
            for f = [tc.Top, tc.Extra]
                if isfolder(f)
                    try
                        rmdir(f, "s");
                    catch
                    end
                end
            end
        end

        function cacheOn(tc, changes) %#ok<INUSL>
            %cacheOn  Save Cache settings: the defaults, Enabled, MinFreeGB 0 (any disk), then CHANGES.
            arguments
                tc
                changes (1,1) struct = struct()
            end
            s = labclient.Settings.load();
            c = labclient.Settings.cacheDefaults();
            c.Enabled = true;
            c.MinFreeGB = 0;
            for f = reshape(string(fieldnames(changes)), 1, [])
                c.(f) = changes.(f);
            end
            s.Cache = c;
            labclient.Settings.save(s);
        end

        function d = cache(~)
            %cache  The default cache folder.
            d = string(fullfile(labclient.DB.folder(), "filecache"));
        end

        function f = file(tc, rel, bytes)
            %file  A file under the mapped root with these bytes; its full path.
            f = string(fullfile(tc.Top, strjoin(split(string(rel), "/"), filesep)));
            FileCacheTests.writeBytes(f, bytes);
        end

        function a = artifact(tc, rel, bytes, opts)
            %artifact  A file under the root, registered in the fake: its row as a struct (a row of getArtifacts).
            arguments
                tc
                rel (1,1) string
                bytes
                opts.Role (1,1) string = "raw"
                opts.Register (1,1) logical = true
                opts.Keep (1,1) logical = true     % false: the file is not left on the root
                opts.Id (1,1) string = ""
            end
            f = tc.file(rel, bytes);
            id = opts.Id;
            if id == ""; id = labclient.Bundles.newId(); end
            a = struct("artifact_id", id, "storage_root", "nas", "storage_root_id", 1, ...
                "relative_path", rel, "checksum", labclient.fileSha256(f), "checksum_algo", "sha256", ...
                "size_bytes", numel(bytes), "role", opts.Role, "subject_id", "SUBJ-1", ...
                "session_id", labclient.Bundles.newId());
            if ~opts.Keep
                delete(f);
            end
            if opts.Register
                tc.register(a);
            end
        end

        function register(tc, a)
            %register  Add A's row to the fake's artifacts.
            tc.Fake.Artifacts = [tc.Fake.Artifacts; table(a.artifact_id, labclient.Bundles.newId(), ...
                double(a.storage_root_id), a.relative_path, a.checksum, double(a.size_bytes), a.role, "", ...
                a.subject_id, a.session_id, "{}", 'VariableNames', tc.Fake.Artifacts.Properties.VariableNames)];
        end

        function k = keyOf(~, a)
            %keyOf  The entry key of artifact A, as the cache's format defines it.
            k = labclient.fileSha256(string(a.storage_root) + "|" + replace(string(a.relative_path), "\", "/") + ...
                "|" + string(a.checksum_algo) + "|" + lower(string(a.checksum)), Text=true);
        end

        function f = entryFile(tc, key)
            f = string(fullfile(tc.cache(), "index", extractBefore(key, 3), key + ".json"));
        end

        function e = entry(tc, key)
            %entry  The entry KEY as stored.
            e = jsondecode(fileread(tc.entryFile(key)));
        end

        function setMember(tc, key, member, value)
            %setMember  Rewrite one member of entry KEY on disk; VALUE is JSON text ('"2020-01-01T00:00:00Z"', 'true').
            f = tc.entryFile(key);
            txt = fileread(f);
            pat = ['("' char(member) '"\s*:\s*)("[^"]*"|true|false|null|\[\])'];
            tc.assertNotEmpty(regexp(txt, pat, 'once'), "entry " + key + " has " + member);
            txt = regexprep(txt, pat, ['$1' char(value)], 'once');
            fid = fopen(f, "w");
            fwrite(fid, unicode2native(txt, "UTF-8"), "uint8");
            fclose(fid);
        end

        function T = listed(~)
            T = labclient.FileCache.list();
        end

        function tf = isListed(tc, a)
            T = tc.listed();
            tf = any(string(T.relative_path) == a.relative_path);
        end

        function n = filesUnder(~, folder)
            %filesUnder  How many files are in FOLDER and below (0 when there is no FOLDER).
            n = 0;
            if ~isfolder(folder); return; end
            d = dir(fullfile(folder, "**", "*"));
            n = nnz(~[d.isdir]);
        end

        function n = partials(tc)
            n = 0;
            t = fullfile(tc.cache(), "tmp");
            if ~isfolder(t); return; end
            n = numel(dir(fullfile(t, "*.partial")));
        end

        function setMtime(tc, f, ms)
            %setMtime  Set file F's modification time (ms since 1970), or leave the test when it cannot be set.
            ok = java.io.File(char(f)).setLastModified(ms);
            tc.assumeTrue(logical(ok), "the modification time of a file cannot be set here");
        end

        function overwrite(~, f, bytes)
            %overwrite  New BYTES in a cached (read-only) file F.
            fileattrib(char(f), '+w');
            FileCacheTests.writeBytes(f, bytes);
        end
    end

    methods (Static, Access = private)
        function writeBytes(f, bytes)
            f = string(f);
            if ~isfolder(fileparts(f)); mkdir(fileparts(f)); end
            fid = fopen(f, "w");
            fwrite(fid, bytes, "uint8");
            fclose(fid);
        end

        function b = readBytes(f)
            fid = fopen(f, "r");
            b = fread(fid, Inf, "*uint8");
            fclose(fid);
        end

        function v = failingLoad(~) %#ok<STOUT>
            %failingLoad  A loader that fails (an anonymous @(p) error(...) cannot be asked for an output).
            error("x:y", "the loader failed");
        end

        function v = countingLoad(calls, p)
            %countingLoad  A loader that counts its calls in CALLS("n").
            calls("n") = calls("n") + 1;
            v = FileCacheTests.readBytes(p);
        end

        function b = someBytes(n, seed)
            %someBytes  N bytes that depend on SEED.
            b = uint8(mod((1:n) * 7 + seed * 13, 256));
        end

        function tf = same(p, q)
            tf = labclient.pathKey(p) == labclient.pathKey(q);
        end
    end

    methods (Test)
        function aFetchKeepsTheBytesAndAHitNeedsNoNas(tc)
            tc.cacheOn();
            c = labclient.FileCache.config();
            tc.verifyTrue(FileCacheTests.same(c.Folder, tc.cache()), "the default folder");
            bytes = FileCacheTests.someBytes(200, 1);
            a = tc.artifact("SUBJ-1/s1/raw.dat", bytes);
            source = labclient.Roots.resolve("nas", a.relative_path, labclient.Settings.load());

            [p, info] = labclient.FileCache.pathOf(a);
            tc.verifyEqual(string(info.Where), "cache");
            tc.verifyTrue(logical(info.Fetched));
            tc.verifyFalse(logical(info.Stale));
            tc.verifyEqual(string(info.Key), tc.keyOf(a));
            tc.verifyTrue(FileCacheTests.same(p, fullfile(tc.cache(), "files", "nas", "SUBJ-1", "s1", "raw.dat")), ...
                "files/<root>/<relative path>");
            tc.verifyEqual(FileCacheTests.readBytes(p), bytes(:), "the bytes of the file");
            T = tc.listed();
            tc.verifyEqual(height(T), 1);
            tc.verifyEqual(string(T.relative_path), a.relative_path);
            tc.verifyTrue(FileCacheTests.same(T.local, p));
            tc.verifyTrue(isfile(tc.entryFile(tc.keyOf(a))), "index/<key(1:2)>/<key>.json");
            fmt = jsondecode(fileread(fullfile(tc.cache(), "format.json")));
            tc.verifyEqual(string(fmt.format), "caraslabdb-filecache/1");
            tc.verifyEqual(string(labclient.FileCache.Format), "caraslabdb-filecache/1");
            e = tc.entry(tc.keyOf(a));
            tc.verifyEqual(string(e.source), "nas");
            tc.verifyEqual(string(e.checksum), a.checksum);

            delete(source);
            [p2, info2] = labclient.FileCache.pathOf(a);
            tc.verifyEqual(string(info2.Where), "cache", "a hit does not look at the storage root");
            tc.verifyFalse(logical(info2.Fetched));
            tc.verifyTrue(FileCacheTests.same(p2, p));
        end

        function offByDefaultEveryPathIsTheNas(tc)
            a = tc.artifact("SUBJ-1/s1/raw.dat", FileCacheTests.someBytes(100, 2));
            source = labclient.Roots.resolve("nas", a.relative_path, labclient.Settings.load());
            [p, info] = labclient.FileCache.pathOf(a);
            tc.verifyEqual(string(info.Where), "nas", "the cache is off by default");
            tc.verifyTrue(FileCacheTests.same(p, source));
            tc.verifyNotEqual(string(info.Why), "");
            [p, info] = labclient.FileCache.fetch(a);
            tc.verifyEqual(string(info.Where), "none", "fetch is refused while the cache is off");
            tc.verifyEqual(string(p), "");
            tc.verifyEqual(tc.filesUnder(fullfile(tc.cache(), "files")), 0);

            tc.cacheOn(struct("Layers", "memory"));
            [p, info] = labclient.FileCache.pathOf(a);
            tc.verifyEqual(string(info.Where), "nas", "no disk layer");
            tc.verifyTrue(FileCacheTests.same(p, source));
            tc.verifyEqual(tc.filesUnder(fullfile(tc.cache(), "files")), 0);
        end

        function prefetchOnlyFetchesOnlyWhenAsked(tc)
            tc.cacheOn(struct("Fetch", "prefetch only"));
            a = tc.artifact("SUBJ-1/s1/a.dat", FileCacheTests.someBytes(100, 3));
            b = tc.artifact("SUBJ-1/s1/b.dat", FileCacheTests.someBytes(100, 4));
            [~, info] = labclient.FileCache.pathOf(a);
            tc.verifyEqual(string(info.Where), "nas");
            tc.verifyEqual(height(tc.listed()), 0, "nothing fetched");
            [~, info] = labclient.FileCache.pathOf(a, Fetch=true);
            tc.verifyEqual(string(info.Where), "cache", "Fetch=true asks for it");
            tc.verifyTrue(logical(info.Fetched));

            [~, info] = labclient.FileCache.fetch(b);
            tc.verifyEqual(string(info.Where), "cache");
            labclient.FileCache.remove(b);
            R = labclient.FileCache.prefetch(b);
            tc.verifyEqual(string(R.result), "fetched");
            tc.verifyEqual(string(R.artifact_id), b.artifact_id);
            R = labclient.FileCache.prefetch(b);
            tc.verifyEqual(string(R.result), "cached", "there already");
            [~, info] = labclient.FileCache.pathOf(b);
            tc.verifyEqual(string(info.Where), "cache", "a hit is served whatever Fetch says");
        end

        function otherBytesThanTheDatabaseSaysAreAMismatchAndNothingIsKept(tc)
            tc.cacheOn();
            a = tc.artifact("SUBJ-1/s1/raw.dat", FileCacheTests.someBytes(300, 5));
            tc.file(a.relative_path, FileCacheTests.someBytes(300, 6));   % same size, other bytes
            tc.verifyError(@() labclient.FileCache.fetch(a), "labclient:FileCache:Mismatch");
            tc.verifyError(@() labclient.FileCache.pathOf(a), "labclient:FileCache:Mismatch", ...
                "pathOf passes a mismatch on");
            tc.verifyEqual(height(tc.listed()), 0, "no entry");
            tc.verifyEqual(tc.filesUnder(fullfile(tc.cache(), "files")), 0, "no file kept");
            tc.verifyEqual(tc.filesUnder(fullfile(tc.cache(), "versions")), 0);
            tc.verifyEqual(tc.partials(), 0, "no copy left in tmp");
            R = labclient.FileCache.prefetch(a);
            tc.verifyEqual(string(R.result), "mismatch", "prefetch goes on and says so");

            b = tc.artifact("SUBJ-1/s1/other.dat", FileCacheTests.someBytes(300, 7));
            tc.file(b.relative_path, FileCacheTests.someBytes(301, 7));   % another size
            tc.verifyError(@() labclient.FileCache.fetch(b), "labclient:FileCache:Mismatch");
            tc.verifyEqual(height(tc.listed()), 0);
            tc.verifyEqual(tc.filesUnder(fullfile(tc.cache(), "files")), 0);
            tc.verifyEqual(tc.partials(), 0, "a size that differs is found before anything is copied");
        end

        function recheckBySizeCatchesATruncatedCopy(tc)
            tc.cacheOn(struct("Recheck", "size"));
            bytes = FileCacheTests.someBytes(400, 8);
            a = tc.artifact("SUBJ-1/s1/raw.dat", bytes);
            p = labclient.FileCache.fetch(a);
            tc.overwrite(p, bytes(1:100));
            [~, info] = labclient.FileCache.pathOf(a, Fetch=false);
            tc.verifyEqual(string(info.Where), "nas", "a truncated copy is not served");
            tc.verifyNotEqual(string(info.Why), "");
            tc.verifyFalse(tc.isListed(a), "the entry is removed");
            [p, info] = labclient.FileCache.pathOf(a);
            tc.verifyEqual(string(info.Where), "cache");
            tc.verifyTrue(logical(info.Fetched), "fetched again");
            tc.verifyEqual(FileCacheTests.readBytes(p), bytes(:));
        end

        function recheckBySizeAndMtimeCatchesATouchedCopy(tc)
            tc.cacheOn(struct("Recheck", "size"));
            a = tc.artifact("SUBJ-1/s1/raw.dat", FileCacheTests.someBytes(400, 9));
            p = labclient.FileCache.fetch(a);
            t0 = java.io.File(char(p)).lastModified();
            tc.overwrite(p, FileCacheTests.someBytes(400, 10));   % same size
            tc.setMtime(p, t0 - 3600e3);
            [~, info] = labclient.FileCache.pathOf(a, Fetch=false);
            tc.verifyEqual(string(info.Where), "cache", "the size alone does not see it");

            tc.cacheOn(struct("Recheck", "size+mtime"));
            [~, info] = labclient.FileCache.pathOf(a, Fetch=false);
            tc.verifyEqual(string(info.Where), "nas", "another modification time is a miss");
            tc.verifyNotEqual(string(info.Why), "");
            tc.verifyFalse(tc.isListed(a));
        end

        function recheckByHashCatchesWhatSizeAndMtimeMiss(tc)
            tc.cacheOn(struct("Recheck", "size+mtime"));
            bytes = FileCacheTests.someBytes(400, 11);
            a = tc.artifact("SUBJ-1/s1/raw.dat", bytes);
            p = labclient.FileCache.fetch(a);
            t0 = java.io.File(char(p)).lastModified();
            tc.overwrite(p, FileCacheTests.someBytes(400, 12));   % same size
            tc.setMtime(p, t0);                                   % and the same time
            [~, info] = labclient.FileCache.pathOf(a, Fetch=false);
            tc.verifyEqual(string(info.Where), "cache", "size and time do not see it");

            tc.cacheOn(struct("Recheck", "hash", "RecheckEveryDays", 0));
            [~, info] = labclient.FileCache.pathOf(a, Fetch=false);
            tc.verifyEqual(string(info.Where), "nas", "the hash does");
            tc.verifyNotEqual(string(info.Why), "");
            tc.verifyFalse(tc.isListed(a));
            [p, info] = labclient.FileCache.pathOf(a);
            tc.verifyTrue(logical(info.Fetched));
            tc.verifyEqual(FileCacheTests.readBytes(p), bytes(:));
            [~, info] = labclient.FileCache.pathOf(a, Fetch=false);
            tc.verifyEqual(string(info.Where), "cache", "a good copy passes the hash");
        end

        function evictionIsStaleFirstThenLeastRecentlyUsedNeverPinned(tc)
            tc.cacheOn(struct("LimitGB", 3000 / 2^30));
            s = labclient.FileCache.status();
            tc.verifyEqual(s.LimitBytes, 3000, "AbsTol", 1);
            a = cell(1, 5);
            for k = 1:5
                a{k} = tc.artifact("SUBJ-1/s1/f" + k + ".dat", FileCacheTests.someBytes(900, 20 + k));
            end
            for k = 1:3
                [~, info] = labclient.FileCache.fetch(a{k});
                tc.assertEqual(string(info.Where), "cache");
            end
            tc.setMember(tc.keyOf(a{1}), "last_used_at", '"2026-01-01T00:00:01Z"');
            tc.setMember(tc.keyOf(a{2}), "last_used_at", '"2026-01-01T00:00:03Z"');
            tc.setMember(tc.keyOf(a{3}), "last_used_at", '"2026-01-01T00:00:02Z"');
            tc.verifyEqual(labclient.FileCache.pin(a{1}), 1);

            [~, info] = labclient.FileCache.fetch(a{4});
            tc.verifyEqual(string(info.Where), "cache");
            tc.verifyTrue(tc.isListed(a{1}), "pinned: kept although least recently used");
            tc.verifyTrue(tc.isListed(a{2}));
            tc.verifyFalse(tc.isListed(a{3}), "the least recently used unpinned entry goes");
            tc.verifyTrue(tc.isListed(a{4}));
            tc.verifyFalse(isfile(fullfile(tc.cache(), "files", "nas", "SUBJ-1", "s1", "f3.dat")), "and its file");

            tc.setMember(tc.keyOf(a{4}), "last_used_at", '"2026-01-01T00:00:00Z"');
            tc.setMember(tc.keyOf(a{2}), "stale", 'true');
            [~, info] = labclient.FileCache.fetch(a{5});
            tc.verifyEqual(string(info.Where), "cache");
            tc.verifyFalse(tc.isListed(a{2}), "a stale entry goes first");
            tc.verifyTrue(tc.isListed(a{4}), "before the least recently used");
            tc.verifyTrue(tc.isListed(a{1}));
            tc.verifyTrue(tc.isListed(a{5}));
            tc.verifyLessThanOrEqual(labclient.FileCache.status().UsedBytes, 3000);
        end

        function whatTheSettingsLeaveOutIsRefused(tc)
            tc.cacheOn(struct("LimitGB", 3000 / 2^30));
            small = tc.artifact("SUBJ-1/s1/small.dat", FileCacheTests.someBytes(500, 30));
            labclient.FileCache.fetch(small);
            big = tc.artifact("SUBJ-1/s1/big.dat", FileCacheTests.someBytes(4000, 31));
            [p, info] = labclient.FileCache.pathOf(big);
            tc.verifyEqual(string(info.Where), "nas", "larger than the whole cache: read from the storage root");
            tc.verifyTrue(FileCacheTests.same(p, labclient.Roots.resolve("nas", big.relative_path, labclient.Settings.load())));
            tc.verifyNotEqual(string(info.Why), "");
            tc.verifyTrue(tc.isListed(small), "nothing evicted for a file that cannot fit");
            [p, info] = labclient.FileCache.fetch(big);
            tc.verifyEqual(string(info.Where), "none");
            tc.verifyEqual(string(p), "");

            tc.cacheOn(struct("MaxFileGB", 1000 / 2^30));
            mid = tc.artifact("SUBJ-1/s1/mid.dat", FileCacheTests.someBytes(1500, 32));
            [~, info] = labclient.FileCache.fetch(mid);
            tc.verifyEqual(string(info.Where), "none", "over MaxFileGB");
            tc.verifyNotEqual(string(info.Why), "");
            ok = tc.artifact("SUBJ-1/s1/ok.dat", FileCacheTests.someBytes(800, 33));
            [~, info] = labclient.FileCache.fetch(ok);
            tc.verifyEqual(string(info.Where), "cache");

            tc.cacheOn(struct("ExcludeRoles", "raw"));
            raw = tc.artifact("SUBJ-1/s1/raw.dat", FileCacheTests.someBytes(100, 34), Role="raw");
            spikes = tc.artifact("SUBJ-1/s1/spikes.mat", FileCacheTests.someBytes(100, 35), Role="spikes");
            [~, info] = labclient.FileCache.fetch(raw);
            tc.verifyEqual(string(info.Where), "none", "an excluded role");
            [~, info] = labclient.FileCache.pathOf(raw);
            tc.verifyEqual(string(info.Where), "nas");
            [~, info] = labclient.FileCache.fetch(spikes);
            tc.verifyEqual(string(info.Where), "cache");

            labclient.FileCache.removeAll();
            tc.cacheOn(struct("IncludeRoles", "spikes"));
            [~, info] = labclient.FileCache.fetch(raw);
            tc.verifyEqual(string(info.Where), "none", "a role not included");
            [~, info] = labclient.FileCache.fetch(spikes);
            tc.verifyEqual(string(info.Where), "cache");
        end

        function tidyRemovesWhatIsTooOldAndLeftoverCopies(tc)
            tc.cacheOn(struct("MaxAgeDays", 1));
            old = tc.artifact("SUBJ-1/s1/old.dat", FileCacheTests.someBytes(1000, 40));
            recent = tc.artifact("SUBJ-1/s1/new.dat", FileCacheTests.someBytes(1000, 41));
            kept = tc.artifact("SUBJ-1/s1/kept.dat", FileCacheTests.someBytes(1000, 42));
            labclient.FileCache.prefetch([old, recent, kept]);
            tc.setMember(tc.keyOf(old), "last_used_at", '"2020-01-01T00:00:00Z"');
            tc.setMember(tc.keyOf(kept), "last_used_at", '"2020-01-01T00:00:00Z"');
            labclient.FileCache.pin(kept);
            r = labclient.FileCache.tidy();
            tc.verifyEqual(r.Removed, 1);
            tc.verifyEqual(r.FreedBytes, 1000);
            tc.verifyFalse(tc.isListed(old), "not used for longer than MaxAgeDays");
            tc.verifyTrue(tc.isListed(recent));
            tc.verifyTrue(tc.isListed(kept), "a pinned entry stays");

            t = fullfile(tc.cache(), "tmp");
            if ~isfolder(t); mkdir(t); end
            stale = string(fullfile(t, "leftover.partial"));
            fresh = string(fullfile(t, "running.partial"));
            FileCacheTests.writeBytes(stale, uint8(1:10));
            FileCacheTests.writeBytes(fresh, uint8(1:10));
            tc.setMtime(stale, java.lang.System.currentTimeMillis() - 2 * 3600e3);
            labclient.FileCache.tidy();
            tc.verifyFalse(isfile(stale), "a copy older than an hour is left over");
            tc.verifyTrue(isfile(fresh), "a recent one may be in progress");
        end

        function theSameBytesAtAnotherPathComeFromTheLocalCopy(tc)
            tc.cacheOn();
            bytes = FileCacheTests.someBytes(500, 50);
            a = tc.artifact("SUBJ-1/s1/raw.dat", bytes);
            labclient.FileCache.fetch(a);
            b = tc.artifact("SUBJ-1/copy/raw.dat", bytes, Keep=false);   % not on the storage root
            tc.assertEqual(b.checksum, a.checksum);
            [p, info] = labclient.FileCache.fetch(b);
            tc.verifyEqual(string(info.Where), "cache", "taken from the copy already here");
            tc.verifyEqual(FileCacheTests.readBytes(p), bytes(:));
            tc.verifyEqual(string(tc.entry(tc.keyOf(b)).source), "local copy");
            tc.verifyEqual(height(tc.listed()), 2, "one entry per path");
        end

        function whatCannotBeCheckedOrPlacedIsRefused(tc)
            tc.cacheOn();
            a = tc.artifact("SUBJ-1/s1/raw.dat", FileCacheTests.someBytes(100, 60));
            b3 = a;
            b3.checksum_algo = "blake3";
            [~, info] = labclient.FileCache.fetch(b3);
            tc.verifyEqual(string(info.Where), "none", "blake3 cannot be computed here");
            tc.verifyNotEqual(string(info.Why), "");
            [~, info] = labclient.FileCache.pathOf(b3);
            tc.verifyEqual(string(info.Where), "nas");

            other = a;
            other.storage_root = "other";
            other.storage_root_id = 2;
            [~, info] = labclient.FileCache.fetch(other);
            tc.verifyEqual(string(info.Where), "none", "a root not mapped here");
            tc.verifyNotEqual(string(info.Why), "");
            [p, info] = labclient.FileCache.pathOf(other);
            tc.verifyEqual(string(info.Where), "none");
            tc.verifyEqual(string(p), "");

            labclient.Roots.writeMarker(tc.Top, "elsewhere", 7);
            [~, info] = labclient.FileCache.fetch(a);
            tc.verifyEqual(string(info.Where), "none", "the folder's marker names another root");
            tc.verifyNotEqual(string(info.Why), "");
            [~, info] = labclient.FileCache.pathOf(a);
            tc.verifyEqual(string(info.Where), "none", "and its path is not given either");
            tc.verifyEqual(height(tc.listed()), 0);
        end

        function refreshMarksAFileNoPresentRowDescribesStale(tc)
            tc.cacheOn();
            a = tc.artifact("SUBJ-1/s1/gone.dat", FileCacheTests.someBytes(100, 70));
            b = tc.artifact("SUBJ-1/s1/kept.dat", FileCacheTests.someBytes(100, 71));
            labclient.FileCache.prefetch([a, b]);
            tc.Fake.RetractedArtifacts = a.artifact_id;
            b2 = b;                                    % a correction re-points the file to a new row
            b2.artifact_id = labclient.Bundles.newId();
            tc.register(b2);
            tc.Fake.SupersededArtifacts = table(b.artifact_id, b2.artifact_id, ...
                'VariableNames', {'artifact_id', 'superseded_by'});

            r = labclient.FileCache.refresh();
            tc.verifyTrue(logical(r.Connected));
            tc.verifyEqual(r.Checked, 2);
            tc.verifyEqual(r.Stale, 1);
            T = tc.listed();
            ka = string(T.relative_path) == a.relative_path;
            kb = string(T.relative_path) == b.relative_path;
            tc.verifyTrue(logical(T.stale(ka)));
            tc.verifyNotEqual(string(T.stale_why(ka)), "");
            tc.verifyFalse(logical(T.stale(kb)), "a row still describes it");
            ids = string(tc.entry(tc.keyOf(b)).artifact_ids);
            tc.verifyTrue(all(ismember([b.artifact_id, b2.artifact_id], ids)), "the new row's id added");
            pointer = fullfile(tc.cache(), "byid", extractBefore(b2.artifact_id, 3), b2.artifact_id);
            tc.verifyTrue(isfile(pointer));
            tc.verifyEqual(strtrim(string(fileread(pointer))), tc.keyOf(b));

            [p, info] = labclient.FileCache.pathOf(rmfield(a, "artifact_id"));
            tc.verifyEqual(string(info.Where), "none", "a stale entry is not served to just anyone");
            tc.verifyEqual(string(info.Why), string(T.stale_why(ka)));
            tc.verifyEqual(string(p), "");
            [p, info] = labclient.FileCache.pathOf(a);
            tc.verifyEqual(string(info.Where), "cache", "it is served to a request naming its row");
            tc.verifyTrue(logical(info.Stale));
            tc.verifyTrue(isfile(p));
            [~, found] = labclient.FileCache.entryAt("nas", a.relative_path);
            tc.verifyFalse(found, "no entry in force at that path");
            [e, found] = labclient.FileCache.entryAt("nas", b.relative_path);
            tc.verifyTrue(found);
            tc.verifyEqual(string(e.key), tc.keyOf(b));
        end

        function offlineHitsAreServedAndNothingThrows(tc)
            tc.cacheOn();
            a = tc.artifact("SUBJ-1/s1/raw.dat", FileCacheTests.someBytes(100, 80));
            p0 = labclient.FileCache.fetch(a);
            tc.Fake.Reachable = false;
            tc.assertEmpty(labclient.DB.connect(MaxWait=2));
            [p, info] = labclient.FileCache.pathOf(a);
            tc.verifyEqual(string(info.Where), "cache", "by its row");
            tc.verifyTrue(FileCacheTests.same(p, p0));
            [p, info] = labclient.FileCache.pathOf(a.artifact_id);
            tc.verifyEqual(string(info.Where), "cache", "by its artifact id, offline");
            tc.verifyTrue(FileCacheTests.same(p, p0));
            [p, info] = labclient.FileCache.pathOf(labclient.Bundles.newId());
            tc.verifyEqual(string(info.Where), "none", "an id this computer does not know, offline");
            tc.verifyEqual(string(p), "");
            r = labclient.FileCache.refresh(Budget=2);
            tc.verifyFalse(logical(r.Connected));
            s = labclient.FileCache.status();
            tc.verifyEqual(s.Files, 1);
        end

        function anIdAloneIsCompletedFromTheDatabase(tc)
            tc.cacheOn();
            bytes = FileCacheTests.someBytes(100, 90);
            a = tc.artifact("SUBJ-1/s1/raw.dat", bytes);
            [p, info] = labclient.FileCache.pathOf(a.artifact_id);
            tc.verifyEqual(string(info.Where), "cache");
            tc.verifyTrue(logical(info.Fetched));
            tc.verifyEqual(FileCacheTests.readBytes(p), bytes(:));
            tc.verifyEqual(string(info.Key), tc.keyOf(a), "the root named through the database");
            tc.verifyTrue(isfile(fullfile(tc.cache(), "roots.json")), "the root names kept for offline use");
        end

        function aRootIdAloneIsNamedByItsMarker(tc)
            tc.cacheOn();
            labclient.Roots.writeMarker(tc.Top, "nas", 1);
            a = tc.artifact("SUBJ-1/s1/raw.dat", FileCacheTests.someBytes(100, 91));
            tc.Fake.Reachable = false;
            [~, info] = labclient.FileCache.fetch(rmfield(a, "storage_root"));
            tc.verifyEqual(string(info.Where), "cache");
            tc.verifyEqual(string(info.Key), tc.keyOf(a));
        end

        function aClaimOfAnotherMatlabIsBusyAndADeadOnesIsTakenOver(tc)
            tc.cacheOn();
            a = tc.artifact("SUBJ-1/s1/raw.dat", FileCacheTests.someBytes(100, 100));
            lock = string(fullfile(tc.cache(), "locks", tc.keyOf(a)));
            mkdir(lock);
            host = labclient.Bundles.host();   % this computer's name, as a claim records it
            tc.assertNotEqual(host, "", "this computer has a name");
            started = string(datetime("now", "TimeZone", "UTC", "Format", "yyyy-MM-dd'T'HH:mm:ss'Z'"));
            owner = fullfile(lock, "owner.json");
            FileCacheTests.writeBytes(owner, unicode2native(jsonencode(struct("pid", feature("getpid"), ...
                "host", host, "started", started)), "UTF-8"));
            R = labclient.FileCache.prefetch(a);
            tc.verifyEqual(string(R.result), "busy", "a MATLAB that is running holds it");
            tc.verifyEqual(height(tc.listed()), 0);
            tc.verifyTrue(isfolder(lock), "its claim left alone");

            dead = 4194301;   % a pid no process has here
            if ispc
                [~, out] = system(sprintf('tasklist /FI "PID eq %d" /NH', dead));
                tc.assumeFalse(contains(string(out), string(dead)), "the pid chosen is running");
            else
                st = system(sprintf('kill -0 %d 2>/dev/null', dead));
                tc.assumeNotEqual(st, 0, "the pid chosen is running");
            end
            FileCacheTests.writeBytes(owner, unicode2native(jsonencode(struct("pid", dead, ...
                "host", host, "started", started)), "UTF-8"));
            R = labclient.FileCache.prefetch(a);
            tc.verifyEqual(string(R.result), "fetched", "the claim of a MATLAB that stopped is taken over");
            tc.verifyTrue(tc.isListed(a));
            tc.verifyFalse(isfolder(lock), "and given back");
        end

        function aFolderIsFetchedWithEveryPresentFile(tc)
            tc.cacheOn();
            in1 = tc.artifact("SUBJ-1/s1/a.dat", FileCacheTests.someBytes(100, 110));
            in2 = tc.artifact("SUBJ-1/s1/sub/b.dat", FileCacheTests.someBytes(100, 111));
            retracted = tc.artifact("SUBJ-1/s1/c.dat", FileCacheTests.someBytes(100, 112));
            replaced = tc.artifact("SUBJ-1/s1/d.dat", FileCacheTests.someBytes(100, 113));
            tc.artifact("SUBJ-1/s1x/e.dat", FileCacheTests.someBytes(100, 114));   % another folder
            tc.artifact("SUBJ-1/s2/f.dat", FileCacheTests.someBytes(100, 115));
            tc.Fake.RetractedArtifacts = retracted.artifact_id;
            b = labclient.DB.connect();
            tc.assertNotEmpty(b);
            b.addDisposition(struct("ArtifactId", replaced.artifact_id, "Disposition", "replaced", ...
                "SuccessorArtifactId", "", "OccurredAt", datetime("now", "TimeZone", "UTC")));

            [folder, info] = labclient.FileCache.folder("nas", "SUBJ-1/s1");
            tc.verifyTrue(FileCacheTests.same(folder, fullfile(tc.cache(), "files", "nas", "SUBJ-1", "s1")));
            tc.verifyTrue(logical(info.Complete));
            tc.verifyEqual(sort(string(info.Files.relative_path)), sort([in1.relative_path; in2.relative_path]));
            tc.verifyEqual(string(info.Files.result), ["fetched"; "fetched"]);
            tc.verifyTrue(isfile(fullfile(folder, "a.dat")));
            tc.verifyTrue(isfile(fullfile(folder, "sub", "b.dat")));
            tc.verifyFalse(isfile(fullfile(folder, "c.dat")), "a retracted row is not fetched");
            tc.verifyFalse(isfile(fullfile(folder, "d.dat")), "a file replaced is not fetched");
            tc.verifyEqual(height(tc.listed()), 2, "nothing of another folder");

            [~, info] = labclient.FileCache.folder("nas", "SUBJ-1/s1");
            tc.verifyTrue(logical(info.Complete));
            tc.verifyEqual(string(info.Files.result), ["cached"; "cached"]);
        end

        function aDestinationTooLongForWindowsIsRefused(tc)
            % the limit is Windows's: elsewhere the same long path is fetched
            base = string(tempname);
            tc.Extra(end + 1) = base;
            folder = string(fullfile(base, repmat('c', 1, 120)));
            mkdir(folder);
            tc.cacheOn(struct("Folder", folder));
            name = string(repmat('r', 1, 90)) + ".dat";
            a = tc.artifact("SUBJ-1/" + name, FileCacheTests.someBytes(100, 120));
            n = strlength(string(fullfile(folder, "files", "nas", "SUBJ-1", name)));
            tc.assertGreaterThan(n, labclient.FileCache.MaxPathWindows);
            [p, info] = labclient.FileCache.fetch(a);
            if ispc
                tc.verifyEqual(string(info.Where), "none");
                tc.verifyEqual(string(p), "");
                tc.verifyTrue(contains(string(info.Why), string(n)), "the reason says how long it would be");
                [~, info] = labclient.FileCache.pathOf(a);
                tc.verifyEqual(string(info.Where), "nas");
                tc.verifyEqual(height(tc.listed()), 0);
            else
                tc.verifyEqual(string(info.Where), "cache", "no such limit off Windows");
                tc.verifyTrue(isfile(p));
                tc.verifyEqual(height(tc.listed()), 1);
            end
        end

        function aFolderInsideARootIsAProblemAndASyncedOneAWarning(tc)
            s = labclient.Settings.load();
            [p, w] = labclient.FileCache.folderProblem(fullfile(tc.Top, "cache"), s);
            tc.verifyNotEqual(string(p), "", "inside a storage root");
            tc.verifyEqual(string(w), "");
            p = labclient.FileCache.folderProblem(tc.Top, s);
            tc.verifyNotEqual(string(p), "", "the storage root itself");
            p = labclient.FileCache.folderProblem(string(fileparts(tc.Top)), s);
            tc.verifyNotEqual(string(p), "", "a folder holding a storage root");

            [p, w] = labclient.FileCache.folderProblem(fullfile(tempdir, "OneDrive - Lab", "cache"), s);
            tc.verifyEqual(string(p), "");
            tc.verifyNotEqual(string(w), "", "synced by OneDrive");
            [p, w] = labclient.FileCache.folderProblem(fullfile(tempdir, "Dropbox", "cache"), s);
            tc.verifyEqual(string(p), "");
            tc.verifyNotEqual(string(w), "", "synced by Dropbox");
            [p, w] = labclient.FileCache.folderProblem(fullfile(tempdir, "plain", "cache"), s);
            tc.verifyEqual(string(p), "");
            tc.verifyEqual(string(w), "");

            tc.cacheOn(struct("Folder", fullfile(tc.Top, "cache")));
            c = labclient.FileCache.config();
            tc.verifyNotEqual(string(c.Problem), "");
            tc.verifyFalse(logical(c.Disk), "a problem turns the disk layer off");
            a = tc.artifact("SUBJ-1/s1/raw.dat", FileCacheTests.someBytes(100, 130));
            [~, info] = labclient.FileCache.pathOf(a);
            tc.verifyEqual(string(info.Where), "nas");
            tc.verifyFalse(isfolder(fullfile(tc.Top, "cache", "files")), "nothing written into the root");
        end

        function aFolderMacOSSyncsIsAWarning(tc)
            % the folders of macOS's cloud clients, under a home made up for the test (on every platform)
            home = string(fullfile(tempdir, "madeUpHome"));
            if isenv("HOME")
                tc.addTeardown(@setenv, "HOME", getenv("HOME"));   % put back however the test ends
            else
                tc.addTeardown(@unsetenv, "HOME");
            end
            setenv("HOME", char(home));
            s = labclient.Settings.load();
            for sub = ["Library/CloudStorage/Box-Box/cache" "Library/Mobile Documents/com~apple~CloudDocs/cache"]
                folder = home + "/" + sub;
                [p, w] = labclient.FileCache.folderProblem(folder, s);
                tc.verifyEqual(string(p), "", sub);
                tc.verifyNotEqual(string(w), "", sub + ": synced");
                [~, w] = labclient.FileCache.folderProblem(upper(folder), s);
                if labclient.caseBlind()
                    tc.verifyNotEqual(string(w), "", sub + " in other letters: the same folder here");
                else
                    tc.verifyEqual(string(w), "", sub + " in other letters: another folder here");
                end
            end
            [p, w] = labclient.FileCache.folderProblem(home + "/Library/Application Support/caraslabdb/client/filecache", s);
            tc.verifyEqual(string(p), "");
            tc.verifyEqual(string(w), "", "the client folder on macOS is not synced");
        end

        function theDefaultMemoryLimitIsPositive(tc)
            b = labclient.MemoryCache.defaultLimitBytes();
            tc.verifyTrue(isscalar(b) && isfinite(b) && b > 0, "a quarter of the memory, or 4 GB");
        end

        function theMemoryLayerCallsTheLoaderOnce(tc)
            for layers = ["both" "memory"]
                labclient.MemoryCache.instance().reset();
                tc.cacheOn(struct("Layers", layers));
                bytes = FileCacheTests.someBytes(100, 140);
                a = tc.artifact("SUBJ-1/s1/" + layers + ".dat", bytes);
                calls = containers.Map('KeyType', 'char', 'ValueType', 'double');
                calls('n') = 0;
                loader = @(p) FileCacheTests.countingLoad(calls, p);
                v1 = labclient.FileCache.load(a, loader);
                v2 = labclient.FileCache.load(a, loader);
                tc.verifyEqual(calls('n'), 1, layers + ": the second call is kept");
                tc.verifyEqual(v1, bytes(:));
                tc.verifyEqual(v2, v1);
                labclient.FileCache.load(a, loader, Key="channels 1-4");
                tc.verifyEqual(calls('n'), 2, layers + ": another Key is another value");
                labclient.FileCache.load(a, loader, Key="channels 1-4");
                tc.verifyEqual(calls('n'), 2);
                tc.verifyEqual(labclient.FileCache.bytes(a), bytes(:));
                tc.verifyGreaterThan(labclient.MemoryCache.instance().status().Count, 0);
            end
        end

        function withoutTheMemoryLayerTheLoaderIsCalledEveryTime(tc)
            tc.cacheOn(struct("Layers", "disk"));
            a = tc.artifact("SUBJ-1/s1/raw.dat", FileCacheTests.someBytes(100, 150));
            calls = containers.Map('KeyType', 'char', 'ValueType', 'double');
            calls('n') = 0;
            loader = @(p) FileCacheTests.countingLoad(calls, p);
            labclient.FileCache.load(a, loader);
            labclient.FileCache.load(a, loader);
            tc.verifyEqual(calls('n'), 2);
            tc.verifyEqual(labclient.MemoryCache.instance().status().Count, 0);

            gone = tc.artifact("SUBJ-1/s1/gone.dat", FileCacheTests.someBytes(100, 151), ...
                Register=false, Keep=false);   % bytes nothing in the cache has, on a root not mapped
            gone.storage_root = "other";
            gone.storage_root_id = 2;
            tc.verifyError(@() labclient.FileCache.load(gone, loader), "labclient:FileCache:NotAvailable");
            tc.verifyError(@() labclient.FileCache.load(a, @FileCacheTests.failingLoad), "x:y", ...
                "what the loader throws is passed on");
        end

        function memoryCacheKeepsTheRecentlyUsedUnderItsLimit(tc)
            m = labclient.MemoryCache.instance();
            tc.verifySameHandle(labclient.MemoryCache.instance(), m, "one per MATLAB");
            m.reset();
            limit = 2000;                       % a double 1x100 is 800 bytes
            tc.verifyTrue(m.put("a|x", ones(1, 100), limit));
            tc.verifyTrue(m.put("b|x", 2 * ones(1, 100), limit));
            [tf, v] = m.get("a|x");             % a used more recently than b
            tc.verifyTrue(tf);
            tc.verifyEqual(v, ones(1, 100));
            tc.verifyTrue(m.put("c|x", 3 * ones(1, 100), limit));
            tc.verifyFalse(m.get("b|x"), "the least recently used goes");
            tc.verifyTrue(m.get("a|x"));
            tc.verifyTrue(m.get("c|x"));
            tc.verifyFalse(m.put("big", ones(1, 1000), limit), "larger than the limit: not kept");
            tc.verifyFalse(m.get("big"));
            tc.verifyTrue(m.get("a|x"), "and nothing evicted for it");
            s = m.status();
            tc.verifyEqual(s.Count, 2);
            tc.verifyGreaterThan(s.Bytes, 0);
            tc.verifyLessThanOrEqual(s.Bytes, limit);
            m.drop("a|");
            tc.verifyFalse(m.get("a|x"));
            tc.verifyTrue(m.get("c|x"));
            m.reset();
            tc.verifyEqual(m.status().Count, 0);
            tc.verifyGreaterThan(labclient.MemoryCache.defaultLimitBytes(), 0);
        end

        function pinUnpinRemoveAndRemoveAll(tc)
            tc.cacheOn();
            a = tc.artifact("SUBJ-1/s1/a.dat", FileCacheTests.someBytes(100, 160));
            b = tc.artifact("SUBJ-1/s1/b.dat", FileCacheTests.someBytes(100, 161));
            labclient.FileCache.prefetch([a.artifact_id; b.artifact_id]);
            tc.assertEqual(height(tc.listed()), 2);
            tc.verifyEqual(labclient.FileCache.pin([a.artifact_id; b.artifact_id]), 2);
            tc.verifyEqual(labclient.FileCache.status().Pinned, 2);
            tc.verifyEqual(labclient.FileCache.unpin(a), 1);
            tc.verifyEqual(labclient.FileCache.unpin(tc.keyOf(b)), 1, "by key");
            tc.verifyEqual(labclient.FileCache.status().Pinned, 0);
            labclient.FileCache.pin(b);
            T = tc.listed();
            tc.verifyTrue(logical(T.pinned(string(T.relative_path) == b.relative_path)));
            local = string(T.local(string(T.relative_path) == b.relative_path));
            tc.verifyEqual(labclient.FileCache.remove(b), 1, "a pinned entry too: asked for");
            tc.verifyFalse(isfile(local), "its file goes with it");
            tc.verifyEqual(height(tc.listed()), 1);
            labclient.FileCache.pin(a);
            tc.verifyEqual(labclient.FileCache.removeAll(), 1);
            tc.verifyEqual(height(tc.listed()), 0);
            tc.verifyEqual(tc.filesUnder(fullfile(tc.cache(), "files")), 0);
        end

        function verifyRemovesACorruptedCopyAndKeepsAGoodOne(tc)
            tc.cacheOn();
            good = tc.artifact("SUBJ-1/s1/good.dat", FileCacheTests.someBytes(200, 170));
            bad = tc.artifact("SUBJ-1/s1/bad.dat", FileCacheTests.someBytes(200, 171));
            labclient.FileCache.prefetch([good, bad]);
            tc.setMember(tc.keyOf(good), "verified_at", '"2020-01-01T00:00:00Z"');
            p = labclient.FileCache.pathOf(bad, Fetch=false);
            tc.overwrite(p, FileCacheTests.someBytes(200, 172));   % same size
            R = labclient.FileCache.verify(Level="hash");
            tc.verifyEqual(height(R), 2);
            tc.verifyEqual(string(R.result(string(R.relative_path) == good.relative_path)), "ok");
            tc.verifyEqual(string(R.result(string(R.relative_path) == bad.relative_path)), "removed");
            tc.verifyNotEqual(string(R.why(string(R.relative_path) == bad.relative_path)), "");
            tc.verifyTrue(tc.isListed(good));
            tc.verifyFalse(tc.isListed(bad));
            tc.verifyFalse(isfile(p));
            tc.verifyNotEqual(string(tc.entry(tc.keyOf(good)).verified_at), "2020-01-01T00:00:00Z", ...
                "a passed hash check is noted");
        end

        function statusAndAnEmptyList(tc)
            T = labclient.FileCache.list();
            tc.verifyEqual(height(T), 0);
            tc.verifyEqual(string(T.Properties.VariableNames), ["key" "root" "relative_path" "size" "role" ...
                "subject_id" "session_id" "pinned" "stale" "stale_why" "last_used_at" "fetched_at" ...
                "verified_at" "local"]);
            s = labclient.FileCache.status();
            tc.verifyFalse(logical(s.Enabled));
            tc.verifyEqual(s.Files, 0);

            tc.cacheOn(struct("LimitGB", 1));
            a = tc.artifact("SUBJ-1/s1/raw.dat", FileCacheTests.someBytes(250, 180));
            labclient.FileCache.fetch(a);
            labclient.FileCache.pin(a);
            s = labclient.FileCache.status();
            for f = ["Enabled" "Disk" "Memory" "Folder" "Problem" "Warning" "Files" "UsedBytes" "LimitBytes" ...
                    "FreeBytes" "Pinned" "Stale" "MemoryBytes" "MemoryLimitBytes"]
                tc.verifyTrue(isfield(s, f), "status has " + f);
            end
            tc.verifyTrue(logical(s.Enabled));
            tc.verifyTrue(logical(s.Disk));
            tc.verifyFalse(logical(s.Memory), "Layers disk");
            tc.verifyTrue(FileCacheTests.same(s.Folder, tc.cache()));
            tc.verifyEqual(string(s.Problem), "");
            tc.verifyEqual(s.Files, 1);
            tc.verifyEqual(s.UsedBytes, 250);
            tc.verifyEqual(s.LimitBytes, 2^30, "AbsTol", 1);
            tc.verifyEqual(s.Pinned, 1);
            tc.verifyEqual(s.Stale, 0);
            T = labclient.FileCache.list();
            tc.verifyEqual(height(T), 1);
            tc.verifyEqual(string(T.key), tc.keyOf(a));
            tc.verifyEqual(string(T.root), "nas");
            tc.verifyEqual(double(T.size), 250);
            tc.verifyEqual(string(T.role), "raw");
            tc.verifyTrue(isfile(string(T.local)));
        end

        function cacheSettingsAreChecked(tc)
            s = labclient.Settings.load();
            tc.verifyEqual(s.Cache, labclient.Settings.cacheDefaults(), "nothing saved: the defaults");
            tc.verifyFalse(s.Cache.Enabled, "off by default");
            c = labclient.Settings.cacheDefaults();
            c.Enabled = true;
            c.Folder = string(fullfile(tempdir, "labcache"));
            c.Layers = "both";
            c.Fetch = "prefetch only";
            c.Unit = "folder";
            c.LimitGB = 50;
            c.MinFreeGB = 5;
            c.MaxAgeDays = 30;
            c.Recheck = "hash";
            c.RecheckEveryDays = 7;
            c.IncludeRoles = ["raw" "spikes"];
            c.ExcludeRoles = "lfp";
            c.MaxFileGB = 10;
            c.MemoryLimitGB = 2;
            s.Cache = c;
            labclient.Settings.save(s);
            tc.verifyEqual(labclient.Settings.load().Cache, c, "round trip");

            bad = s;
            bad.Cache.Layers = "x";
            tc.verifyError(@() labclient.Settings.save(bad), "labclient:Settings:Invalid");
            bad = s;
            bad.Cache.LimitGB = 0;
            tc.verifyError(@() labclient.Settings.save(bad), "labclient:Settings:Invalid");

            stored = labclient.Prefs.getpref(labclient.Settings.Name);
            stored.Cache = struct("Enabled", true, "Recheck", "sometimes");   % written by something else
            labclient.Prefs.setpref(labclient.Settings.Name, stored);
            t = labclient.Settings.load();
            tc.verifyEqual(t.Cache, labclient.Settings.cacheDefaults(), "a bad stored Cache: the defaults");
            tc.verifyEqual(t.Server, "labdb.test", "the other fields kept");
            stored.Cache = "on";
            labclient.Prefs.setpref(labclient.Settings.Name, stored);
            tc.verifyEqual(labclient.Settings.load().Cache, labclient.Settings.cacheDefaults());
        end
    end
end
