function [ok, why] = useLabClient(needed)
%USELABCLIENT Make the lab database client (+labclient) usable in this MATLAB; never an error.
%   [ok, why] = useLabClient(needed)
%
%   The one function a program calls to load this repository, which it holds
%   as the submodule external/CarasLabDB-client. NEEDED is the interface
%   version the program was written for (labclient.Api.Version). OK says
%   whether the client can be used; WHY is "" or one sentence for a person.
%
%   One MATLAB uses one copy of the client. The copy beside this function is
%   put on the path only when no +labclient is there yet. When another
%   program's copy is there already, that one is used if its version is
%   NEEDED or later; otherwise OK is false. Two copies are never on the path
%   together: MATLAB would mix their files.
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

arguments
    needed (1,1) double {mustBeInteger, mustBePositive}
end

ok = false;
why = "";
here = string(fileparts(mfilename("fullpath")));
try
    inUse = loadedFrom();
    if inUse == ""
        own = fullfile(here, "matlab");
        if ~isfolder(fullfile(own, "+labclient"))
            why = "The lab database client in " + here + " is incomplete: run git submodule update --init.";
            return
        end
        addpath(own);
        inUse = own;
    end
    if exist("labclient.Api", "class") ~= 8
        why = "The lab database client in " + inUse + " is too old to say its version: remove that folder " + ...
            "from the MATLAB path and restart MATLAB.";
        return
    end
    if labclient.Api.Version < needed
        why = sprintf("The lab database client in use (%s) is version %d; this program needs version %d or later. " + ...
            "Update it there, or start this program in a MATLAB of its own.", ...
            inUse, labclient.Api.Version, needed);
        return
    end
    ok = true;
catch ME
    why = "The lab database client could not be loaded: " + string(ME.message);
end
end

function folder = loadedFrom()
%LOADEDFROM The folder on the path that holds the +labclient in use, or "".
    folder = "";
    for p = reshape(string(strsplit(path, pathsep)), 1, [])
        if p ~= "" && isfolder(fullfile(p, "+labclient"))
            folder = p;
            return
        end
    end
end
