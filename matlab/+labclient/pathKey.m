function k = pathKey(p)
%pathKey  Paths as comparable keys: "/" separators, no trailing separator, lower case where paths ignore case.
%   K = labclient.pathKey(P) for a string array P. Where paths ignore case
%   (labclient.caseBlind: Windows and macOS), two spellings of one folder
%   give one key.
%
%   See also labclient.caseBlind, labclient.Roots, labclient.Sync.

k = string(p);
k = replace(k, "\", "/");
k = regexprep(k, "/+$", "");
if labclient.caseBlind()
    k = lower(k);
end
end
