# Architecture and contracts

*Track: connecting a program.* The authority is
[`docs/architecture.md`](https://github.com/dstolz/CarasLabDB-client/blob/main/docs/architecture.md).
It says which repository holds what, the versions that the parts agree on
(interface, schema, record format, file cache format), where this computer
keeps things, and what the server's functions do.

| Repository | Holds |
|---|---|
| [CarasLabDB](https://github.com/dstolz/CarasLabDB) | The server. Never part of a program |
| CarasLabDB-client | `@CarasLabDB` and `+labclient` for MATLAB; the Python and R packages |
| [CarasLabDB-app](https://github.com/dstolz/CarasLabDB-app) | The MATLAB desktop app |

`python external/CarasLabDB-client/tools/check_integration.py .`, run in a
program's checkout, fails when the program has crossed the boundary.
