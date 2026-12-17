function tf = caseBlind()
%caseBlind  Whether this computer's paths ignore letter case: true on Windows and macOS, false on Linux.
%   TF = labclient.caseBlind() is the one place the package decides it.
%   Windows (NTFS, SMB shares) and macOS (APFS and HFS+ as formatted by
%   default, SMB mounts) find "Rig/A.mat" under "rig/a.mat", so two
%   spellings of one path are one file there; Linux file systems tell them
%   apart. A macOS volume formatted case-sensitive is taken as
%   case-insensitive all the same.
%
%   See also labclient.pathKey, labclient.Roots, labclient.FileCache.

tf = ispc || ismac;
end
