function [ok, why] = useLabClient(needed)
%USELABCLIENT Make the lab database client (+labclient) usable in this MATLAB; never an error.
%   [ok, why] = useLabClient(needed)
%
%   The one function a program calls to load this repository, which it holds
%   as the submodule external/CarasLabDB-client. NEEDED is the interface
%   version the program was written for (labclient.Api.Version). OK says
%   whether the client can be used; WHY is "" or one sentence for a person.
%   It never throws: whatever goes wrong is OK = false with a WHY.
%
%   One MATLAB uses one copy of the client. The copy beside this function
%   (its folder matlab/) is put on the path only when no +labclient is there
%   yet. When another program's copy is there already, that one is used if
%   its interface version is NEEDED or later; otherwise OK is false and WHY
%   names both folders. A copy from before labclient.Api existed, an
%   incomplete copy, and two different copies already on the path are OK =
%   false too. A second copy is never put on the path: MATLAB would mix the
%   files of the two.
%
%   A program calls it like this, once, in the one place that decides
%   whether the database can be used (see INTEGRATING.md):
%
%     folder = fullfile(programRoot, "external", "CarasLabDB-client");
%     if isfile(fullfile(folder, "useLabClient.m"))
%         addpath(folder);                       % never genpath
%         [ok, why] = useLabClient(10);
%     else
%         ok = false;
%         why = "The lab database client is missing: run git submodule update --init.";
%     end
%
%   See also labclient.Api, labclient.Sync, labclient.DB.

ok = false;
why = "";
try
    if ~(isnumeric(needed) && isscalar(needed) && isfinite(needed) && needed >= 1 && needed == fix(needed))
        why = "useLabClient needs the interface version the program was written for, a whole number (1 or more).";
        return
    end
    here = string(fileparts(mfilename("fullpath")));
    own = string(fullfile(here, "matlab"));
    found = copiesOnPath();
    if isempty(found)
        if ~isfile(fullfile(own, "+labclient", "Api.m")) || ~isfolder(fullfile(own, "@CarasLabDB"))
            why = "The lab database client in " + here + " is incomplete: run git submodule update --init.";
            return
        end
        addpath(char(own));
        found = copiesOnPath();
        if isempty(found)
            why = "The lab database client in " + own + " could not be put on the MATLAB path.";
            return
        end
    end
    if numel(found) > 1
        why = "More than one copy of the lab database client is on the MATLAB path (" + ...
            strjoin(found, ", ") + "): MATLAB would mix their files. Remove all but one, " + ...
            "and never add external/CarasLabDB-client to the path with genpath.";
        return
    end
    inUse = found;
    if exist("labclient.Api", "class") ~= 8
        why = "The lab database client in use (" + inUse + ") is too old to say its version: " + ...
            "remove that folder from the MATLAB path and restart MATLAB, or start this program " + ...
            "in a MATLAB of its own. This program brings " + own + ".";
        return
    end
    have = labclient.Api.Version;
    if have < needed
        why = sprintf("The lab database client in use (%s) is version %d; this program needs version %d or later. " + ...
            "Update the copy that is on the path (the submodule external/CarasLabDB-client of the program that put it there), " + ...
            "or start this program in a MATLAB of its own. This program brings %s.", ...
            inUse, have, needed, own);
        return
    end
    ok = true;
catch ME
    ok = false;
    why = "The lab database client could not be loaded: " + string(ME.message);
end
end

function found = copiesOnPath()
%COPIESONPATH The distinct folders on the MATLAB path that hold a +labclient package (none, one, or several).
    found = strings(1, 0);
    keys = strings(1, 0);
    for p = reshape(string(strsplit(path, pathsep)), 1, [])
        if p == "" || ~isfolder(fullfile(p, "+labclient")); continue; end
        key = lower(regexprep(char(p), '[\\/]+$', ''));
        key = string(strrep(key, '\', '/'));
        if any(keys == key); continue; end
        keys(end + 1) = key; %#ok<AGROW>
        found(end + 1) = p; %#ok<AGROW>
    end
end
