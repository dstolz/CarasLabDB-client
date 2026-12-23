classdef CachePanel < handle
    % labclient.CachePanel  The Local cache window: keep copies of registered files on this computer.
    %   p = labclient.CachePanel.open()                 % one window per MATLAB; again brings it to the front
    %   p = labclient.CachePanel.open(Parent=appFigure) % placed over the window that asked
    %
    %   It holds the Cache settings labclient.Settings keeps (turn the local
    %   cache on, its folder, which layers, when files are fetched, how much
    %   room it may take, how files are checked again) and shows what
    %   labclient.FileCache holds: the totals, and one row per file with its
    %   size, when it was last used, whether it is pinned and whether the
    %   lab database still describes it. Saving changes only the Cache
    %   settings; every other setting stays as stored.
    %
    %   Pin keeps selected files from being removed to make room; Remove
    %   deletes them (asks first); Verify reads every file again and removes
    %   one that no longer matches; Check database asks the lab database
    %   whether each file is still the one it describes; Tidy applies the
    %   limits now; Fetch folder... copies the registered files of a folder of
    %   a storage root; Remove all... empties the cache (asks first).
    %
    %   Keys (Cmd in place of Ctrl on macOS): Ctrl+S save · Ctrl+P pin or unpin · Delete remove · Ctrl+E verify ·
    %   F5 check the database · Ctrl+T tidy · Ctrl+F fetch a folder ·
    %   F1 help (labclient.Help) · Esc or Ctrl+W close · Ctrl+? list the keys.
    %
    %   The Database window opens it from its Local cache... button (Ctrl+L).
    %
    %   See also labclient.FileCache, labclient.Settings, labclient.Panel.

    properties (SetAccess = private)
        Fig = []
        Ctl struct = struct()
        Keys (:,1) string = strings(0, 1)   % the key of each listed row
    end

    methods (Static)
        function p = open(opts)
            %open  Show the Local cache window (one per MATLAB).
            arguments
                opts.Parent = []
                opts.Visible (1,1) logical = true
            end
            persistent current
            if ~isempty(current) && isvalid(current) && ~isempty(current.Fig) && isvalid(current.Fig)
                if opts.Visible
                    current.Fig.Visible = "on";
                    figure(current.Fig);
                end
                p = current;
                return
            end
            current = labclient.CachePanel(opts.Parent, opts.Visible);
            p = current;
        end

        function t = bytesText(n)
            %bytesText  N bytes as short text ("12.3 MB"); "unknown" for NaN.
            if isempty(n) || ~isfinite(n)
                t = "unknown";
                return
            end
            units = ["B" "KB" "MB" "GB" "TB"];
            k = 1;
            n = double(n);
            while n >= 1024 && k < numel(units)
                n = n / 1024;
                k = k + 1;
            end
            if k == 1
                t = sprintf("%d B", round(n));
            else
                t = sprintf("%.1f %s", n, units(k));
            end
        end
    end

    methods
        function c = formCache(obj)
            %formCache  The Cache settings as the form shows them (not yet saved), on top of the stored ones.
            f = obj.Ctl;
            s = labclient.Settings.load();
            c = s.Cache;
            c.Enabled = logical(f.Enabled.Value);
            c.Folder = strtrim(string(f.Folder.Value));
            c.Layers = string(f.Layers.Value);
            c.Fetch = string(f.Fetch.Value);
            c.Unit = string(f.Unit.Value);
            c.Recheck = string(f.Recheck.Value);
            c.LimitGB = f.LimitGB.Value;
            c.MinFreeGB = f.MinFreeGB.Value;
            c.MaxAgeDays = f.MaxAgeDays.Value;
            c.RecheckEveryDays = f.RecheckEveryDays.Value;
            c.MaxFileGB = f.MaxFileGB.Value;
            c.MemoryLimitGB = f.MemoryLimitGB.Value;
            c.IncludeRoles = labclient.CachePanel.parseRoles(f.IncludeRoles.Value);
            c.ExcludeRoles = labclient.CachePanel.parseRoles(f.ExcludeRoles.Value);
        end

        function ok = save(obj)
            %save  Store the Cache settings of the form (Ctrl+S); false, with a message, when one is wrong.
            ok = false;
            try
                s = labclient.Settings.load();
                s.Cache = obj.formCache();
                folder = s.Cache.Folder;
                if folder == ""
                    folder = string(fullfile(labclient.DB.folder(), "filecache"));
                end
                [problem, warn] = labclient.FileCache.folderProblem(folder, s);
                if strlength(string(problem)) > 0
                    obj.say(string(problem), true);
                    return
                end
                labclient.Settings.save(s);
            catch ME
                obj.say(string(ME.message), true);
                return
            end
            msg = "Saved.";
            if strlength(string(warn)) > 0
                msg = msg + " Warning: " + string(warn);
            end
            obj.refreshList();
            obj.say(msg, false);
            ok = true;
        end

        function T = refreshList(obj)
            %refreshList  Show the totals and the cached files (one row per file); returns the list.
            T = table();
            try
                T = labclient.FileCache.list();
                n = height(T);
                data = cell(n, 5);
                for k = 1:n
                    used = string(T.last_used_at(k));
                    if used == "" || ismissing(used)
                        used = "never";
                    else
                        used = strrep(strrep(used, "T", " "), "Z", " UTC");
                    end
                    pinned = "";
                    if T.pinned(k); pinned = "yes"; end
                    state = "ok";
                    if T.stale(k); state = "stale: " + string(T.stale_why(k)); end
                    data(k, :) = {char(string(T.root(k)) + "/" + string(T.relative_path(k))), ...
                        char(labclient.CachePanel.bytesText(double(T.size(k)))), char(used), ...
                        char(pinned), char(state)};
                end
                obj.Ctl.Table.Data = data;
                obj.Keys = reshape(string(T.key), [], 1);
                obj.showTotals();
            catch ME
                obj.say(string(ME.message), true);
            end
        end

        function pinSelected(obj)
            %pinSelected  Keep the selected files from being removed to make room.
            obj.setPinned(true);
        end

        function unpinSelected(obj)
            %unpinSelected  Let the selected files be removed to make room again.
            obj.setPinned(false);
        end

        function togglePin(obj)
            %togglePin  Unpin the selection when every selected file is pinned, else pin it (Ctrl+P).
            keys = obj.selectedKeys();
            if isempty(keys); return; end
            T = labclient.FileCache.list();
            hit = ismember(string(T.key), keys);
            obj.setPinned(~(any(hit) && all(T.pinned(hit))));
        end

        function removeSelected(obj, opts)
            %removeSelected  Delete the selected files from the cache (asks first unless Confirm=false).
            arguments
                obj
                opts.Confirm (1,1) logical = true
            end
            keys = obj.selectedKeys();
            if isempty(keys); return; end
            if opts.Confirm
                a = uiconfirm(obj.Fig, sprintf(['Remove %d file(s) from the local cache? Pinned ones too. ' ...
                    'The files on the storage root are not touched.'], numel(keys)), ...
                    "Remove", "Options", {'Remove', 'Cancel'}, "DefaultOption", 2, "CancelOption", 2, ...
                    "Icon", "warning");
                if a ~= "Remove"; return; end
            end
            try
                n = labclient.FileCache.remove(keys);
                obj.refreshList();
                obj.say(sprintf('Removed %d file(s).', n), false);
            catch ME
                obj.say(string(ME.message), true);
            end
        end

        function removeAll(obj, opts)
            %removeAll  Empty the local cache, pinned files too (asks first unless Confirm=false).
            arguments
                obj
                opts.Confirm (1,1) logical = true
            end
            if opts.Confirm
                a = uiconfirm(obj.Fig, ['Remove every file from the local cache, pinned ones too? ' ...
                    'The files on the storage roots are not touched.'], ...
                    "Remove all", "Options", {'Remove all', 'Cancel'}, "DefaultOption", 2, ...
                    "CancelOption", 2, "Icon", "warning");
                if a ~= "Remove all"; return; end
            end
            try
                n = labclient.FileCache.removeAll();
                obj.refreshList();
                obj.say(sprintf('Removed %d file(s).', n), false);
            catch ME
                obj.say(string(ME.message), true);
            end
        end

        function verify(obj)
            %verify  Read every cached file again and remove one that no longer matches (Ctrl+E).
            obj.say("Verifying...", false);
            dlg = obj.busy("Verify", "Reading the cached files again...");
            cleanup = onCleanup(@() obj.closeBusy(dlg)); %#ok<NASGU>
            try
                R = labclient.FileCache.verify(Level="hash");
                gone = 0;
                if ~isempty(R); gone = sum(string(R.result) == "removed"); end
                obj.closeBusy(dlg);
                obj.refreshList();
                obj.say(sprintf('Checked %d file(s); %d did not match and were removed.', height(R), gone), gone > 0);
            catch ME
                obj.say(string(ME.message), true);
            end
        end

        function checkDatabase(obj)
            %checkDatabase  Ask the lab database whether each cached file is still the one it describes (F5).
            obj.say("Asking the lab database...", false);
            drawnow limitrate
            try
                r = labclient.FileCache.refresh();
                obj.refreshList();
                if ~r.Connected
                    obj.say("Not connected to the lab database: the files are shown as they were last checked.", true);
                else
                    msg = sprintf('Checked %d file(s); %d stale.', r.Checked, r.Stale);
                    if isfield(r, "Message") && strlength(string(r.Message)) > 0
                        msg = msg + " " + string(r.Message);
                    end
                    obj.say(msg, false);
                end
            catch ME
                obj.say(string(ME.message), true);
            end
        end

        function tidy(obj)
            %tidy  Apply the limits and the age limit now (Ctrl+T).
            try
                r = labclient.FileCache.tidy();
                obj.refreshList();
                msg = string(r.Message);
                if msg == ""
                    msg = sprintf('Tidied: %d removed, %s freed.', r.Removed, ...
                        labclient.CachePanel.bytesText(r.FreedBytes));
                end
                obj.say(msg, false);
            catch ME
                obj.say(string(ME.message), true);
            end
        end

        function fetchFolder(obj, root, prefix)
            %fetchFolder  Copy the registered files of a folder of a storage root into the cache (Ctrl+F); asks which when ROOT is not given.
            arguments
                obj
                root (1,1) string = ""
                prefix (1,1) string = ""
            end
            if root == "" || prefix == ""
                [root, prefix] = obj.askFolder();
                if root == "" || prefix == ""; return; end
            end
            dlg = obj.busy("Fetch folder", "Asking the lab database...", Cancelable=true);
            cleanup = onCleanup(@() obj.closeBusy(dlg)); %#ok<NASGU>
            try
                progress = @(k, n, rel) obj.progress(dlg, k, n, rel);
                cancel = @() obj.cancelled(dlg);
                [~, info] = labclient.FileCache.folder(root, prefix, Fetch=true, ...
                    Progress=progress, Cancel=cancel);
                obj.closeBusy(dlg);
                obj.refreshList();
                obj.say(obj.fetchSummary(info), false);
            catch ME
                obj.say(string(ME.message), true);
            end
        end

        function close(obj)
            %close  Close the window.
            if ~isempty(obj.Fig) && isvalid(obj.Fig)
                delete(obj.Fig);
            end
        end
    end

    methods (Static, Access = private)
        function r = parseRoles(text)
            %parseRoles  Comma-separated role names as a 1xN string (empty: none).
            parts = strtrim(split(string(text), ","));
            parts = reshape(parts(~ismissing(parts) & parts ~= ""), 1, []);
            if isempty(parts)
                r = strings(1, 0);
            else
                r = unique(parts, "stable");
            end
        end
    end

    methods (Access = private)
        function obj = CachePanel(parent, visible)
            s = labclient.Settings.load();
            c0 = s.Cache;
            pos = [120 80 880 780];
            if ~isempty(parent) && isvalid(parent)
                pp = parent.Position;
                pos(1:2) = pp(1:2) + max(0, (pp(3:4) - pos(3:4)) / 2);
            end
            f = uifigure("Name", "Local cache", "Position", pos, "Visible", "off", ...
                "Tag", "LabClientCachePanel", "KeyPressFcn", @(~, e) obj.onKey(e));
            obj.Fig = f;
            g = uigridlayout(f, [5 1]);
            g.RowHeight = {'fit', 'fit', '1x', 'fit', 'fit'};
            g.Padding = [12 12 12 12];

            % settings
            form = uigridlayout(g, [8 5]);
            form.ColumnWidth = {140, '1x', 140, '1x', 90};
            form.RowHeight = repmat({24}, 1, 8);
            form.Padding = [0 0 0 0];
            k = struct();
            k.Enabled = uicheckbox(form, "Text", "Keep local copies of files on this computer", ...
                "Value", logical(c0.Enabled), "Tooltip", ...
                "Off: files are read from the storage root every time");
            k.Enabled.Layout.Column = [1 5];
            uilabel(form, "Text", "Folder");
            k.Folder = uieditfield(form, "text", "Value", char(c0.Folder), "Placeholder", ...
                char(obj.defaultFolder()), "Tooltip", ...
                "Where the copies are kept: a folder on this computer's own disk, not a synced one and not a storage root");
            k.Folder.Layout.Column = [2 4];
            uibutton(form, "Text", "Browse...", "Tooltip", "Pick the folder", ...
                "ButtonPushedFcn", @(~, ~) obj.browse());
            uilabel(form, "Text", "Layers");
            k.Layers = uidropdown(form, "Items", {'disk', 'memory', 'both'}, "Value", char(c0.Layers), ...
                "Tooltip", "disk: copies of files; memory: values kept after reading; both: the two");
            uilabel(form, "Text", "Fetch");
            k.Fetch = uidropdown(form, "Items", {'on demand', 'prefetch only'}, "Value", char(c0.Fetch), ...
                "Tooltip", "on demand: copy a file the first time it is read; prefetch only: only files you fetch here");
            uilabel(form, "Text", "Unit");
            k.Unit = uidropdown(form, "Items", {'file', 'folder'}, "Value", char(c0.Unit), ...
                "Tooltip", "file: copy only the file read; folder: copy the other registered files of its folder too");
            uilabel(form, "Text", "Recheck");
            k.Recheck = uidropdown(form, "Items", {'none', 'size', 'size+mtime', 'hash'}, ...
                "Value", char(c0.Recheck), "Tooltip", ...
                "How a copy is checked before it is used: not at all, by size, by size and time, or by its hash now and then");
            uilabel(form, "Text", "Limit (GB)");
            k.LimitGB = uieditfield(form, "numeric", "Value", c0.LimitGB, "Limits", [0 Inf], ...
                "LowerLimitInclusive", "off", "Tooltip", "The most the cache may hold; the least recently used go first");
            uilabel(form, "Text", "Keep free (GB)");
            k.MinFreeGB = uieditfield(form, "numeric", "Value", c0.MinFreeGB, "Limits", [0 Inf], ...
                "Tooltip", "Free space to leave on the disk; 0 means no minimum");
            uilabel(form, "Text", "Remove after (days)");
            k.MaxAgeDays = uieditfield(form, "numeric", "Value", c0.MaxAgeDays, "Limits", [0 Inf], ...
                "Tooltip", "Remove files not used for this many days; 0 means never");
            uilabel(form, "Text", "Hash check every (days)");
            k.RecheckEveryDays = uieditfield(form, "numeric", "Value", c0.RecheckEveryDays, ...
                "Limits", [0 Inf], "Tooltip", "With Recheck hash: read a copy again after this many days; 0 means at every use");
            uilabel(form, "Text", "Largest file (GB)");
            k.MaxFileGB = uieditfield(form, "numeric", "Value", c0.MaxFileGB, "Limits", [0 Inf], ...
                "Tooltip", "Files larger than this are not copied; 0 means any size");
            uilabel(form, "Text", "Memory limit (GB)");
            k.MemoryLimitGB = uieditfield(form, "numeric", "Value", c0.MemoryLimitGB, "Limits", [0 Inf], ...
                "Tooltip", "The most memory the kept values may take; 0 means a quarter of this computer's memory");
            uilabel(form, "Text", "Only roles");
            k.IncludeRoles = uieditfield(form, "text", "Value", char(strjoin(c0.IncludeRoles, ", ")), ...
                "Placeholder", "e.g. raw, analysis", "Tooltip", ...
                "Copy only files of these artifact roles, separated by commas; empty means every role");
            uilabel(form, "Text", "Never roles");
            k.ExcludeRoles = uieditfield(form, "text", "Value", char(strjoin(c0.ExcludeRoles, ", ")), ...
                "Placeholder", "e.g. figure", "Tooltip", ...
                "Never copy files of these artifact roles, separated by commas; empty means none");
            k.ExcludeRoles.Layout.Column = [4 5];

            % totals
            k.Totals = uilabel(g, "Text", "", "FontWeight", "bold");

            % the files
            fp = uipanel(g, "Title", "Files in the local cache");
            fg = uigridlayout(fp, [1 1]);
            fg.Padding = [6 6 6 6];
            k.Table = uitable(fg, "ColumnName", {'File', 'Size', 'Last used', 'Pinned', 'State'}, ...
                "ColumnWidth", {'auto', 80, 150, 55, 'auto'}, "RowName", {}, "SelectionType", "row", ...
                "Multiselect", "on");

            % buttons
            bg = uigridlayout(g, [1 11]);
            bg.ColumnWidth = {'fit', 'fit', 'fit', 'fit', 'fit', 'fit', 'fit', 'fit', '1x', 'fit', 'fit'};
            bg.Padding = [0 0 0 0];
            uibutton(bg, "Text", "Save", "Tooltip", keyText("Save the settings (Ctrl+S)"), ...
                "ButtonPushedFcn", @(~, ~) obj.save());
            uibutton(bg, "Text", "Pin", "Tooltip", keyText("Keep the selected files from being removed to make room (Ctrl+P toggles)"), ...
                "ButtonPushedFcn", @(~, ~) obj.pinSelected());
            uibutton(bg, "Text", "Unpin", "Tooltip", keyText("Let the selected files be removed to make room (Ctrl+P toggles)"), ...
                "ButtonPushedFcn", @(~, ~) obj.unpinSelected());
            uibutton(bg, "Text", "Remove", "Tooltip", "Remove the selected files from the local cache (Delete)", ...
                "ButtonPushedFcn", @(~, ~) obj.removeSelected());
            uibutton(bg, "Text", "Verify", "Tooltip", keyText("Read every copy again and remove one that does not match (Ctrl+E)"), ...
                "ButtonPushedFcn", @(~, ~) obj.verify());
            uibutton(bg, "Text", "Check database", "Tooltip", ...
                "Ask the lab database whether each copy is still the file it describes (F5)", ...
                "ButtonPushedFcn", @(~, ~) obj.checkDatabase());
            uibutton(bg, "Text", "Tidy", "Tooltip", keyText("Apply the limits and the age limit now (Ctrl+T)"), ...
                "ButtonPushedFcn", @(~, ~) obj.tidy());
            uibutton(bg, "Text", "Fetch folder...", "Tooltip", ...
                keyText("Copy the registered files of a folder of a storage root now (Ctrl+F)"), ...
                "ButtonPushedFcn", @(~, ~) obj.fetchFolder());
            uibutton(bg, "Text", "Remove all...", "Tooltip", "Empty the local cache, pinned files too (asks first)", ...
                "ButtonPushedFcn", @(~, ~) obj.removeAll());
            uibutton(bg, "Text", "Help", "Tooltip", "This window on the client's wiki (F1)", ...
                "ButtonPushedFcn", @(~, ~) labclient.Help.open("local_cache", obj.Fig));
            uibutton(bg, "Text", "Close", "Tooltip", "Close (Esc)", ...
                "ButtonPushedFcn", @(~, ~) obj.close());

            k.Message = uilabel(g, "Text", "", "WordWrap", "on");
            obj.Ctl = k;
            obj.refreshList();
            if visible
                f.Visible = "on";
            end
        end

        function onKey(obj, e)
            mods = string(e.Modifier);
            ctrl = any(mods == "control") || any(mods == "command");
            key = string(e.Key);
            if ctrl && (ismember(key, ["slash", "questionmark"]) || string(e.Character) == "?")
                uialert(obj.Fig, keyText(sprintf(['Ctrl+S   Save the settings\n' ...
                    'Ctrl+P   Pin or unpin the selected files\n' ...
                    'Delete   Remove the selected files (asks first)\n' ...
                    'Ctrl+E   Verify: read every copy again\n' ...
                    'F5       Check the lab database\n' ...
                    'Ctrl+T   Tidy: apply the limits now\n' ...
                    'Ctrl+F   Fetch a folder of a storage root\n' ...
                    'F1       Help: this window on the client''s wiki\n' ...
                    'Esc      Close (also Ctrl+W)\n' ...
                    'Ctrl+?   This list'])), "Keyboard shortcuts", "Icon", "info");
            elseif ctrl && key == "s"
                obj.save();
            elseif ctrl && key == "p"
                obj.togglePin();
            elseif ctrl && key == "e"
                obj.verify();
            elseif ctrl && key == "t"
                obj.tidy();
            elseif ctrl && key == "f"
                obj.fetchFolder();
            elseif key == "f5"
                obj.checkDatabase();
            elseif key == "f1"
                labclient.Help.open("local_cache", obj.Fig);
            elseif key == "delete"
                obj.removeSelected();
            elseif key == "escape" || (ctrl && key == "w")
                obj.close();
            end
        end

        function keys = selectedKeys(obj)
            %selectedKeys  The keys of the selected rows (says so when none is selected).
            keys = strings(0, 1);
            sel = obj.Ctl.Table.Selection;
            if isempty(sel)
                obj.say("Select files in the table first.", true);
                return
            end
            rows = unique(sel(:)).';   % SelectionType "row": the row numbers
            rows = rows(rows <= numel(obj.Keys));
            keys = obj.Keys(rows);
        end

        function setPinned(obj, pin)
            keys = obj.selectedKeys();
            if isempty(keys); return; end
            try
                if pin
                    n = labclient.FileCache.pin(keys);
                    word = "Pinned";
                else
                    n = labclient.FileCache.unpin(keys);
                    word = "Unpinned";
                end
                obj.refreshList();
                obj.say(sprintf('%s %d file(s).', word, n), false);
            catch ME
                obj.say(string(ME.message), true);
            end
        end

        function showTotals(obj)
            s = labclient.FileCache.status();
            if ~s.Enabled
                t = "The local cache is off.";
            else
                t = sprintf('%d file(s), %s of %s used, %s free; %d pinned, %d stale; memory %s used.', ...
                    s.Files, labclient.CachePanel.bytesText(s.UsedBytes), ...
                    labclient.CachePanel.bytesText(s.LimitBytes), ...
                    labclient.CachePanel.bytesText(s.FreeBytes), s.Pinned, s.Stale, ...
                    labclient.CachePanel.bytesText(s.MemoryBytes));
            end
            if strlength(string(s.Problem)) > 0
                t = t + " " + string(s.Problem);
            end
            obj.Ctl.Totals.Text = char(t);
            obj.Ctl.Totals.Tooltip = char(string(s.Warning));
        end

        function d = defaultFolder(~)
            d = "";
            try
                d = string(fullfile(labclient.DB.folder(), "filecache"));
            catch
            end
        end

        function browse(obj)
            d = uigetdir("", "The folder for the local cache on this computer");
            figure(obj.Fig);
            if ischar(d)
                obj.Ctl.Folder.Value = d;
            end
        end

        function [root, prefix] = askFolder(obj)
            %askFolder  Ask which storage root and which folder below it (a small modal window).
            root = "";
            prefix = "";
            R = labclient.Settings.load().Roots;
            if isempty(R)
                obj.say("No storage root is mapped on this computer: map one in the Database window.", true);
                return
            end
            names = reshape(string({R.Name}), 1, []);
            d = uifigure("Name", "Fetch folder", "Position", [0 0 440 150], "WindowStyle", "modal", ...
                "Tag", "LabClientCacheFetch", "UserData", struct("ok", false));
            try
                pp = obj.Fig.Position;
                d.Position(1:2) = pp(1:2) + max(0, (pp(3:4) - d.Position(3:4)) / 2);
            catch
            end
            g = uigridlayout(d, [3 2]);
            g.ColumnWidth = {100, '1x'};
            g.RowHeight = {24, 24, 30};
            uilabel(g, "Text", "Storage root");
            dd = uidropdown(g, "Items", cellstr(names), "Value", char(names(1)));
            uilabel(g, "Text", "Folder");
            ed = uieditfield(g, "text", "Placeholder", "folder below the root, e.g. subject1/session2");
            bg = uigridlayout(g, [1 4]);
            bg.Layout.Column = [1 2];
            bg.ColumnWidth = {70, '1x', 90, 90};
            bg.Padding = [0 0 0 0];
            uibutton(bg, "Text", "Help", "Tooltip", "Fetching a folder, on the client's wiki (F1)", ...
                "ButtonPushedFcn", @(~, ~) labclient.Help.open("fetch_folder", d));
            uilabel(bg, "Text", "");
            uibutton(bg, "Text", "Fetch", "ButtonPushedFcn", @(~, ~) answer(true));
            uibutton(bg, "Text", "Cancel", "ButtonPushedFcn", @(~, ~) answer(false));
            d.KeyPressFcn = @(~, e) keyed(e);
            d.CloseRequestFcn = @(~, ~) answer(false);
            uiwait(d);
            if isvalid(d)
                res = d.UserData;
                if res.ok
                    root = string(dd.Value);
                    p = strtrim(strrep(string(ed.Value), "\", "/"));
                    prefix = regexprep(p, "^/+|/+$", "");
                end
                delete(d);
            end
            if root ~= "" && prefix == ""
                root = "";
                obj.say("Give the folder below the storage root.", true);
            end

            function answer(ok)
                if isvalid(d)
                    d.UserData = struct("ok", ok);
                    uiresume(d);
                end
            end

            function keyed(e)
                mods = string(e.Modifier);
                ctrl = any(mods == "control") || any(mods == "command");
                key = string(e.Key);
                if ctrl && (ismember(key, ["slash", "questionmark"]) || string(e.Character) == "?")
                    uialert(d, keyText(sprintf(['Enter    Fetch\n' ...
                        'Esc      Cancel\n' ...
                        'F1       Help: fetching a folder, on the client''s wiki\n' ...
                        'Ctrl+?   This list'])), "Keyboard shortcuts", "Icon", "info");
                elseif key == "f1"
                    labclient.Help.open("fetch_folder", d);
                elseif key == "return"
                    answer(true);
                elseif key == "escape"
                    answer(false);
                end
            end
        end

        function dlg = busy(obj, title, message, opts)
            arguments
                obj
                title (1,1) string
                message (1,1) string
                opts.Cancelable (1,1) logical = false
            end
            dlg = [];
            try
                dlg = uiprogressdlg(obj.Fig, "Title", char(title), "Message", char(message), ...
                    "Indeterminate", "on", "Cancelable", logical(opts.Cancelable));
            catch
            end
        end

        function closeBusy(~, dlg)
            try
                if ~isempty(dlg) && isvalid(dlg)
                    close(dlg);
                end
            catch
            end
        end

        function progress(~, dlg, k, n, rel)
            try
                if ~isempty(dlg) && isvalid(dlg)
                    dlg.Indeterminate = "off";
                    dlg.Value = min(1, max(0, (k - 1) / max(n, 1)));
                    dlg.Message = char(sprintf('%d of %d: %s', k, n, string(rel)));
                end
            catch
            end
        end

        function tf = cancelled(~, dlg)
            tf = false;
            try
                tf = ~isempty(dlg) && isvalid(dlg) && dlg.CancelRequested;
            catch
            end
        end

        function t = fetchSummary(~, info)
            t = "Nothing to fetch.";
            try
                files = info.Files;
                if isempty(files) || height(files) == 0
                    t = "No registered file found in that folder.";
                else
                    r = string(files.result);
                    t = sprintf('%d file(s) fetched, %d already in the cache, %d refused, %d did not match, %d busy, %d not tried.', ...
                        sum(r == "fetched"), sum(r == "cached"), sum(r == "refused"), ...
                        sum(r == "mismatch"), sum(r == "busy"), sum(r == "cancelled"));
                    t = string(t);
                end
                if isfield(info, "Why") && strlength(string(info.Why)) > 0
                    t = t + " " + string(info.Why);
                end
            catch
            end
        end

        function say(obj, text, isError)
            if isempty(obj.Fig) || ~isvalid(obj.Fig)
                return
            end
            obj.Ctl.Message.Text = char(text);
            if isError
                obj.Ctl.Message.FontColor = [0.75 0.10 0.10];
            else
                obj.Ctl.Message.FontColor = [0.15 0.15 0.15];
            end
        end
    end
end
