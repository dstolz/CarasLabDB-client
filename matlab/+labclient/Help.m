classdef Help
    % labclient.Help  The client wiki's page about a window of this package, opened in the web browser.
    %   Every window of the package has a Help button, and F1, which open the
    %   window's section of the client's wiki. The topics are those of
    %   wiki/help-topics.json in the client's repository (read beside this
    %   package, so it is found where the client is a submodule):
    %
    %     url = labclient.Help.url(topic)            % the address of a topic's page
    %     ok = labclient.Help.open(topic, fig)       % open it in the web browser
    %     s = labclient.Help.settings()              % Enabled, BaseURL
    %     labclient.Help.settings(Enabled=false)     % a computer without internet access
    %     labclient.Help.settings(BaseURL="https://...")   % a copy of the wiki elsewhere; "" = the client's
    %
    %   url and open never throw: help must not get in the way of the window
    %   it is about. A topic that is not in the map, or a map that cannot be
    %   read, gives the wiki's Home page. When help is switched off, or no
    %   browser can be opened, open says where the page is instead. Only
    %   https addresses made here are opened, with nothing of the data in
    %   them. The settings are one preference ("Help") of the client's own
    %   (labclient.Prefs); a test stands its own function in for the
    %   browser with useBrowser.
    %
    %   See also labclient.Panel, labclient.CachePanel, labclient.SubjectAssignDialog.

    properties (Constant)
        Base = "https://github.com/dstolz/CarasLabDB-client/wiki"   % the client's wiki
        BasePattern = "^https://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._~/-]*)?$"
        Name = "Help"   % the preference of labclient.Prefs
    end

    methods (Static)
        function u = url(topic, base)
            %url  The address of TOPIC's page and section; the Home page for a topic that is not known.
            %   BASE, when given, is the wiki's address in place of the one
            %   the settings name (which an address that is not https never
            %   replaces).
            arguments
                topic (1,1) string
                base (1,1) string = ""
            end
            if ismissing(base) || strlength(base) == 0
                base = labclient.Help.settings().BaseURL;
            end
            if strlength(base) == 0 || isempty(regexp(base, labclient.Help.BasePattern, "once"))
                base = labclient.Help.Base;
            end
            base = regexprep(base, "/+$", "");
            u = base + "/Home";
            try
                map = jsondecode(fileread(labclient.Help.mapFile()));
                if ismissing(topic) || ~isvarname(char(topic)) || ~isfield(map.topics, char(topic))
                    return
                end
                t = map.topics.(char(topic));
                page = string(t.page);
                if isempty(regexp(page, "^[A-Za-z0-9-]+$", "once"))
                    return
                end
                section = page;
                if ~isempty(t.anchor)
                    anchor = string(t.anchor);
                    if isempty(regexp(anchor, "^[a-z0-9_-]+$", "once"))
                        return
                    end
                    section = page + "#" + anchor;
                end
                u = base + "/" + section;
            catch
                % the map cannot be read: the Home page
            end
        end

        function [ok, message] = open(topic, fig)
            %open  Open the help of TOPIC in the web browser (F1, Help).
            %   OK is true when the browser was opened. Otherwise MESSAGE
            %   says why, with the page's address, and is shown in an alert
            %   on the window FIG (printed without one). Never an error.
            arguments
                topic (1,1) string
                fig = []
            end
            ok = false;
            message = "";
            try
                u = labclient.Help.url(topic);
                if ~labclient.Help.settings().Enabled
                    message = "Online help is switched off on this computer. The page is" + newline + newline + ...
                        u + newline + newline + "To switch it on: labclient.Help.settings(Enabled=true)";
                else
                    why = "";
                    try
                        f = labclient.Help.browser();
                        if isempty(f)
                            stat = web(char(u), "-browser");
                        else
                            stat = f(u);
                        end
                        ok = isempty(stat) || all(stat == 0);
                    catch openErr
                        why = newline + newline + string(openErr.message);
                    end
                    if ~ok
                        message = "The web browser could not be opened. The page is" + newline + newline + u + why;
                    end
                end
            catch ME
                message = "Help could not be opened: " + string(ME.message) + newline + newline + ...
                    "The wiki is " + labclient.Help.Base;
            end
            if ~ok
                labclient.Help.say(fig, message);
            end
        end

        function s = settings(opts)
            %settings  Whether online help is used on this computer, and where it is.
            %   S is a struct with Enabled (default true) and BaseURL (""
            %   for the client's own wiki). With Enabled= or BaseURL= they are
            %   stored; BaseURL must be an https address or ""
            %   (labclient:Help:BadAddress, and nothing is stored).
            arguments
                opts.Enabled logical {mustBeScalarOrEmpty} = logical.empty
                opts.BaseURL string {mustBeScalarOrEmpty} = string.empty
            end
            s = struct("Enabled", true, "BaseURL", "");
            try
                if labclient.Prefs.ispref(labclient.Help.Name)
                    h = labclient.Prefs.getpref(labclient.Help.Name);
                    if isstruct(h) && isscalar(h)
                        if isfield(h, "Enabled") && islogical(h.Enabled) && isscalar(h.Enabled)
                            s.Enabled = h.Enabled;
                        end
                        if isfield(h, "BaseURL") && isstring(h.BaseURL) && isscalar(h.BaseURL) && ~ismissing(h.BaseURL)
                            s.BaseURL = h.BaseURL;
                        end
                    end
                end
            catch
                % preferences that cannot be read: the defaults
            end
            if isempty(opts.Enabled) && isempty(opts.BaseURL)
                return
            end
            if ~isempty(opts.Enabled)
                s.Enabled = opts.Enabled;
            end
            if ~isempty(opts.BaseURL)
                base = strtrim(opts.BaseURL);
                if ismissing(base) || (strlength(base) > 0 && ...
                        isempty(regexp(base, labclient.Help.BasePattern, "once")))
                    error("labclient:Help:BadAddress", ...
                        "The help's address must start with https:// and hold no spaces.");
                end
                s.BaseURL = base;
            end
            labclient.Prefs.setpref(labclient.Help.Name, s);
        end

        function file = mapFile()
            %mapFile  wiki/help-topics.json of the repository this package is in.
            here = fileparts(mfilename("fullpath"));      % .../matlab/+labclient
            file = string(fullfile(fileparts(fileparts(here)), "wiki", "help-topics.json"));
        end
    end

    methods (Static, Hidden)
        % The tests stand a function in for the web browser; nothing else does.

        function f = browser(new)
            %browser  The function a test put in place of the web browser, [] when none.
            persistent fcn
            if nargin > 0; fcn = new; end
            f = fcn;
        end

        function restore = useBrowser(fcn)
            %useBrowser  Open help with FCN (status = fcn(url)) until RESTORE is cleared (tests).
            arguments
                fcn (1,1) function_handle
            end
            before = labclient.Help.browser();
            labclient.Help.browser(fcn);
            restore = onCleanup(@() labclient.Help.browser(before));
        end
    end

    methods (Static, Access = private)
        function say(fig, message)
            %say  An alert on FIG, or a line in the Command Window without one.
            try
                if isa(fig, "matlab.ui.Figure") && isscalar(fig) && isvalid(fig)
                    uialert(fig, message, "Help", "Icon", "info");
                    return
                end
            catch
                % a window that takes no alert: printed
            end
            fprintf("%s\n", message);
        end
    end
end
