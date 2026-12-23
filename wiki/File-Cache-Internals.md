# File cache internals

*Track: connecting a program.* The user's view is on
[The local file cache](Local-File-Cache). The format and the rules are in
[`docs/architecture.md`, section 7](https://github.com/dstolz/CarasLabDB-client/blob/main/docs/architecture.md#7-the-local-file-cache)
and `help labclient.FileCache`.

A program that reads a registered file asks the client for a path:

```matlab
[p, info] = labclient.FileCache.pathOf(row);   % row: a row of getArtifacts, or an artifact id
if p ~= "", x = readmatrix(p); end             % info.Where: "cache", "nas" or "none"
v = labclient.FileCache.load(row, @loadSession);   % a loaded value kept in memory
```

It must work the same with the cache off. `labclient:FileCache:Mismatch` means
the file on the storage root is not the bytes the database describes: do not
analyse it. A program has no cache window or settings of its own.
