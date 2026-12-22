function writeJsonFile(file, s, opts)
%writeJsonFile  Write a struct as pretty-printed JSON, atomically.
%   writeJsonFile(file, s) encodes S with jsonencode, writes it to a
%   temporary file next to FILE and renames it into place, so a crash
%   mid-write never leaves a truncated file, and two processes writing one
%   file never share a temporary name. Text=true: S is JSON text already
%   (a string or char row), written as it is with the same atomic rename.
%
%   It throws, or the file is complete: the bytes written are counted, the
%   file is closed and its size is looked at before the rename, so a full
%   disk leaves FILE as it was (fwrite and fclose only report a short write,
%   they raise nothing). Durable=true also asks the system to put the bytes
%   on the disk before the rename (a record of the outbox); where that
%   cannot be done the file is written all the same.
%
%   The text is written as UTF-8, whatever this MATLAB's default is.
%
%   Private to the package, so it needs nothing outside itself. Error
%   identifier labclient:writeJsonFile:CannotWrite.

arguments
    file (1,1) string
    s
    opts.Pretty (1,1) logical = true
    opts.Text (1,1) logical = false
    opts.Durable (1,1) logical = false
end

if opts.Text
    txt = char(s);
    if ~isrow(txt)
        error('labclient:writeJsonFile:CannotWrite', 'Text must be one string or char row of JSON.');
    end
elseif opts.Pretty
    try
        txt = jsonencode(s, 'PrettyPrint', true);
    catch
        txt = jsonencode(s);   % releases before PrettyPrint support
    end
else
    txt = jsonencode(s);
end

file = char(file);
[outDir, base, ext] = fileparts(file);
if outDir == ""
    outDir = pwd;
end
if ~isfolder(outDir)
    [ok, msg] = mkdir(outDir);
    if ~ok
        error('labclient:writeJsonFile:CannotWrite', 'Cannot create %s: %s', outDir, msg);
    end
end
[~, uid] = fileparts(tempname);   % a name of this write's own
tmp = fullfile(outDir, ['~' base ext '.' uid '.partial']);

bytes = unicode2native(txt, 'UTF-8');
fid = fopen(tmp, 'w');
if fid < 0
    error('labclient:writeJsonFile:CannotWrite', 'Cannot open %s for writing.', tmp);
end
why = '';
try
    standIn = labclient.DB.fileFcn("write");   % a test's, else none
    if isempty(standIn)
        n = fwrite(fid, bytes, 'uint8');
    else
        n = standIn(fid, bytes);
    end
    if n ~= numel(bytes)
        why = sprintf('only %d of %d bytes could be written (is the disk full?)', n, numel(bytes));
    end
catch ME
    why = ['the write failed: ' ME.message];
end
if fclose(fid) ~= 0 && isempty(why)
    why = 'its last bytes could not be written (is the disk full?)';
end
if isempty(why) && opts.Durable
    toDisk(tmp);
end
if isempty(why)
    d = dir(tmp);
    if ~isscalar(d) || d.bytes ~= numel(bytes)
        why = sprintf('it does not have the %d bytes written to it (is the disk full?)', numel(bytes));
    end
end
if ~isempty(why)
    if isfile(tmp); delete(tmp); end
    error('labclient:writeJsonFile:CannotWrite', 'Cannot write %s: %s', file, why);
end

[ok, msg] = movefile(tmp, file, 'f');
if ~ok
    if isfile(tmp); delete(tmp); end
    error('labclient:writeJsonFile:CannotWrite', 'Cannot move %s to %s: %s', tmp, file, msg);
end
end

function toDisk(file)
%toDisk  Ask the system to write what it holds of FILE (a char row, closed) to the disk, by Java's FileDescriptor.sync.
%   fsync / FlushFileBuffers on a second handle of the file, which covers
%   what the first one wrote. It says nothing of the rename after it (a
%   folder is not synced: after a power cut the old file may be the one
%   there, whole). Without Java, or where it fails, nothing is done.
try
    f = java.io.RandomAccessFile(java.io.File(file), 'rw');
    closeIt = onCleanup(@() f.close());
    f.getFD().sync();
catch
end
end
