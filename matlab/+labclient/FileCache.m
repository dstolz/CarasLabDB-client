classdef FileCache
    % labclient.FileCache  Copies of registered files kept on this computer, for programs that read from a slow storage root.
    %   A file the lab database describes (storage root, path, checksum)
    %   may live on a NAS that is slow to read or out of reach. The local
    %   cache keeps a copy of it on this computer's own disk, and the bytes
    %   it serves are always the bytes the database describes: a copy is
    %   hashed against the row's checksum when it is fetched. It only reads:
    %   it never writes to the storage root or to the database, and nothing
    %   in it waits for the database or fails because of it. It is off by
    %   default; the settings are Cache in labclient.Settings. One cache per
    %   computer, shared by every program and MATLAB on it.
    %
    %     p = labclient.FileCache.pathOf(a)          % where to read the file: the cache, else the NAS, else ""
    %     [p, info] = labclient.FileCache.fetch(a)   % bring it into the cache now
    %     [f, info] = labclient.FileCache.folder(root, prefix)   % a folder's registered files
    %     R = labclient.FileCache.prefetch(A, Progress=, Cancel=)
    %     v = labclient.FileCache.load(a, @loader, Key=)   % read once, kept in memory
    %     b = labclient.FileCache.bytes(a)           % the file's bytes (uint8 column)
    %     [e, found] = labclient.FileCache.entryAt(root, relativePath)
    %     n = labclient.FileCache.pin(a), unpin(a), remove(a), removeAll()
    %     r = labclient.FileCache.tidy()             % evict to the limits, clear leftovers
    %     R = labclient.FileCache.verify(Level="hash")
    %     T = labclient.FileCache.list()
    %     s = labclient.FileCache.status()
    %     r = labclient.FileCache.refresh(Budget=10) % ask the database which files are still described
    %     c = labclient.FileCache.config(s)          % the settings, the folder resolved
    %     [problem, warning] = labclient.FileCache.folderProblem(folder, s)
    %
    %   An artifact A is an artifact id (text), or a 1-row table or scalar
    %   struct with any of artifact_id, storage_root (the root's name; also
    %   root or storage_root_name), storage_root_id, relative_path,
    %   checksum, checksum_algo (default "sha256"), size_bytes, role,
    %   subject_id, session_id: a row of CarasLabDB.getArtifacts works as
    %   it is. A missing string, [] or NaN is "not given". What is not given
    %   is found by the artifact id in the cache itself, else asked of the
    %   lab database when it answers within 2 seconds. A root's name is
    %   found from its id by roots.json (the names the database last
    %   gave), then the markers of the mapped roots that are there, then
    %   the database.
    %
    %   The folder (Cache.Folder, "" = filecache in labclient.DB.folder())
    %   has the layout of format caraslabdb-filecache/1 (docs/architecture.md
    %   section 7, shared by the Python and R clients):
    %
    %     format.json                         {"format":"caraslabdb-filecache/1"}
    %     files/<root>/<relative_path>        the version in force of a path
    %     versions/<16 hex>/<root>/<path>     another version of the same path
    %     index/<key(1:2)>/<key>.json         one entry per cached file
    %     byid/<id(1:2)>/<artifact_id>        the key of the artifact's file
    %     locks/<key>/owner.json              a fetch in progress (mkdir is the claim)
    %     tmp/<token>.partial                 a copy in progress
    %     roots.json                          storage root id -> name, as the database last said
    %
    %   key is the SHA-256 of "<root>|<relative_path>|<algo>|<checksum>".
    %   An entry is written atomically and read from disk at every use, so
    %   every MATLAB on the computer sees the same; a copy is read-only.
    %
    %   Rules:
    %     - Bytes enter only by a fetch: copied to tmp/, hashed, compared
    %       with the row's checksum, then renamed into place. A size or
    %       checksum that differs is labclient:FileCache:Mismatch; nothing
    %       is kept and nothing is written to the database. The bytes come
    %       from a copy of the same file kept here already when there is
    %       one (the storage root then need not be reachable), else from
    %       the storage root.
    %     - Two MATLABs never fetch one file at once: the first to create
    %       locks/<key> fetches it, the other is told "busy". A claim whose
    %       MATLAB stopped is taken over.
    %     - Whether a copy is still the file is the Recheck setting: none,
    %       size, size and modification time, or hash (again after
    %       RecheckEveryDays). A copy that fails is removed and fetched again.
    %     - Room is made by removing stale entries first, then the least
    %       recently used; a pinned entry is never removed to make room or
    %       for its age. Sizes in GB are of 2^30 bytes.
    %     - refresh marks an entry stale when no present row of the database
    %       describes its file any more; a stale copy is served only to a
    %       request that names one of the entry's artifact ids.
    %     - Unit "folder": a file fetched on demand brings the other
    %       registered files of its folder with it.
    %     - The folder must not be inside a storage root (refused); a folder
    %       a cloud client syncs is warned about. On Windows a path over
    %       MaxPathWindows characters is refused with its reason.
    %     - Nothing here throws but labclient:FileCache:Mismatch (pathOf,
    %       fetch, load, bytes), labclient:FileCache:BadArtifact (an argument
    %       of a kind that names no artifact), labclient:FileCache:NotAvailable
    %       (load, bytes) and what a loader given to load throws.
    %
    %   See also labclient.Settings, labclient.MemoryCache, labclient.Roots, labclient.DB.

    properties (Constant)
        Format = "caraslabdb-filecache/1"
        MaxPathWindows = 259          % the longest path Windows opens without long-path support
        ChecksumFolderDigits = 16     % digits of the checksum that name a folder of versions/
    end

    properties (Constant, Access = private)
        GB = 2^30
        TimeFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        Clouds = ["google drive" "googledrive" "my drive" "dropbox" "iclouddrive" "icloud drive" "box" "box sync"]
        ListColumns = {'key', 'root', 'relative_path', 'size', 'role', 'subject_id', 'session_id', ...
            'pinned', 'stale', 'stale_why', 'last_used_at', 'fetched_at', 'verified_at', 'local'}
    end

    methods (Static)
        function c = config(s)
            %config  The cache settings of S (default labclient.Settings.load()), resolved.
            %   C is S.Cache plus Folder (resolved), Settings (S), Disk and
            %   Memory (the layers in use), Problem ("" or why the folder
            %   cannot be used; a problem turns Disk off) and Warning.
            if nargin < 1 || isempty(s)
                s = labclient.Settings.load();
            end
            if isfield(s, "Cache") && isstruct(s.Cache)
                c = s.Cache;
            else
                c = labclient.Settings.cacheDefaults();
            end
            d = labclient.Settings.cacheDefaults();
            for f = reshape(string(fieldnames(d)), 1, [])
                if ~isfield(c, f); c.(f) = d.(f); end
            end
            if strlength(string(c.Folder)) == 0
                c.Folder = string(fullfile(labclient.DB.folder(), "filecache"));
            else
                c.Folder = string(c.Folder);
            end
            c.Settings = s;
            [c.Problem, c.Warning] = labclient.FileCache.folderProblem(c.Folder, s);
            c.Disk = logical(c.Enabled) && any(string(c.Layers) == ["disk" "both"]) && c.Problem == "";
            c.Memory = logical(c.Enabled) && any(string(c.Layers) == ["memory" "both"]);
        end

        function [problem, warn] = folderProblem(folder, s)
            %folderProblem  Why FOLDER cannot hold the cache (PROBLEM), and whether it looks synced (WARN); "" for none.
            %   PROBLEM: FOLDER is a mapped storage root, is inside one, or
            %   holds one. WARN: FOLDER is under a folder a cloud client
            %   syncs or backs up (OneDrive, Google Drive, Dropbox, iCloud,
            %   Box; on macOS anything under ~/Library/CloudStorage or
            %   ~/Library/Mobile Documents). Paths are compared with
            %   labclient.pathKey (case ignored where paths ignore it).
            %   Never an error.
            problem = "";
            warn = "";
            try
                folder = string(folder);
                f = labclient.pathKey(folder);
                if nargin >= 2 && isstruct(s) && isfield(s, "Roots")
                    for k = 1:numel(s.Roots)
                        rk = labclient.pathKey(strtrim(string(s.Roots(k).Path)));
                        if rk == ""; continue; end
                        name = string(s.Roots(k).Name);
                        if f == rk || startsWith(f, rk + "/")
                            problem = "the cache folder " + folder + " is inside storage root " + name + ...
                                " (" + string(s.Roots(k).Path) + "): choose a folder on this computer's own disk";
                            return
                        elseif startsWith(rk, f + "/")
                            problem = "the cache folder " + folder + " holds storage root " + name + ...
                                " (" + string(s.Roots(k).Path) + "): choose a folder on this computer's own disk";
                            return
                        end
                    end
                end
                why = "";
                for v = ["OneDrive" "OneDriveCommercial" "OneDriveConsumer"]
                    e = string(getenv(v));
                    if e == ""; continue; end
                    ek = labclient.pathKey(e);
                    if f == ek || startsWith(f, ek + "/")
                        why = "it is under " + e;
                        break
                    end
                end
                home = regexprep(string(getenv("HOME")), "[\\/]+$", "");
                if why == "" && home ~= ""
                    % macOS: OneDrive, Google Drive, Dropbox and Box sync under
                    % Library/CloudStorage, iCloud Drive under Library/Mobile Documents
                    for sub = ["Library/CloudStorage" "Library/Mobile Documents"]
                        sk = labclient.pathKey(home + "/" + sub);
                        if f == sk || startsWith(f, sk + "/")
                            why = "it is under " + string(fullfile(home, sub));
                            break
                        end
                    end
                end
                if why == ""
                    parts = split(f, "/");
                    for k = 1:numel(parts)
                        p = lower(strtrim(parts(k)));
                        if startsWith(p, "onedrive") || any(p == labclient.FileCache.Clouds)
                            why = "a folder of its path is " + parts(k);
                            break
                        end
                    end
                end
                if why ~= ""
                    warn = "the cache folder " + folder + " looks synced or backed up by a cloud service (" + ...
                        why + "): choose a folder that is not synced, or every cached file is uploaded again";
                end
            catch
            end
        end

        function [p, info] = pathOf(a, opts)
            %pathOf  The path to read file A from: the local cache, else the storage root, else "".
            %   A hit in the cache gives its path (Where "cache"). A miss is
            %   fetched when Fetch is true (default: the Fetch setting is
            %   "on demand"); when it is not fetched, or the fetch was
            %   refused, the path on the storage root is given when the root
            %   is mapped here, its marker is right and the file is there
            %   (Where "nas"); else "" (Where "none"). A stale entry asked
            %   for without one of its artifact ids gives "" (Where "none",
            %   Why its stale_why). INFO: Where, Why (why not from the
            %   cache), Key, Stale (a stale copy served to its artifact id),
            %   Fetched. Throws only labclient:FileCache:Mismatch (the copy
            %   is not the file the database describes) and
            %   labclient:FileCache:BadArtifact.
            arguments
                a
                opts.Fetch = []
            end
            [c, r, p, info] = labclient.FileCache.begin(a);
            if isempty(r)
                return
            end
            doFetch = c.Fetch == "on demand";
            if ~isempty(opts.Fetch)
                doFetch = logical(opts.Fetch(1));
            end
            [p, info] = labclient.FileCache.serve(r, c, doFetch, true);
        end

        function [p, info] = fetch(a)
            %fetch  Bring file A into the local cache now, whatever the Fetch setting says.
            %   The outputs of pathOf; P is "" (Where "none", Why says why)
            %   when the cache refused it. Throws only Mismatch and BadArtifact.
            [c, r, p, info] = labclient.FileCache.begin(a);
            if isempty(r)
                return
            end
            [p, info] = labclient.FileCache.serve(r, c, true, false);
        end

        function [f, info] = folder(root, prefix, opts)
            %folder  The local folder of PREFIX on storage root ROOT, with its registered files fetched.
            %   F is <cache>/files/<root>/<prefix> ("" when the disk layer
            %   is off). When Fetch is true (default: the Fetch setting is
            %   "on demand") and the lab database answers, every present
            %   registered file under PREFIX is fetched. INFO: Files (table
            %   relative_path, result, why; results as prefetch gives them),
            %   Complete (the database was asked and every such file is in
            %   the cache now), Why. Progress and Cancel as for prefetch.
            %   Never throws.
            arguments
                root
                prefix
                opts.Fetch = []
                opts.Progress = []
                opts.Cancel = []
            end
            f = "";
            info = struct("Files", labclient.FileCache.noFolderRows(), "Complete", false, "Why", "");
            try
                c = labclient.FileCache.config();
                root = labclient.FileCache.textValue(root);
                prefix = labclient.FileCache.normalPath(labclient.FileCache.textValue(prefix));
                if root == "" || prefix == ""
                    info.Why = "name a storage root and a folder below it";
                    return
                end
                unsafe = labclient.FileCache.unsafeWhy(root, prefix);
                if unsafe ~= ""
                    info.Why = unsafe;
                    return
                end
                if ~c.Disk
                    info.Why = labclient.FileCache.offWhy(c);
                    return
                end
                f = labclient.FileCache.localFile(c.Folder, "files/" + root + "/" + prefix);
                doFetch = c.Fetch == "on demand";
                if ~isempty(opts.Fetch)
                    doFetch = logical(opts.Fetch(1));
                end
                if ~doFetch
                    info.Why = "nothing was fetched: files are fetched into the local cache only by a prefetch (the Fetch setting)";
                    return
                end
                b = labclient.FileCache.quickBackend();
                if isempty(b)
                    info.Why = "the lab database cannot be reached to list the folder's files: " + ...
                        string(labclient.DB.status().Message);
                    return
                end
                rootId = labclient.FileCache.rootIdOf(root, c, b);
                if isnan(rootId)
                    info.Why = "the lab database has no storage root " + root;
                    return
                end
                try
                    T = b.artifacts(struct("StorageRootId", rootId, "PathPrefix", prefix + "/", "PresentOnly", true));
                catch ME
                    labclient.FileCache.noteLost(ME);
                    info.Why = "the lab database could not list the folder's files: " + string(ME.message);
                    return
                end
                if ~istable(T)
                    T = table();
                end
                n = height(T);
                rel = strings(n, 1);
                res = strings(n, 1);
                why = strings(n, 1);
                stopped = false;
                for k = 1:n
                    row = table2struct(T(k, :));
                    row.storage_root = root;
                    rel(k) = labclient.FileCache.normalPath(labclient.FileCache.textValue( ...
                        labclient.FileCache.fieldOf(row, "relative_path")));
                    if ~stopped && labclient.FileCache.cancelled(opts.Cancel)
                        stopped = true;
                    end
                    if stopped
                        res(k) = "cancelled";
                        why(k) = "the prefetch was cancelled";
                        continue
                    end
                    labclient.FileCache.progress(opts.Progress, k, n, rel(k));
                    [res(k), why(k)] = labclient.FileCache.obtainResult(row, c);
                end
                info.Files = table(rel, res, why, 'VariableNames', {'relative_path', 'result', 'why'});
                info.Complete = all(res == "cached" | res == "fetched");
                if ~info.Complete
                    info.Why = sprintf("%d of %d file(s) are not in the local cache", ...
                        sum(~(res == "cached" | res == "fetched")), n);
                end
            catch ME
                info.Why = "the folder could not be brought into the local cache: " + string(ME.message);
            end
        end

        function R = prefetch(A, opts)
            %prefetch  Fetch every file of A (a table, a struct array or artifact ids) into the local cache.
            %   Goes on past a file that fails. R: a row per file,
            %   artifact_id, relative_path, result ("cached" already there,
            %   "fetched", "refused", "mismatch", "busy", "cancelled") and
            %   why. Progress(k, n, relative_path) is called before each
            %   file; Cancel() returning true stops it. Never throws.
            arguments
                A
                opts.Progress = []
                opts.Cancel = []
            end
            R = labclient.FileCache.noPrefetchRows();
            try
                items = labclient.FileCache.itemsOf(A);
            catch ME
                R = table("", "", "refused", string(ME.message), ...
                    'VariableNames', {'artifact_id', 'relative_path', 'result', 'why'});
                return
            end
            n = numel(items);
            ids = strings(n, 1);
            rel = strings(n, 1);
            res = strings(n, 1);
            why = strings(n, 1);
            stopped = false;
            try
                c = labclient.FileCache.config();
            catch ME
                res(:) = "refused";
                why(:) = "the cache settings cannot be read: " + string(ME.message);
                R = table(ids, rel, res, why, 'VariableNames', {'artifact_id', 'relative_path', 'result', 'why'});
                return
            end
            for k = 1:n
                item = items{k};
                [ids(k), rel(k)] = labclient.FileCache.namesOf(item);
                if ~stopped && labclient.FileCache.cancelled(opts.Cancel)
                    stopped = true;
                end
                if stopped
                    res(k) = "cancelled";
                    why(k) = "the prefetch was cancelled";
                    continue
                end
                labclient.FileCache.progress(opts.Progress, k, n, rel(k));
                [res(k), why(k), r] = labclient.FileCache.obtainResult(item, c);
                if ~isempty(r)
                    if ids(k) == ""; ids(k) = r.ArtifactId; end
                    if rel(k) == ""; rel(k) = r.Rel; end
                end
            end
            R = table(ids, rel, res, why, 'VariableNames', {'artifact_id', 'relative_path', 'result', 'why'});
        end

        function [e, found] = entryAt(root, relativePath)
            %entryAt  The entry in force (not stale) for RELATIVEPATH on storage root ROOT; reads only the cache.
            %   FOUND is false (E empty) when the cache holds no such file.
            %   A copy under files/ is preferred to one under versions/.
            e = [];
            found = false;
            try
                c = labclient.FileCache.config();
                root = labclient.FileCache.textValue(root);
                rel = labclient.FileCache.normalPath(labclient.FileCache.textValue(relativePath));
                E = labclient.FileCache.allEntries(c.Folder);
                best = 0;
                for k = 1:numel(E)
                    x = E(k);
                    if x.stale || x.root ~= root; continue; end
                    if ~labclient.FileCache.samePath(x.relative_path, rel); continue; end
                    if best == 0 || (startsWith(x.local, "files/") && ~startsWith(E(best).local, "files/"))
                        best = k;
                    end
                end
                if best > 0
                    e = E(best);
                    found = true;
                end
            catch
                e = [];
                found = false;
            end
        end

        function v = load(a, loader, opts)
            %load  LOADER(path) of file A, kept in memory when the memory layer is on.
            %   With the memory layer on, a value kept for (the file, the
            %   loader, Key) is returned without reading the file; else the
            %   file is found as pathOf finds it, LOADER reads it and the
            %   result is kept (within MemoryLimitGB). With it off LOADER is
            %   called every time. Throws labclient:FileCache:NotAvailable
            %   when the file cannot be found, and what LOADER throws.
            arguments
                a
                loader (1,1) function_handle
                opts.Key (1,1) string = ""
            end
            v = labclient.FileCache.loadWith(a, loader, string(func2str(loader)), opts.Key);
        end

        function b = bytes(a)
            %bytes  The bytes of file A as a uint8 column; the rules of load.
            b = labclient.FileCache.loadWith(a, @(p) labclient.FileCache.readAll(p), "bytes", "");
        end

        function n = pin(a)
            %pin  Keep the entries of A (artifacts as for prefetch, or keys) when room is made; N found.
            n = labclient.FileCache.setPinned(a, true);
        end

        function n = unpin(a)
            %unpin  Let the entries of A be removed to make room again; N found.
            n = labclient.FileCache.setPinned(a, false);
        end

        function n = remove(a)
            %remove  Delete the entries of A and their copies, pinned ones too; N removed.
            n = 0;
            try
                c = labclient.FileCache.config();
                keys = labclient.FileCache.keysOf(a, c);
                for k = 1:numel(keys)
                    e = labclient.FileCache.readEntry(labclient.FileCache.indexFile(c.Folder, keys(k)));
                    if isempty(e); continue; end
                    if labclient.FileCache.removeEntry(c.Folder, e)
                        n = n + 1;
                    end
                end
            catch
            end
        end

        function n = removeAll()
            %removeAll  Delete every entry and every copy, pinned ones too; N entries removed.
            n = 0;
            try
                c = labclient.FileCache.config();
                E = labclient.FileCache.allEntries(c.Folder);
                for k = 1:numel(E)
                    if labclient.FileCache.removeEntry(c.Folder, E(k))
                        n = n + 1;
                    end
                end
                for d = ["files" "versions" "index" "byid" "tmp"]
                    labclient.FileCache.clearFolder(fullfile(c.Folder, d));
                end
            catch
            end
        end

        function r = tidy()
            %tidy  Remove entries to the limits and MaxAgeDays, and leftovers of copies and claims.
            %   An unpinned entry not used for MaxAgeDays is removed; then
            %   entries are removed (stale first, then least recently used)
            %   until LimitGB and MinFreeGB hold. Copies in tmp/ older than
            %   an hour and claims whose MATLAB stopped are deleted. R:
            %   Removed (entries), FreedBytes, Kept, Message. Never throws.
            r = struct("Removed", 0, "FreedBytes", 0, "Kept", 0, "Message", "");
            try
                c = labclient.FileCache.config();
                if ~isfolder(c.Folder)
                    r.Message = "The local cache holds no file.";
                    return
                end
                % copies left by a MATLAB that stopped while it copied
                d = dir(fullfile(c.Folder, "tmp", "*.partial"));
                for k = 1:numel(d)
                    if (labclient.FileCache.nowNum() - d(k).datenum) * 24 > 1
                        labclient.FileCache.deleteFile(string(fullfile(d(k).folder, d(k).name)));
                    end
                end
                % claims whose MATLAB stopped
                locks = fullfile(c.Folder, "locks");
                if isfolder(locks)
                    d = dir(locks);
                    d = d([d.isdir] & ~ismember({d.name}, {'.', '..'}));
                    for k = 1:numel(d)
                        if labclient.FileCache.lockIsStale(locks, string(d(k).name))
                            labclient.FileCache.removeFolder(fullfile(locks, d(k).name));
                        end
                    end
                end
                % entries not used for MaxAgeDays
                if c.MaxAgeDays > 0
                    E = labclient.FileCache.allEntries(c.Folder);
                    for k = 1:numel(E)
                        e = E(k);
                        if e.pinned; continue; end
                        t = e.last_used_at;
                        if t == ""; t = e.fetched_at; end
                        if labclient.FileCache.ageDays(t) > c.MaxAgeDays
                            if labclient.FileCache.removeEntry(c.Folder, e)
                                r.Removed = r.Removed + 1;
                                r.FreedBytes = r.FreedBytes + labclient.FileCache.zeroNaN(e.local_bytes);
                            end
                        end
                    end
                end
                % the limits
                [ok, why, removed, freed] = labclient.FileCache.makeRoom(c, 0, "");
                r.Removed = r.Removed + removed;
                r.FreedBytes = r.FreedBytes + freed;
                r.Kept = numel(labclient.FileCache.allEntries(c.Folder));
                r.Message = string(sprintf("%d file(s) removed (%.1f GB), %d kept.", r.Removed, ...
                    r.FreedBytes / labclient.FileCache.GB, r.Kept));
                if ~ok
                    r.Message = r.Message + " The limits are still passed: " + why + ".";
                end
            catch ME
                r.Message = "The local cache could not be tidied: " + string(ME.message);
            end
        end

        function R = verify(opts)
            %verify  Check every copy now at LEVEL ("size", "size+mtime" or "hash"); a copy that fails is removed.
            %   R: key, relative_path, result ("ok" | "removed"), why. A
            %   hash that passes sets verified_at. Never throws.
            arguments
                opts.Level (1,1) string {mustBeMember(opts.Level, ["size" "size+mtime" "hash"])} = "hash"
            end
            R = table(strings(0, 1), strings(0, 1), strings(0, 1), strings(0, 1), ...
                'VariableNames', {'key', 'relative_path', 'result', 'why'});
            try
                c = labclient.FileCache.config();
                E = labclient.FileCache.allEntries(c.Folder);
                n = numel(E);
                key = strings(n, 1);
                rel = strings(n, 1);
                res = strings(n, 1);
                why = strings(n, 1);
                for k = 1:n
                    e = E(k);
                    key(k) = e.key;
                    rel(k) = e.relative_path;
                    try
                        [ok, w, e, changed] = labclient.FileCache.recheck(e, c, opts.Level, true);
                    catch ME
                        ok = false;
                        w = "it could not be checked: " + string(ME.message);
                        changed = false;
                    end
                    if ok
                        res(k) = "ok";
                        if changed
                            labclient.FileCache.writeEntry(c.Folder, e);
                        end
                    else
                        labclient.FileCache.removeEntry(c.Folder, e);
                        res(k) = "removed";
                        why(k) = w;
                    end
                end
                R = table(key, rel, res, why, 'VariableNames', {'key', 'relative_path', 'result', 'why'});
            catch
            end
        end

        function T = list()
            %list  One row per entry of the local cache; reads only the cache.
            %   key, root, relative_path, size, role, subject_id,
            %   session_id, pinned, stale, stale_why, last_used_at,
            %   fetched_at, verified_at (text, "" when never) and local (the
            %   copy's full path).
            E = [];
            cacheDir = "";
            try
                c = labclient.FileCache.config();
                cacheDir = c.Folder;
                E = labclient.FileCache.allEntries(c.Folder);
            catch
            end
            n = numel(E);
            sz = zeros(n, 1);
            pinned = false(n, 1);
            stale = false(n, 1);
            local = strings(n, 1);
            for k = 1:n
                sz(k) = E(k).size;
                pinned(k) = E(k).pinned;
                stale(k) = E(k).stale;
                local(k) = labclient.FileCache.localFile(cacheDir, E(k).local);
            end
            col = @(f) labclient.FileCache.columnText(E, f);
            T = table(col("key"), col("root"), col("relative_path"), sz, col("role"), col("subject_id"), ...
                col("session_id"), pinned, stale, col("stale_why"), col("last_used_at"), col("fetched_at"), ...
                col("verified_at"), local, 'VariableNames', labclient.FileCache.ListColumns);
        end

        function s = status()
            %status  What the local cache is and holds; reads only the cache, never throws.
            %   Enabled, Disk, Memory, Folder, Problem, Warning, Files,
            %   UsedBytes, LimitBytes, FreeBytes (NaN unknown), Pinned,
            %   Stale, MemoryBytes, MemoryLimitBytes.
            s = struct("Enabled", false, "Disk", false, "Memory", false, "Folder", "", "Problem", "", ...
                "Warning", "", "Files", 0, "UsedBytes", 0, "LimitBytes", NaN, "FreeBytes", NaN, "Pinned", 0, ...
                "Stale", 0, "MemoryBytes", 0, "MemoryLimitBytes", NaN);
            try
                c = labclient.FileCache.config();
                s.Enabled = logical(c.Enabled);
                s.Disk = c.Disk;
                s.Memory = c.Memory;
                s.Folder = c.Folder;
                s.Problem = c.Problem;
                s.Warning = c.Warning;
                s.LimitBytes = c.LimitGB * labclient.FileCache.GB;
                s.MemoryLimitBytes = labclient.FileCache.memoryLimit(c);
                E = labclient.FileCache.allEntries(c.Folder);
                s.Files = numel(E);
                for k = 1:numel(E)
                    s.UsedBytes = s.UsedBytes + labclient.FileCache.zeroNaN(E(k).local_bytes);
                    s.Pinned = s.Pinned + double(E(k).pinned);
                    s.Stale = s.Stale + double(E(k).stale);
                end
                if isfolder(c.Folder)
                    s.FreeBytes = labclient.FileCache.freeBytes(c.Folder);
                end
                m = labclient.MemoryCache.instance().status();
                s.MemoryBytes = m.Bytes;
            catch
            end
        end

        function r = refresh(opts)
            %refresh  Ask the lab database whether each cached file is still described by a present row.
            %   Entries checked longest ago first, while Budget (seconds)
            %   lasts. A file no present row describes is marked stale; one
            %   that is described gets the artifact ids of its rows. R:
            %   Connected, Checked, Stale (counts), Message. Never throws.
            arguments
                opts.Budget (1,1) double {mustBePositive} = 10
            end
            r = struct("Connected", false, "Checked", 0, "Stale", 0, "Message", "");
            try
                t0 = tic;
                c = labclient.FileCache.config();
                if ~c.Enabled
                    r.Message = "The local cache is off on this computer.";
                    return
                end
                E = labclient.FileCache.allEntries(c.Folder);
                wait = opts.Budget;
                if isfield(c.Settings, "ConnectTimeout")
                    wait = min(wait, c.Settings.ConnectTimeout);
                end
                b = labclient.DB.connect(MaxWait=max(2, wait));
                if isempty(b)
                    r.Message = string(labclient.DB.status().Message);
                    return
                end
                r.Connected = true;
                if isempty(E)
                    r.Message = "The local cache holds no file.";
                    return
                end
                when = zeros(numel(E), 1);
                for k = 1:numel(E)
                    t = labclient.FileCache.parseTime(E(k).checked_at);
                    if isnat(t)
                        when(k) = -Inf;
                    else
                        when(k) = datenum(t); %#ok<DATNM>
                    end
                end
                [~, order] = sort(when);
                ran = false;
                for k = reshape(order, 1, [])
                    if toc(t0) >= opts.Budget
                        ran = true;
                        break
                    end
                    e = E(k);
                    rootId = e.root_id;
                    if isnan(rootId)
                        rootId = labclient.FileCache.rootIdOf(e.root, c, []);
                    end
                    if isnan(rootId)
                        % asked here, not in rootIdOf, which would hide an error: a
                        % database that did not answer must not make a file stale
                        [dbIds, dbNames] = labclient.FileCache.rootsFromDatabase(c, b);
                        j = find(dbNames == e.root, 1);
                        if ~isempty(j); rootId = dbIds(j); end
                    end
                    rows = 0;
                    ids = strings(1, 0);
                    if ~isnan(rootId)
                        T = b.artifacts(struct("StorageRootId", rootId, "RelativePath", e.relative_path, ...
                            "Checksum", e.checksum, "PresentOnly", true));
                        if istable(T) && height(T) > 0
                            rows = height(T);
                            ids = reshape(lower(string(T.artifact_id)), 1, []);
                        end
                    end
                    e2 = labclient.FileCache.readEntry(labclient.FileCache.indexFile(c.Folder, e.key));   % as it is now
                    if isempty(e2); continue; end
                    if rows > 0
                        e2.stale = false;
                        e2.stale_why = "";
                        e2.root_id = rootId;
                        new = unique(ids(~ismember(ids, e2.artifact_ids)), "stable");
                        e2.artifact_ids = [e2.artifact_ids, new];
                        for id = new
                            labclient.FileCache.writePointer(c.Folder, id, e2.key);
                        end
                    else
                        e2.stale = true;
                        if isnan(rootId)
                            e2.stale_why = "the lab database has no storage root " + e2.root;
                        else
                            e2.stale_why = "no present row of the database describes this file any more";
                        end
                        labclient.MemoryCache.instance().drop(e2.key + "|");
                        r.Stale = r.Stale + 1;
                    end
                    e2.checked_at = labclient.FileCache.nowText();
                    labclient.FileCache.writeEntry(c.Folder, e2);
                    r.Checked = r.Checked + 1;
                end
                r.Message = string(sprintf("%d of %d file(s) checked, %d no longer described by the lab database.", ...
                    r.Checked, numel(E), r.Stale));
                if ran
                    r.Message = r.Message + " The time budget ran out before the rest were checked.";
                end
            catch ME
                labclient.FileCache.noteLost(ME);
                r.Message = "The local cache could not be checked against the lab database: " + string(ME.message);
            end
        end
    end

    methods (Static, Access = private)
        % ------------------------------------------------------------------
        % serving

        function [c, r, p, info] = begin(a)
            %begin  The settings and the request of A; R is [] (and INFO says why) when the settings cannot be read.
            %   Passes labclient:FileCache:BadArtifact on; nothing else.
            c = [];
            r = [];
            p = "";
            info = struct("Where", "none", "Why", "", "Key", "", "Stale", false, "Fetched", false);
            try
                c = labclient.FileCache.config();
                r = labclient.FileCache.request(a, c, true);
            catch ME
                if string(ME.identifier) == "labclient:FileCache:BadArtifact"
                    rethrow(ME);
                end
                r = [];
                info.Why = "the local cache cannot be used: " + string(ME.message);
            end
        end

        function [p, info] = serve(r, c, doFetch, nasFallback)
            %serve  The path of request R: the cache (a hit or a fetch), else the storage root when NASFALLBACK.
            %   Throws only labclient:FileCache:Mismatch.
            p = "";
            info = struct("Where", "none", "Why", "", "Key", r.Key, "Stale", false, "Fetched", false);
            res = "";
            if ~c.Disk
                info.Why = labclient.FileCache.offWhy(c);
            elseif ~labclient.FileCache.isComplete(r)
                info.Why = r.Why;
            else
                try
                    [cp, res, why, stale] = labclient.FileCache.obtain(r, c, doFetch);
                catch ME
                    if string(ME.identifier) == "labclient:FileCache:Mismatch"
                        rethrow(ME);   % the one error passed on
                    end
                    cp = "";
                    res = "refused";
                    stale = false;
                    why = "it could not be fetched into the local cache: " + string(ME.message);
                end
                if res == "cached" || res == "fetched"
                    p = cp;
                    info.Where = "cache";
                    info.Stale = stale;
                    info.Fetched = res == "fetched";
                    if info.Fetched && c.Unit == "folder"
                        labclient.FileCache.fetchSiblings(r);
                    end
                    return
                end
                info.Why = why;
            end
            if res == "stale" || ~nasFallback
                return
            end
            try
                [np, nwhy] = labclient.FileCache.nasPath(r, c);
            catch ME
                np = "";
                nwhy = "the storage root could not be looked at: " + string(ME.message);
            end
            if np ~= ""
                p = np;
                info.Where = "nas";
            elseif info.Why == ""
                info.Why = nwhy;
            else
                info.Why = info.Why + "; " + nwhy;
            end
        end

        function [p, res, why, stale] = obtain(r, c, doFetch)
            %obtain  A hit, else a fetch when DOFETCH. RES: cached, fetched, refused, busy, stale, absent.
            p = "";
            why = "";
            stale = false;
            [hp, how, hwhy, e] = labclient.FileCache.hit(r, c);
            if how == "hit"
                p = hp;
                res = "cached";
                stale = e.stale;
                return
            elseif how == "stale"
                res = "stale";
                why = hwhy;
                return
            end
            if ~doFetch
                res = "absent";
                why = "it is not in the local cache, and files are fetched into it only by a prefetch (the Fetch setting)";
                if startsWith(hwhy, "the copy")
                    why = hwhy + "; " + why;
                end
                return
            end
            [p, res, why, stale] = labclient.FileCache.fetchInto(r, c);
        end

        function [res, why, r] = obtainResult(item, c)
            %obtainResult  Fetch ITEM unless it is in the cache, as a prefetch result: never throws.
            res = "refused";
            why = "";
            r = [];
            try
                r = labclient.FileCache.request(item, c, true);
                if ~c.Disk
                    why = labclient.FileCache.offWhy(c);
                    return
                end
                if ~labclient.FileCache.isComplete(r)
                    why = r.Why;
                    return
                end
                [~, res, why] = labclient.FileCache.obtain(r, c, true);
                if res == "stale" || res == "absent"
                    res = "refused";
                end
            catch ME
                if string(ME.identifier) == "labclient:FileCache:Mismatch"
                    res = "mismatch";
                else
                    res = "refused";
                end
                why = string(ME.message);
            end
        end

        function [p, how, why, e] = hit(r, c)
            %hit  The cached copy of R when it passes the Recheck setting. HOW: "hit", "stale" or "miss".
            p = "";
            how = "miss";
            why = "it is not in the local cache";
            e = labclient.FileCache.readEntry(labclient.FileCache.indexFile(c.Folder, r.Key));
            if isempty(e)
                return
            end
            if e.stale && ~(r.ArtifactId ~= "" && any(e.artifact_ids == r.ArtifactId))
                how = "stale";
                why = e.stale_why;
                if why == ""
                    why = "no present row of the database describes this file any more";
                end
                return
            end
            [ok, w, e, changed] = labclient.FileCache.recheck(e, c, c.Recheck, false);
            if ~ok
                labclient.FileCache.removeEntry(c.Folder, e);
                why = "the copy in the local cache was removed: " + w;
                e = [];
                return
            end
            if labclient.FileCache.ageDays(e.last_used_at) > 1 / 24
                e.last_used_at = labclient.FileCache.nowText();
                changed = true;
            end
            if r.ArtifactId ~= "" && ~e.stale && ~any(e.artifact_ids == r.ArtifactId)
                e.artifact_ids(end + 1) = r.ArtifactId;
                labclient.FileCache.writePointer(c.Folder, r.ArtifactId, e.key);
                changed = true;
            end
            if changed
                try
                    labclient.FileCache.writeEntry(c.Folder, e);
                catch
                    % the copy is good; the entry is written at its next use
                end
            end
            p = labclient.FileCache.localFile(c.Folder, e.local);
            how = "hit";
            why = "";
        end

        function [ok, why, e, changed] = recheck(e, c, level, forceHash)
            %recheck  Whether entry E's copy is still the file, at LEVEL ("none", "size", "size+mtime", "hash").
            ok = false;
            changed = false;
            f = labclient.FileCache.localFile(c.Folder, e.local);
            if ~isfile(f)
                why = "the copy is gone from " + f;
                return
            end
            why = "";
            if level == "none"
                ok = true;
                return
            end
            d = dir(f);
            if isempty(d)
                why = "the copy cannot be read";
                return
            end
            if double(d(1).bytes) ~= e.local_bytes
                why = string(sprintf("its size changed (%d bytes, %d expected)", double(d(1).bytes), e.local_bytes));
                return
            end
            if level == "size"
                ok = true;
                return
            end
            dt = abs(labclient.FileCache.mtimeOf(f) - e.local_mtime) / 1000;   % milliseconds, UTC
            if isnan(dt) || dt >= 2
                why = "it was changed after it was fetched (its modification time is not the one recorded)";
                return
            end
            if level == "size+mtime"
                ok = true;
                return
            end
            every = c.RecheckEveryDays;
            if forceHash || every == 0 || labclient.FileCache.ageDays(e.verified_at) > every
                h = labclient.FileCache.hashOf(f, e.algo);
                if h ~= e.checksum
                    why = "its " + upper(e.algo) + " is " + h + ", not " + e.checksum;
                    return
                end
                e.verified_at = labclient.FileCache.nowText();
                changed = true;
            end
            ok = true;
        end

        function fetchSiblings(r)
            %fetchSiblings  Unit "folder": the other registered files of R's folder, when the database is connected.
            try
                if string(labclient.DB.status().State) ~= "connected"
                    return
                end
                k = strfind(r.Rel, "/");
                if isempty(k)
                    return
                end
                parent = extractBefore(r.Rel, k(end));
                labclient.FileCache.folder(r.Root, parent, Fetch=true);
            catch
            end
        end

        function [p, why] = nasPath(r, c)
            %nasPath  Where R is on its storage root here, or "" and why not.
            p = "";
            [src, why] = labclient.FileCache.sourceOf(r, c);
            if why == ""
                p = src;
            end
        end

        function [src, why] = sourceOf(r, c)
            %sourceOf  R's path on its storage root, and "" when it can be read there (else why not).
            src = "";
            if r.Root == "" || r.Rel == ""
                why = "the file is not known: " + r.Why;
                return
            end
            s = c.Settings;
            src = labclient.Roots.resolve(r.Root, r.Rel, s);
            if src == ""
                why = "storage root " + r.Root + " is not mapped on this computer";
                return
            end
            [ok, why] = labclient.Roots.checkMarker(r.Root, s);
            if ~ok
                why = string(why);
                return
            end
            if ~isfile(src)
                why = "the file is not at " + src;
                return
            end
            why = "";
        end

        % ------------------------------------------------------------------
        % the fetch: the only way bytes enter the cache

        function [p, res, why, stale] = fetchInto(r, c)
            %fetchInto  Copy R into the cache (the steps of the format's fetch). RES: fetched, cached, refused, busy, stale.
            p = "";
            res = "refused";
            stale = false;
            why = "";
            if ~c.Disk
                why = labclient.FileCache.offWhy(c);
                return
            end
            if ~labclient.FileCache.isComplete(r)
                why = r.Why;
                return
            end
            E = labclient.FileCache.allEntries(c.Folder);
            twin = labclient.FileCache.twinOf(r, c, E);
            why = labclient.FileCache.refusal(r, c, ~isempty(twin));
            if why ~= ""
                return
            end
            [src, srcWhy] = labclient.FileCache.sourceOf(r, c);
            if srcWhy == ""
                d = dir(src);
                sz = double(d(1).bytes);
                if ~isnan(r.Size) && sz ~= r.Size
                    error("labclient:FileCache:Mismatch", "%s", "The file " + r.Rel + " is " + string(sz) + ...
                        " bytes on " + r.Root + ", the lab database says " + string(r.Size) + ...
                        ". Nothing was copied into the local cache.");
                end
            else
                src = "";
                sz = twin.local_bytes;   % refusal let it through: there is a copy here
            end
            why = labclient.FileCache.sizeRefusal(sz, c);
            if why ~= ""
                return
            end
            % the claim: one MATLAB fetches a file at a time
            [claimed, releaser] = labclient.FileCache.claim(c.Folder, r.Key); %#ok<ASGLU> released when cleared
            if ~claimed
                res = "busy";
                why = "another MATLAB is fetching it";
                return
            end
            % another MATLAB may have finished it meanwhile
            [hp, how, hwhy, e] = labclient.FileCache.hit(r, c);
            if how == "hit"
                p = hp;
                res = "cached";
                stale = e.stale;
                why = "";
                return
            elseif how == "stale"
                res = "stale";
                why = hwhy;
                return
            end
            [ok, why] = labclient.FileCache.makeRoom(c, sz, r.Key);
            if ~ok
                return
            end
            E = labclient.FileCache.allEntries(c.Folder);
            twin = labclient.FileCache.twinOf(r, c, E);
            sources = strings(1, 0);
            kinds = strings(1, 0);
            if ~isempty(twin)
                sources(end + 1) = labclient.FileCache.localFile(c.Folder, twin.local);
                kinds(end + 1) = "local copy";
            end
            if src ~= ""
                sources(end + 1) = src;
                kinds(end + 1) = "nas";
            end
            if isempty(sources)
                why = srcWhy;
                return
            end
            tmpDir = fullfile(c.Folder, "tmp");
            if ~isfolder(tmpDir)
                mkdir(tmpDir);
            end
            why = "it could not be copied into the local cache";
            for k = 1:numel(sources)
                [~, token] = fileparts(tempname);
                partial = string(fullfile(tmpDir, string(token) + ".partial"));
                [okCopy, msg] = copyfile(sources(k), partial, "f");
                if ~okCopy
                    labclient.FileCache.deleteFile(partial);
                    why = "it could not be copied from " + sources(k) + ": " + string(msg);
                    continue
                end
                labclient.FileCache.makeWritable(partial);
                try
                    h = labclient.FileCache.hashOf(partial, r.Algo);
                catch ME
                    labclient.FileCache.deleteFile(partial);
                    why = "its " + upper(r.Algo) + " could not be computed: " + string(ME.message);
                    continue
                end
                if h ~= r.Checksum
                    labclient.FileCache.deleteFile(partial);
                    if kinds(k) == "local copy"
                        labclient.FileCache.removeEntry(c.Folder, twin);   % that copy is not its file any more
                        why = "the copy kept here was not the file any more (removed), and " + srcWhy;
                        continue
                    end
                    error("labclient:FileCache:Mismatch", "%s", "The file " + src + " is not the one the lab " + ...
                        "database describes: its " + upper(r.Algo) + " is " + h + ", the database says " + ...
                        r.Checksum + ". Nothing was kept in the local cache.");
                end
                [local, why] = labclient.FileCache.place(c, r, partial, E);
                if local == ""
                    labclient.FileCache.deleteFile(partial);
                    return
                end
                dest = labclient.FileCache.localFile(c.Folder, local);
                dd = dir(dest);
                stamp = labclient.FileCache.nowText();
                e = labclient.FileCache.blankEntry();
                e.key = r.Key;
                e.root = r.Root;
                e.root_id = r.RootId;
                e.relative_path = r.Rel;
                e.checksum = r.Checksum;
                e.algo = r.Algo;
                e.size = sz;
                if ~isnan(r.Size); e.size = r.Size; end
                e.role = r.Role;
                e.subject_id = r.SubjectId;
                e.session_id = r.SessionId;
                if r.ArtifactId ~= ""
                    e.artifact_ids = r.ArtifactId;
                end
                e.local = local;
                e.local_bytes = double(dd(1).bytes);
                e.local_mtime = labclient.FileCache.mtimeOf(dest);
                e.fetched_at = stamp;
                e.verified_at = stamp;
                e.last_used_at = stamp;
                e.source = kinds(k);
                labclient.FileCache.writeEntry(c.Folder, e);
                for id = e.artifact_ids
                    labclient.FileCache.writePointer(c.Folder, id, e.key);
                end
                labclient.FileCache.writeFormat(c.Folder);
                if ~isnan(r.RootId)
                    labclient.FileCache.rememberRoots(c.Folder, r.RootId, r.Root);
                end
                p = dest;
                res = "fetched";
                why = "";
                return
            end
        end

        function twin = twinOf(r, c, E)
            %twinOf  An entry of E (another path) holding the same bytes as R, whose copy passes a size check; [] when none.
            twin = [];
            for k = 1:numel(E)
                x = E(k);
                if x.key == r.Key || x.algo ~= r.Algo || x.checksum ~= r.Checksum; continue; end
                if ~isnan(r.Size) && x.local_bytes ~= r.Size; continue; end
                lf = labclient.FileCache.localFile(c.Folder, x.local);
                if ~isfile(lf); continue; end
                dx = dir(lf);
                if ~isempty(dx) && double(dx(1).bytes) == x.local_bytes
                    twin = x;
                    return
                end
            end
        end

        function why = refusal(r, c, haveCopy)
            %refusal  Why the cache does not take R (step 1 of the fetch), or "".
            %   HAVECOPY: a copy of the same bytes is here, so the storage
            %   root need not be mapped nor the file be on it.
            why = labclient.FileCache.unsafeWhy(r.Root, r.Rel);
            if why ~= ""
                return
            end
            if r.Role ~= "" && any(c.ExcludeRoles == r.Role)
                why = "files of role " + r.Role + " are not kept in the local cache (the ExcludeRoles setting)";
                return
            end
            if ~isempty(c.IncludeRoles) && ~any(c.IncludeRoles == r.Role)
                shown = r.Role;
                if shown == ""; shown = "(none)"; end
                why = "only files of role " + strjoin(c.IncludeRoles, ", ") + ...
                    " are kept in the local cache (the IncludeRoles setting), and its role is " + shown;
                return
            end
            if ~isnan(r.Size)
                why = labclient.FileCache.sizeRefusal(r.Size, c);
                if why ~= ""
                    return
                end
            end
            if r.Algo == "blake3"
                why = "its checksum is BLAKE3, which cannot be computed here to check the copy";
                return
            end
            if ~any(r.Algo == ["sha256" "md5"])
                why = "its checksum algorithm " + r.Algo + " is not one this client knows";
                return
            end
            if ~haveCopy
                [~, why] = labclient.FileCache.sourceOf(r, c);
                if why ~= ""
                    return
                end
            end
            if ispc
                dest = labclient.FileCache.localFile(c.Folder, "files/" + r.Root + "/" + r.Rel);
                why = labclient.FileCache.lengthWhy(dest);
            end
        end

        function why = sizeRefusal(sz, c)
            %sizeRefusal  Why a file of SZ bytes is not kept (MaxFileGB, LimitGB), or "".
            why = "";
            gb = labclient.FileCache.GB;
            if c.MaxFileGB > 0 && sz > c.MaxFileGB * gb
                why = sprintf("it is %.3g GB, more than the largest file the local cache keeps (MaxFileGB %g)", ...
                    sz / gb, c.MaxFileGB);
            elseif sz > c.LimitGB * gb
                why = sprintf("it is %.3g GB, more than the whole local cache may hold (LimitGB %g)", ...
                    sz / gb, c.LimitGB);
            end
            why = string(why);
        end

        function why = lengthWhy(dest)
            %lengthWhy  Why DEST is too long a path for Windows, or "".
            why = "";
            n = strlength(dest);
            if n > labclient.FileCache.MaxPathWindows
                why = "its place in the local cache, " + dest + ", would be a path of " + string(n) + ...
                    " characters, more than Windows opens (" + string(labclient.FileCache.MaxPathWindows) + ...
                    "): choose a shorter cache folder (the Folder setting, e.g. C:\filecache)";
            end
        end

        function why = unsafeWhy(root, rel)
            %unsafeWhy  Why ROOT and REL cannot name a place inside the cache folder, or "".
            why = "";
            if root == "" || any(contains(root, ["/" "\" ":"])) || any(root == ["." ".."])
                why = "the storage root name " + root + " cannot be a folder name";
                return
            end
            parts = split(rel, "/");
            if any(parts == "..") || any(parts == "") || contains(rel, ":")
                why = "its path " + rel + " cannot be placed inside the local cache";
            end
        end

        function [local, why] = place(c, r, partial, E)
            %place  Move PARTIAL to its place; LOCAL is its path in the cache ("" and WHY when it could not be placed).
            why = "";
            local = "files/" + r.Root + "/" + r.Rel;
            dest = labclient.FileCache.localFile(c.Folder, local);
            if isfile(dest)
                owner = labclient.FileCache.ownerOf(E, local);
                if ~isempty(owner) && owner.key ~= r.Key
                    moved = false;
                    if owner.stale
                        % the version no longer in force goes to versions/
                        vlocal = labclient.FileCache.versionsLocal(owner.checksum, owner.root, owner.relative_path);
                        vdest = labclient.FileCache.localFile(c.Folder, vlocal);
                        if ~(ispc && labclient.FileCache.lengthWhy(vdest) ~= "") && ~isfile(vdest)
                            parent = fileparts(vdest);
                            if ~isfolder(parent); mkdir(parent); end
                            odest = labclient.FileCache.localFile(c.Folder, owner.local);
                            labclient.FileCache.makeWritable(odest);
                            [moved, ~] = movefile(odest, vdest, "f");
                            if moved
                                labclient.FileCache.makeReadOnly(vdest);
                                owner.local = vlocal;
                                labclient.FileCache.writeEntry(c.Folder, owner);
                            else
                                labclient.FileCache.makeReadOnly(odest);
                            end
                        end
                    end
                    if ~moved
                        local = labclient.FileCache.versionsLocal(r.Checksum, r.Root, r.Rel);
                        dest = labclient.FileCache.localFile(c.Folder, local);
                    end
                else
                    labclient.FileCache.makeWritable(dest);
                    labclient.FileCache.deleteFile(dest);   % a file no entry names, or this entry's own
                    if isfile(dest)
                        why = "a file is in the way at " + dest + " and cannot be deleted";
                        local = "";
                        return
                    end
                end
            end
            if startsWith(local, "versions/") && isfile(dest)
                owner = labclient.FileCache.ownerOf(E, local);
                if isempty(owner) || owner.key == r.Key
                    labclient.FileCache.makeWritable(dest);
                    labclient.FileCache.deleteFile(dest);
                end
                if isfile(dest)
                    why = "a file is in the way at " + dest + " and cannot be deleted";
                    local = "";
                    return
                end
            end
            if ispc
                why = labclient.FileCache.lengthWhy(dest);
                if why ~= ""
                    local = "";
                    return
                end
            end
            parent = fileparts(dest);
            if ~isfolder(parent)
                [ok, msg] = mkdir(parent);
                if ~ok
                    why = "the folder " + string(parent) + " cannot be created: " + string(msg);
                    local = "";
                    return
                end
            end
            [ok, msg] = movefile(partial, dest, "f");
            if ~ok
                why = "the copy cannot be moved to " + dest + ": " + string(msg);
                local = "";
                return
            end
            labclient.FileCache.makeReadOnly(dest);
        end

        function owner = ownerOf(E, local)
            %ownerOf  The entry of E whose copy is at LOCAL ([] when none); case is ignored where paths ignore it.
            owner = [];
            lk = labclient.pathKey(local);
            for k = 1:numel(E)
                if labclient.pathKey(E(k).local) == lk
                    owner = E(k);
                    return
                end
            end
        end

        function local = versionsLocal(checksum, root, rel)
            %versionsLocal  The place in versions/ of a version of (ROOT, REL) with CHECKSUM.
            digits = labclient.FileCache.ChecksumFolderDigits;
            checksum = string(checksum);
            if strlength(checksum) > digits
                checksum = extractBefore(checksum, digits + 1);
            end
            local = "versions/" + checksum + "/" + root + "/" + rel;
        end

        function [ok, why, removed, freed] = makeRoom(c, need, keepKey)
            %makeRoom  Remove unpinned entries (stale first, then least recently used) until NEED bytes fit.
            ok = true;
            why = "";
            removed = 0;
            freed = 0;
            gb = labclient.FileCache.GB;
            limit = c.LimitGB * gb;
            minFree = c.MinFreeGB * gb;
            E = labclient.FileCache.allEntries(c.Folder);
            used = 0;
            for k = 1:numel(E)
                used = used + labclient.FileCache.zeroNaN(E(k).local_bytes);
            end
            free = labclient.FileCache.freeBytes(c.Folder);
            fits = used + need <= limit && (isnan(free) || free - need >= minFree);
            if fits
                return
            end
            keep = false(numel(E), 1);
            for k = 1:numel(E)
                keep(k) = ~E(k).pinned && E(k).key ~= keepKey;
            end
            cand = E(keep);
            n = numel(cand);
            staleFlag = zeros(n, 1);
            lastUsed = zeros(n, 1);
            for k = 1:n
                staleFlag(k) = cand(k).stale;
                t = labclient.FileCache.parseTime(cand(k).last_used_at);
                if isnat(t)
                    lastUsed(k) = -Inf;
                else
                    lastUsed(k) = datenum(t); %#ok<DATNM>
                end
            end
            [~, order] = sortrows([-staleFlag, lastUsed]);
            for k = reshape(order, 1, [])
                x = cand(k);
                if labclient.FileCache.removeEntry(c.Folder, x)
                    removed = removed + 1;
                    b = labclient.FileCache.zeroNaN(x.local_bytes);
                    freed = freed + b;
                    used = used - b;
                    free = labclient.FileCache.freeBytes(c.Folder);
                    fits = used + need <= limit && (isnan(free) || free - need >= minFree);
                    if fits
                        return
                    end
                end
            end
            ok = false;
            why = sprintf("no room: the local cache holds %.3g GB of the %g GB it may hold", used / gb, c.LimitGB);
            if ~isnan(free)
                why = [why sprintf(" and the disk has %.3g GB free, of which %g GB are kept free", free / gb, c.MinFreeGB)];
            end
            why = string(why) + string(sprintf(", and %.3g GB more are needed: unpin files or raise the limits", need / gb));
        end

        % ------------------------------------------------------------------
        % claims

        function [ok, releaser] = claim(cacheDir, key)
            %claim  Create locks/<KEY> (an atomic mkdir); RELEASER removes it when cleared.
            ok = false;
            releaser = [];
            locks = fullfile(cacheDir, "locks");
            if ~isfolder(locks)
                mkdir(locks);
            end
            d = string(fullfile(locks, key));
            for attempt = 1:2
                [st, ~, msgId] = mkdir(d);
                if st && isempty(msgId)
                    ok = true;
                    releaser = onCleanup(@() labclient.FileCache.removeFolder(d));
                    try
                        o = struct("pid", labclient.FileCache.pid(), "host", char(labclient.FileCache.host()), ...
                            "started", char(labclient.FileCache.nowText()));
                        writeJsonFile(fullfile(d, "owner.json"), o);
                    catch
                    end
                    return
                end
                if attempt == 1 && labclient.FileCache.lockIsStale(locks, key)
                    labclient.FileCache.removeFolder(d);
                    continue
                end
                return
            end
        end

        function tf = lockIsStale(locks, key)
            %lockIsStale  True when the claim locks/<KEY> belongs to no MATLAB that is still fetching.
            %   Its owner.json missing and the claim older than a minute; or
            %   the claim older than a day; or made on this computer by a
            %   process that is not running.
            tf = false;
            try
                d = fullfile(locks, key);
                if ~isfolder(d)
                    return
                end
                o = readJsonFile(fullfile(d, "owner.json"), ErrorOnFail=false);
                if ~isstruct(o) || ~isscalar(o)
                    lst = dir(locks);
                    j = find(strcmp({lst.name}, char(key)), 1);
                    if ~isempty(j)
                        tf = (labclient.FileCache.nowNum() - lst(j).datenum) * 1440 > 1;
                    end
                    return
                end
                started = "";
                if isfield(o, "started"); started = labclient.FileCache.textValue(o.started); end
                if labclient.FileCache.ageDays(started) > 1
                    tf = true;
                    return
                end
                host = "";
                if isfield(o, "host"); host = labclient.FileCache.textValue(o.host); end
                pid = NaN;
                if isfield(o, "pid"); pid = labclient.FileCache.numValue(o.pid); end
                if host == labclient.FileCache.host() && ~isnan(pid)
                    tf = ~labclient.FileCache.pidRunning(pid);
                end
            catch
                tf = false;
            end
        end

        function tf = pidRunning(pid)
            %pidRunning  Whether process PID runs on this computer (true when it cannot be told).
            tf = true;
            try
                if ispc
                    [st, out] = system(sprintf('tasklist /FI "PID eq %d" /NH', round(pid)));
                    if st == 0
                        tf = ~isempty(regexp(out, sprintf('\\s%d\\s', round(pid)), 'once'));
                    end
                else
                    [st, ~] = system(sprintf('ps -p %d > /dev/null 2>&1', round(pid)));
                    tf = st == 0;
                end
            catch
                tf = true;
            end
        end

        function p = pid()
            try
                p = double(feature('getpid'));
            catch
                p = NaN;
            end
        end

        function h = host()
            %host  This computer's name as a claim records it (hostName; "" when it cannot be found).
            h = hostName();
        end

        % ------------------------------------------------------------------
        % requests: what an artifact argument names

        function r = blankRequest()
            r = struct("ArtifactId", "", "Root", "", "RootId", NaN, "Rel", "", "Checksum", "", "Algo", "sha256", ...
                "Size", NaN, "Role", "", "SubjectId", "", "SessionId", "", "Key", "", "Why", "");
        end

        function tf = isComplete(r)
            tf = r.Root ~= "" && r.Rel ~= "" && r.Checksum ~= "";
        end

        function r = request(a, c, allowNetwork)
            %request  What artifact A names, completed from the cache and (ALLOWNETWORK) the database.
            %   Throws labclient:FileCache:BadArtifact when A is of a kind
            %   that names no artifact; an id nobody knows is a request
            %   that is not complete (Why says so).
            r = labclient.FileCache.blankRequest();
            if istable(a)
                if height(a) ~= 1
                    error("labclient:FileCache:BadArtifact", "An artifact is one row of a table, not %d.", height(a));
                end
                a = table2struct(a);
            end
            if iscell(a) && isscalar(a)
                a = a{1};
            end
            if isstring(a) || ischar(a)
                t = string(a);
                if ~isscalar(t) || ismissing(t) || strtrim(t) == ""
                    error("labclient:FileCache:BadArtifact", "An artifact is named by one artifact id.");
                end
                r.ArtifactId = lower(strtrim(t));
            elseif isstruct(a) && isscalar(a)
                r = labclient.FileCache.fillFrom(r, a);
                if r.ArtifactId == "" && (r.Rel == "" || (r.Root == "" && isnan(r.RootId)))
                    error("labclient:FileCache:BadArtifact", ...
                        "An artifact names its artifact_id, or its storage root, relative_path and checksum.");
                end
            else
                error("labclient:FileCache:BadArtifact", ...
                    "An artifact is an artifact id, or a 1-row table or struct of an artifact's columns.");
            end
            if ~labclient.FileCache.isComplete(r) && r.ArtifactId ~= ""
                r = labclient.FileCache.fromById(r, c);
            end
            if r.Root == "" && ~isnan(r.RootId)
                r.Root = labclient.FileCache.rootNameOf(r.RootId, c, false);
            end
            if ~labclient.FileCache.isComplete(r) && allowNetwork
                if r.ArtifactId ~= ""
                    r = labclient.FileCache.fromDatabase(r);
                end
                if r.Root == "" && ~isnan(r.RootId)
                    r.Root = labclient.FileCache.rootNameOf(r.RootId, c, true);
                end
            end
            if labclient.FileCache.isComplete(r)
                r.Key = labclient.FileCache.keyOf(r.Root, r.Rel, r.Algo, r.Checksum);
                r.Why = "";
            elseif r.Why == ""
                if r.ArtifactId ~= "" && (r.Rel == "" || r.Checksum == "")
                    r.Why = "the file of artifact " + r.ArtifactId + " is not known here, and the lab database " + ...
                        "cannot be reached to say which it is";
                elseif r.Root == ""
                    r.Why = "the name of storage root " + string(r.RootId) + " is not known here, and the lab " + ...
                        "database cannot be reached to say it";
                else
                    r.Why = "the artifact names no checksum, so its copy cannot be checked";
                end
            end
        end

        function r = fillFrom(r, s)
            %fillFrom  The fields of R not given yet, from S (a struct of an artifact's columns).
            v = labclient.FileCache.textValue(labclient.FileCache.fieldOf(s, "artifact_id"));
            if r.ArtifactId == "" && v ~= ""; r.ArtifactId = lower(v); end
            v = labclient.FileCache.textValue(labclient.FileCache.fieldOf(s, ["storage_root" "root" "storage_root_name"]));
            if r.Root == "" && v ~= ""; r.Root = v; end
            v = labclient.FileCache.numValue(labclient.FileCache.fieldOf(s, "storage_root_id"));
            if isnan(r.RootId) && ~isnan(v); r.RootId = v; end
            v = labclient.FileCache.normalPath(labclient.FileCache.textValue(labclient.FileCache.fieldOf(s, "relative_path")));
            if r.Rel == "" && v ~= ""; r.Rel = v; end
            v = lower(labclient.FileCache.textValue(labclient.FileCache.fieldOf(s, "checksum")));
            if r.Checksum == "" && v ~= ""
                r.Checksum = v;
                a = lower(labclient.FileCache.textValue(labclient.FileCache.fieldOf(s, "checksum_algo")));
                if a ~= ""; r.Algo = a; end
            end
            v = labclient.FileCache.numValue(labclient.FileCache.fieldOf(s, "size_bytes"));
            if isnan(r.Size) && ~isnan(v); r.Size = v; end
            v = labclient.FileCache.textValue(labclient.FileCache.fieldOf(s, "role"));
            if r.Role == "" && v ~= ""; r.Role = v; end
            v = labclient.FileCache.textValue(labclient.FileCache.fieldOf(s, "subject_id"));
            if r.SubjectId == "" && v ~= ""; r.SubjectId = v; end
            v = labclient.FileCache.textValue(labclient.FileCache.fieldOf(s, "session_id"));
            if r.SessionId == "" && v ~= ""; r.SessionId = v; end
        end

        function r = fromById(r, c)
            %fromById  Complete R from the entry byid/ names for its artifact id (offline).
            f = labclient.FileCache.pointerFile(c.Folder, r.ArtifactId);
            if f == "" || ~isfile(f)
                return
            end
            try
                key = strtrim(string(fileread(f)));
            catch
                return
            end
            if ~labclient.FileCache.isKey(key)
                return
            end
            e = labclient.FileCache.readEntry(labclient.FileCache.indexFile(c.Folder, key));
            if isempty(e)
                return
            end
            if r.Root == ""; r.Root = e.root; end
            if isnan(r.RootId); r.RootId = e.root_id; end
            if r.Rel == ""; r.Rel = e.relative_path; end
            if r.Checksum == ""
                r.Checksum = e.checksum;
                r.Algo = e.algo;
            end
            if isnan(r.Size); r.Size = e.size; end
            if r.Role == ""; r.Role = e.role; end
            if r.SubjectId == ""; r.SubjectId = e.subject_id; end
            if r.SessionId == ""; r.SessionId = e.session_id; end
        end

        function r = fromDatabase(r)
            %fromDatabase  Complete R from the database's row of its artifact id, when it answers soon.
            b = labclient.FileCache.quickBackend();
            if isempty(b)
                return
            end
            try
                T = b.artifacts(struct("ArtifactId", r.ArtifactId, "ActiveOnly", false));
            catch ME
                labclient.FileCache.noteLost(ME);
                r.Why = "the lab database could not say which file artifact " + r.ArtifactId + " is: " + ...
                    string(ME.message);
                return
            end
            if ~istable(T) || height(T) == 0
                r.Why = "the lab database has no artifact " + r.ArtifactId;
                return
            end
            r = labclient.FileCache.fillFrom(r, table2struct(T(1, :)));
        end

        function items = itemsOf(A)
            %itemsOf  A (a table, a struct array, ids) as a cell of single artifacts.
            if istable(A)
                items = cell(height(A), 1);
                for k = 1:height(A)
                    items{k} = A(k, :);
                end
            elseif isstruct(A)
                items = reshape(num2cell(A), [], 1);
            elseif isstring(A) || ischar(A) || iscellstr(A)
                t = reshape(string(A), [], 1);
                items = cell(numel(t), 1);
                for k = 1:numel(t)
                    items{k} = t(k);
                end
            elseif iscell(A)
                items = reshape(A, [], 1);
            else
                error("labclient:FileCache:BadArtifact", ...
                    "Artifacts are a table, a struct array or artifact ids.");
            end
        end

        function [id, rel] = namesOf(item)
            %namesOf  The artifact id and relative path ITEM gives itself ("" each when not given).
            id = "";
            rel = "";
            try
                if istable(item) && height(item) == 1
                    item = table2struct(item);
                end
                if isstring(item) || ischar(item)
                    id = lower(strtrim(string(item)));
                    if ismissing(id); id = ""; end
                elseif isstruct(item) && isscalar(item)
                    id = lower(labclient.FileCache.textValue(labclient.FileCache.fieldOf(item, "artifact_id")));
                    rel = labclient.FileCache.normalPath(labclient.FileCache.textValue( ...
                        labclient.FileCache.fieldOf(item, "relative_path")));
                end
            catch
            end
        end

        function keys = keysOf(a, c)
            %keysOf  The entry keys A names: keys themselves (64 hex digits) or artifacts.
            keys = strings(1, 0);
            items = labclient.FileCache.itemsOf(a);
            for k = 1:numel(items)
                item = items{k};
                if (isstring(item) || ischar(item)) && labclient.FileCache.isKey(lower(strtrim(string(item))))
                    keys(end + 1) = lower(strtrim(string(item))); %#ok<AGROW>
                    continue
                end
                try
                    r = labclient.FileCache.request(item, c, true);
                    if r.Key ~= ""
                        keys(end + 1) = r.Key; %#ok<AGROW>
                    end
                catch
                end
            end
            keys = unique(keys, "stable");
        end

        function n = setPinned(a, flag)
            n = 0;
            try
                c = labclient.FileCache.config();
                keys = labclient.FileCache.keysOf(a, c);
                for k = 1:numel(keys)
                    e = labclient.FileCache.readEntry(labclient.FileCache.indexFile(c.Folder, keys(k)));
                    if isempty(e); continue; end
                    n = n + 1;
                    if e.pinned ~= flag
                        e.pinned = flag;
                        labclient.FileCache.writeEntry(c.Folder, e);
                    end
                end
            catch
            end
        end

        function v = loadWith(a, loader, identity, key)
            %loadWith  LOADER(path) of A, kept in memory under (file key, IDENTITY, KEY) when the memory layer is on.
            [c, r, ~, info] = labclient.FileCache.begin(a);
            if isempty(r)
                error("labclient:FileCache:NotAvailable", "%s", "The file cannot be read: " + info.Why);
            end
            mk = "";
            m = [];
            if c.Memory && r.Key ~= ""
                m = labclient.MemoryCache.instance();
                mk = r.Key + "|" + identity + "|" + key;
                if c.Disk
                    % a value of a file marked stale since (by another MATLAB too) only for one of its ids
                    e = labclient.FileCache.readEntry(labclient.FileCache.indexFile(c.Folder, r.Key));
                    if ~isempty(e) && e.stale && ~(r.ArtifactId ~= "" && any(e.artifact_ids == r.ArtifactId))
                        m.drop(r.Key + "|");
                    end
                end
                [tf, v] = m.get(mk);
                if tf
                    return
                end
            end
            [p, info] = labclient.FileCache.serve(r, c, c.Fetch == "on demand", true);
            if p == ""
                error("labclient:FileCache:NotAvailable", "%s", "The file cannot be read: " + info.Why);
            end
            v = loader(p);
            if mk ~= ""
                m.put(mk, v, labclient.FileCache.memoryLimit(c));
            end
        end

        function b = readAll(p)
            fid = fopen(p, "r");
            if fid < 0
                error("labclient:FileCache:NotAvailable", "%s", "The file " + string(p) + " cannot be opened.");
            end
            closer = onCleanup(@() fclose(fid));
            b = fread(fid, Inf, "*uint8");
            b = reshape(b, [], 1);
            clear closer
        end

        function n = memoryLimit(c)
            if c.MemoryLimitGB > 0
                n = c.MemoryLimitGB * labclient.FileCache.GB;
            else
                n = labclient.MemoryCache.defaultLimitBytes();
            end
        end

        % ------------------------------------------------------------------
        % storage roots

        function name = rootNameOf(id, c, allowNetwork)
            %rootNameOf  The name of storage root ID: roots.json, the markers of the mapped roots, the database.
            %   roots.json first: a marker on a share out of reach can
            %   keep a read waiting.
            name = "";
            if isnan(id)
                return
            end
            [ids, names] = labclient.FileCache.knownRoots(c.Folder);
            j = find(ids == id, 1);
            if ~isempty(j)
                name = names(j);
                return
            end
            s = c.Settings;
            if isfield(s, "Roots")
                for k = 1:numel(s.Roots)
                    m = labclient.FileCache.markerOf(s.Roots(k).Path);
                    if ~isempty(m) && m.root_id == id && m.name ~= ""
                        name = m.name;
                        return
                    end
                end
            end
            if ~allowNetwork
                return
            end
            b = labclient.FileCache.quickBackend();
            if isempty(b)
                return
            end
            try
                [ids, names] = labclient.FileCache.rootsFromDatabase(c, b);
            catch ME
                labclient.FileCache.noteLost(ME);
                return
            end
            j = find(ids == id, 1);
            if ~isempty(j)
                name = names(j);
            end
        end

        function id = rootIdOf(name, c, b)
            %rootIdOf  The id of storage root NAME: roots.json, the marker of its mapped folder, then backend B (NaN when none).
            id = NaN;
            [ids, names] = labclient.FileCache.knownRoots(c.Folder);
            j = find(names == name, 1);
            if ~isempty(j)
                id = ids(j);
                return
            end
            s = c.Settings;
            if isfield(s, "Roots")
                for k = 1:numel(s.Roots)
                    if string(s.Roots(k).Name) ~= name; continue; end
                    m = labclient.FileCache.markerOf(s.Roots(k).Path);
                    if ~isempty(m) && m.name == name && ~isnan(m.root_id)
                        id = m.root_id;
                        return
                    end
                end
            end
            if isempty(b)
                return
            end
            try
                [ids, names] = labclient.FileCache.rootsFromDatabase(c, b);
            catch ME
                labclient.FileCache.noteLost(ME);
                return
            end
            j = find(names == name, 1);
            if ~isempty(j)
                id = ids(j);
            end
        end

        function m = markerOf(folderPath)
            %markerOf  The marker of a mapped root's folder as struct(name, root_id), [] when none or the folder is not there.
            m = [];
            try
                if ~isfolder(string(folderPath)); return; end
                f = fullfile(string(folderPath), labclient.Roots.MarkerFile);
                if ~isfile(f); return; end
                x = readJsonFile(f, ErrorOnFail=false);
                if ~isstruct(x) || ~isscalar(x) || ~isfield(x, "name") || ~isfield(x, "root_id"); return; end
                m = struct("name", labclient.FileCache.textValue(x.name), ...
                    "root_id", labclient.FileCache.numValue(x.root_id));
            catch
                m = [];
            end
        end

        function [ids, names] = knownRoots(cacheDir)
            %knownRoots  The storage roots roots.json holds.
            ids = zeros(0, 1);
            names = strings(0, 1);
            x = readJsonFile(fullfile(cacheDir, "roots.json"), ErrorOnFail=false);
            if ~isstruct(x) || ~isscalar(x) || ~isfield(x, "roots") || isempty(x.roots)
                return
            end
            rs = x.roots;
            if isstruct(rs); rs = num2cell(rs); end
            if ~iscell(rs); return; end
            for k = 1:numel(rs)
                y = rs{k};
                if ~isstruct(y) || ~isfield(y, "root_id") || ~isfield(y, "name"); continue; end
                i = labclient.FileCache.numValue(y.root_id);
                n = labclient.FileCache.textValue(y.name);
                if isnan(i) || n == ""; continue; end
                ids(end + 1, 1) = i; %#ok<AGROW>
                names(end + 1, 1) = n; %#ok<AGROW>
            end
        end

        function [ids, names] = rootsFromDatabase(c, b)
            %rootsFromDatabase  The storage roots backend B gives; roots.json is rewritten with them.
            T = b.storageRoots();
            ids = zeros(0, 1);
            names = strings(0, 1);
            if ~istable(T) || height(T) == 0
                return
            end
            ids = reshape(double(T.root_id), [], 1);
            names = reshape(string(T.name), [], 1);
            try
                labclient.FileCache.writeRoots(c.Folder, ids, names);
            catch
            end
        end

        function rememberRoots(cacheDir, id, name)
            %rememberRoots  Add storage root (ID, NAME) to roots.json when it is not there as it is.
            try
                [ids, names] = labclient.FileCache.knownRoots(cacheDir);
                j = find(ids == id, 1);
                if ~isempty(j) && names(j) == name
                    return
                end
                keep = ids ~= id & names ~= name;
                labclient.FileCache.writeRoots(cacheDir, [ids(keep); id], [names(keep); name]);
            catch
            end
        end

        function writeRoots(cacheDir, ids, names)
            rows = cell(1, numel(ids));
            for k = 1:numel(ids)
                rows{k} = struct("root_id", ids(k), "name", char(names(k)));
            end
            if ~isfolder(cacheDir); mkdir(cacheDir); end
            writeJsonFile(fullfile(cacheDir, "roots.json"), struct("format", char(labclient.FileCache.Format), ...
                "written_at", char(labclient.FileCache.nowText()), "roots", {rows}));
        end

        function b = quickBackend()
            %quickBackend  The open backend when the lab database answers within 2 seconds, else [].
            try
                b = labclient.DB.connect(MaxWait=2);
            catch
                b = [];
            end
        end

        function noteLost(ME)
            %noteLost  Tell labclient.DB that a connection broke, when ME says so.
            try
                if endsWith(string(ME.identifier), ":Unreachable")
                    labclient.DB.lost(ME.message);
                end
            catch
            end
        end

        % ------------------------------------------------------------------
        % entries and files

        function e = blankEntry()
            e = struct("key", "", "root", "", "root_id", NaN, "relative_path", "", "checksum", "", ...
                "algo", "sha256", "size", NaN, "role", "", "subject_id", "", "session_id", "", ...
                "artifact_ids", strings(1, 0), "local", "", "local_bytes", NaN, "local_mtime", NaN, ...
                "fetched_at", "", "verified_at", "", "last_used_at", "", "checked_at", "", ...
                "pinned", false, "stale", false, "stale_why", "", "source", "nas");
        end

        function e = readEntry(file)
            %readEntry  The entry in FILE, [] when there is none or it cannot be read.
            e = [];
            if ~isfile(file)
                return
            end
            x = readJsonFile(file, ErrorOnFail=false);
            if ~isstruct(x) || ~isscalar(x) || ~isfield(x, "key")
                return
            end
            e = labclient.FileCache.blankEntry();
            for f = reshape(string(fieldnames(e)), 1, [])
                if ~isfield(x, f); continue; end
                v = x.(f);
                switch f
                    case {"root_id", "size", "local_bytes", "local_mtime"}
                        e.(f) = labclient.FileCache.numValue(v);
                    case {"pinned", "stale"}
                        e.(f) = ~isempty(v) && (islogical(v) || isnumeric(v)) && logical(v(1));
                    case "artifact_ids"
                        if isempty(v)
                            e.(f) = strings(1, 0);
                        else
                            ids = lower(reshape(string(v), 1, []));
                            e.(f) = ids(~ismissing(ids) & ids ~= "");
                        end
                    otherwise
                        e.(f) = labclient.FileCache.textValue(v);
                end
            end
            e.checksum = lower(e.checksum);
            e.algo = lower(e.algo);
            if e.algo == ""; e.algo = "sha256"; end
            if ~labclient.FileCache.isKey(e.key) || e.local == ""
                e = [];
            end
        end

        function writeEntry(cacheDir, e)
            %writeEntry  Write entry E to index/ (atomically).
            s = e;
            for f = ["key" "root" "relative_path" "checksum" "algo" "role" "subject_id" "session_id" "local" ...
                    "fetched_at" "verified_at" "last_used_at" "checked_at" "stale_why" "source"]
                s.(f) = char(e.(f));
            end
            s.artifact_ids = reshape(cellstr(e.artifact_ids), 1, []);   % a list, also of one
            s.pinned = logical(e.pinned);
            s.stale = logical(e.stale);
            writeJsonFile(labclient.FileCache.indexFile(cacheDir, e.key), s);
        end

        function E = allEntries(cacheDir)
            %allEntries  Every readable entry of the cache, read from disk now (a column struct array, [] when none).
            E = [];
            idx = fullfile(cacheDir, "index");
            if ~isfolder(idx)
                return
            end
            d = dir(fullfile(idx, "**", "*.json"));
            for k = 1:numel(d)
                if d(k).isdir; continue; end
                e = labclient.FileCache.readEntry(string(fullfile(d(k).folder, d(k).name)));
                if isempty(e); continue; end
                if isempty(E)
                    E = e;
                else
                    E(end + 1, 1) = e; %#ok<AGROW>
                end
            end
        end

        function ok = removeEntry(cacheDir, e)
            %removeEntry  Delete entry E, its copy and its byid pointers; false when the copy cannot be deleted.
            ok = false;
            if isempty(e)
                return
            end
            f = labclient.FileCache.localFile(cacheDir, e.local);
            if isfile(f)
                labclient.FileCache.makeWritable(f);
                labclient.FileCache.deleteFile(f);
                if isfile(f)
                    labclient.FileCache.makeReadOnly(f);   % open elsewhere: kept, with its entry
                    return
                end
            end
            labclient.FileCache.deleteFile(labclient.FileCache.indexFile(cacheDir, e.key));
            for id = e.artifact_ids
                p = labclient.FileCache.pointerFile(cacheDir, id);
                if p == "" || ~isfile(p); continue; end
                try
                    if strtrim(string(fileread(p))) == e.key
                        labclient.FileCache.deleteFile(p);
                    end
                catch
                end
            end
            try
                labclient.MemoryCache.instance().drop(e.key + "|");
            catch
            end
            ok = true;
        end

        function writePointer(cacheDir, id, key)
            %writePointer  byid/<id(1:2)>/<id>: the key of artifact ID's file.
            try
                p = labclient.FileCache.pointerFile(cacheDir, id);
                if p == ""; return; end
                if isfile(p) && strtrim(string(fileread(p))) == key; return; end
                writeJsonFile(p, char(key), Text=true);
            catch
            end
        end

        function writeFormat(cacheDir)
            f = fullfile(cacheDir, "format.json");
            if ~isfile(f)
                try
                    writeJsonFile(f, struct("format", char(labclient.FileCache.Format)));
                catch
                end
            end
        end

        function f = indexFile(cacheDir, key)
            key = string(key);
            f = string(fullfile(cacheDir, "index", extractBefore(key, 3), key + ".json"));
        end

        function f = pointerFile(cacheDir, id)
            %pointerFile  The byid/ file of artifact ID ("" for an id that is not a uuid's text).
            id = lower(string(id));
            f = "";
            if isempty(regexp(char(id), '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$', 'once'))
                return
            end
            f = string(fullfile(cacheDir, "byid", extractBefore(id, 3), id));
        end

        function f = localFile(cacheDir, local)
            %localFile  The full path of LOCAL (a path below the cache folder, forward slashes).
            f = string(fullfile(cacheDir, strjoin(split(string(local), "/"), filesep)));
        end

        function k = keyOf(root, rel, algo, checksum)
            k = labclient.fileSha256(root + "|" + rel + "|" + lower(algo) + "|" + lower(checksum), Text=true);
        end

        function tf = isKey(k)
            k = string(k);
            tf = isscalar(k) && ~ismissing(k) && ~isempty(regexp(char(k), '^[0-9a-f]{64}$', 'once'));
        end

        function h = hashOf(file, algo)
            %hashOf  The checksum of FILE by ALGO ("sha256" or "md5"), lower-case hex.
            switch algo
                case "sha256"
                    h = labclient.fileSha256(file);
                case "md5"
                    h = lower(string(CarasLabDB.fileChecksum(file, Algo="md5")));
                otherwise
                    error("labclient:FileCache:Algorithm", "%s", "The checksum " + algo + " cannot be computed here.");
            end
        end

        function makeWritable(f)
            try
                fileattrib(char(f), '+w');
            catch
            end
        end

        function makeReadOnly(f)
            try
                fileattrib(char(f), '-w');
            catch
            end
        end

        function deleteFile(f)
            %deleteFile  Delete F if it is there; quiet when it cannot be (test isfile after).
            if ~isfile(f)
                return
            end
            w = warning("off", "all");
            restore = onCleanup(@() warning(w));
            try
                delete(f);
            catch
            end
            clear restore
        end

        function removeFolder(d)
            try
                if isfolder(d)
                    rmdir(d, "s");
                end
            catch
            end
        end

        function clearFolder(d)
            %clearFolder  Delete folder D and all in it, read-only copies too.
            if ~isfolder(d)
                return
            end
            try
                fileattrib(char(d), '+w', '', 's');
            catch
            end
            labclient.FileCache.removeFolder(d);
        end

        function n = freeBytes(folderPath)
            %freeBytes  Bytes free for this user on FOLDERPATH's disk, NaN when unknown.
            n = NaN;
            try
                f = string(folderPath);
                while ~isfolder(f)
                    up = string(fileparts(f));
                    if up == f || up == ""; return; end
                    f = up;
                end
                n = double(java.io.File(char(f)).getUsableSpace());
                if n <= 0
                    n = NaN;
                end
            catch
                n = NaN;
            end
        end

        % ------------------------------------------------------------------
        % values

        function v = fieldOf(s, names)
            %fieldOf  The first of fields NAMES that S has and gives ([] when none).
            v = [];
            for n = reshape(string(names), 1, [])
                if isfield(s, n)
                    x = s.(n);
                    if ~labclient.FileCache.isNotGiven(x)
                        v = x;
                        return
                    end
                end
            end
        end

        function tf = isNotGiven(v)
            tf = isempty(v) || (isstring(v) && all(ismissing(v))) || (isnumeric(v) && all(isnan(v(:))));
        end

        function t = textValue(v)
            %textValue  V as a trimmed string scalar; "" for [], missing, NaN.
            t = "";
            if isempty(v); return; end
            if iscell(v)
                t = labclient.FileCache.textValue(v{1});
                return
            end
            if isnumeric(v)
                if isnan(v(1)); return; end
                t = string(double(v(1)));
                return
            end
            if isdatetime(v)
                return
            end
            try
                if ischar(v)
                    t = string(v);
                else
                    t = string(v);
                    t = t(1);
                end
            catch
                t = "";
                return
            end
            if ismissing(t)
                t = "";
            end
            t = strtrim(t);
        end

        function n = numValue(v)
            %numValue  V as a double; NaN for [], missing, text that is not a number.
            n = NaN;
            if isempty(v); return; end
            if iscell(v); v = v{1}; end
            if isnumeric(v) || islogical(v)
                n = double(v(1));
            elseif isstring(v) || ischar(v)
                n = str2double(string(v));
                if ~isscalar(n); n = NaN; end
            end
        end

        function t = columnText(E, f)
            %columnText  Field F of every entry of E as a string column.
            n = numel(E);
            t = strings(n, 1);
            for k = 1:n
                t(k) = E(k).(f);
            end
        end

        function p = normalPath(p)
            %normalPath  A relative path as the database writes it (lab.fn_normalized_path).
            p = string(p);
            if isempty(p) || ismissing(p(1)) || p(1) == ""
                p = "";
                return
            end
            p = p(1);
            p = replace(p, "\", "/");
            p = regexprep(p, '^[ \t\n\r\f\v]+|[ \t\n\r\f\v]+$', '');
            p = regexprep(p, '/{2,}', '/');
            p = regexprep(p, '^(\./)+', '');
            p = regexprep(p, '/\.(?=/|$)', '');
            p = regexprep(p, '^/+|/+$', '');
        end

        function tf = samePath(a, b)
            %samePath  A and B are one path: compared without case where paths ignore it (labclient.caseBlind).
            if labclient.caseBlind()
                tf = strcmpi(a, b);
            else
                tf = a == b;
            end
        end

        function w = offWhy(c)
            %offWhy  Why the disk layer is not in use.
            if ~c.Enabled
                w = "the local cache is off on this computer";
            elseif c.Problem ~= ""
                w = "the local cache cannot be used: " + c.Problem;
            else
                w = "the local cache keeps files in memory only (the Layers setting)";
            end
        end

        function tf = cancelled(fn)
            tf = false;
            if isempty(fn); return; end
            try
                x = fn();
                tf = ~isempty(x) && logical(x(1));
            catch
                tf = false;
            end
        end

        function progress(fn, k, n, rel)
            if isempty(fn); return; end
            try
                fn(k, n, rel);
            catch
            end
        end

        function T = noPrefetchRows()
            s = strings(0, 1);
            T = table(s, s, s, s, 'VariableNames', {'artifact_id', 'relative_path', 'result', 'why'});
        end

        function T = noFolderRows()
            s = strings(0, 1);
            T = table(s, s, s, 'VariableNames', {'relative_path', 'result', 'why'});
        end

        function x = zeroNaN(x)
            if isnan(x); x = 0; end
        end

        % ------------------------------------------------------------------
        % time: UTC text "yyyy-MM-dd'T'HH:mm:ss'Z'"

        function t = nowText()
            t = string(datetime("now", "TimeZone", "UTC", "Format", labclient.FileCache.TimeFormat));
        end

        function t = parseTime(txt)
            t = NaT("TimeZone", "UTC");
            txt = string(txt);
            if isempty(txt) || ismissing(txt(1)) || txt(1) == ""
                return
            end
            try
                t = datetime(txt(1), "InputFormat", labclient.FileCache.TimeFormat, "TimeZone", "UTC");
            catch
                t = NaT("TimeZone", "UTC");
            end
        end

        function d = ageDays(txt)
            %ageDays  Days since UTC text TXT; Inf for "" or text that is not a time.
            t = labclient.FileCache.parseTime(txt);
            if isnat(t)
                d = Inf;
            else
                d = days(datetime("now", "TimeZone", "UTC") - t);
            end
        end

        function t = mtimeOf(f)
            %mtimeOf  F's modification time in milliseconds since 1970-01-01 UTC (NaN when unknown).
            %   The zone of this computer and a change of daylight saving
            %   time do not change it, and the other clients read it alike.
            t = NaN;
            try
                t = double(java.io.File(char(f)).lastModified());
                if ~(t > 0); t = NaN; end
            catch
                t = NaN;
            end
            if isnan(t)
                try
                    d = dir(f);
                    if ~isempty(d)
                        t = 1000 * posixtime(datetime(d(1).datenum, "ConvertFrom", "datenum", "TimeZone", "local"));
                    end
                catch
                    t = NaN;
                end
            end
        end

        function n = nowNum()
            %nowNum  This moment as a datenum of local time (as dir gives a file's time).
            n = datenum(datetime("now")); %#ok<DATNM>
        end
    end
end
