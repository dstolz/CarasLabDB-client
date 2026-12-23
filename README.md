# CarasLabDB-client

The client of the Caras Lab database, for MATLAB, Python and R.

**Connecting a program to the lab database?** Add *this* repository to it as a
submodule at `external/CarasLabDB-client` and follow
[INTEGRATING.md](INTEGRATING.md). The server repository,
[CarasLabDB](https://github.com/dstolz/CarasLabDB), is never added to a
program.

| Folder | What |
|---|---|
| `matlab/+labclient` | Recording from a program, also while the server is out of reach: an outbox on disk, a sender, a status light, a settings window, an optional local cache of registered files |
| `matlab/@CarasLabDB` | The whole database from a MATLAB script, while the server is up |
| `python/`, `r/caraslabdb/` | The same methods for Python and R |
| `useLabClient.m` | The one function a MATLAB program calls to load the client |
| `wiki/` | The pages of the GitHub wiki, and the topics the windows' Help (F1) opens |
| `tools/check_integration.py` | Checks that a program uses the client as it should |
| `docs/architecture.md` | Which repository holds what, and the contract between them |

A guide for lab members and for those who connect a program is the
[wiki](https://github.com/dstolz/CarasLabDB-client/wiki) (its pages are the
folder `wiki/`).

The desktop app for browsing and entering data is
[CarasLabDB-app](https://github.com/dstolz/CarasLabDB-app).

The code version is in [VERSION](VERSION): the last two digits of the year and
a capital letter, **27A** first, then 27B, and 28A the first of 2028
(`CarasLabDB.ClientVersion` in MATLAB, `caraslabdb.__version__` in Python,
`client_version` in R; `python tools/code_version.py` checks that they
agree). The server and the app use the same scheme.

MATLAB R2024b or later with Database Toolbox; Python 3 with psycopg 3; R with
DBI and RPostgres. License: see [LICENSE](LICENSE).
