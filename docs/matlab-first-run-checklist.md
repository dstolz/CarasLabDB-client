# MATLAB checklist: what CI runs, and what still needs a person

The MATLAB class (`@CarasLabDB`) and the shared client (`+labclient`) are under
`matlab/`. The test suite in `tests/matlab` has been run **in MATLAB, in CI**:
R2024b, R2025a and R2026b on Linux, against PostgreSQL 16
(`.github/workflows/tests.yml`, job `matlab`), on macOS in the newest release
without a database (job `matlab-macos`: the tests that need none), and on the Windows workstation
with `tests\Run-MatlabTests.ps1`. That first execution found and
fixed problems in the test fixture, in the GUI tests, and in how the class
uses transactions
([matlab-database-toolbox-notes.md](matlab-database-toolbox-notes.md)).

What this does **not** establish:

- **The database tests need the server repository.** They apply its
  `design_docs/schema.sql` and `grants.sql`: set `CARASLABDB_SERVER_DIR` to a
  checkout of it (default: a folder `CarasLabDB` beside this repository).

```matlab
addpath(pwd)                              % repository root: useLabClient.m only
addpath(fullfile(pwd, "matlab"))          % @CarasLabDB and +labclient
results = runtests("tests/matlab")
```

On macOS and Linux run `addpath("tests"); run_matlab_tests` in MATLAB (the
commands above, which is also what CI runs); the database tests are included
when `CARASLABDB_MTEST_ADMIN` is set (and `CARASLABDB_MTEST_ADMIN_PASSWORD`,
`_HOST`, `_PORT`, `CARASLABDB_SERVER_DIR`), and left out otherwise. On
Windows run them with `tests\Run-MatlabTests.ps1 [-Admin <login>]
[-Database <name>] [-PrefDir <folder>] [-ServerDir <folder>] [Class[/method] ...]`: MATLAB then runs on a
desktop that is never shown (`-Visible` to watch).

A failure in any item below is a bug to report, not something to work around.

(GNU Octave cannot run this code. `python tests/check_matlab_syntax.py`, also
in CI, only parses every MATLAB file with it, which catches syntax errors and
nothing else.)

## 1. Class (`@CarasLabDB`)

Covered by the tests that pass in CI on Linux; the test is named where one
item maps to one test:

- The class loads; constructor checks (`TagTests/constructionChecks`).
- `fileChecksum` for `'abc'`, an empty file and an 8 MiB + 5 byte file
  (`VariableTests/fileChecksumMatchesKnownHashes`).
- `addArtifactFromFile`: relative path, size, checksum, and a file outside
  the root (`VariableTests/artifactFromFileWorksOutPathSizeAndChecksum`,
  `artifactFromFileIsRegistered`).
- The person comes from the login (`VariableTests/personComesFromTheLogin`,
  `personComesFromTheLoginOnTheServer`).
- Variables: set, update, unset, history, units mismatch, definitions, name
  canonicalisation (`VariableTests`).
- Retraction, including the required reason (`VariableTests`).
- `addHusbandryBatch`: all-or-none, validation before writing, and with
  `EventIds=` the same sheet sent twice stored once.
- Corrections: files move with the event, inputs and tags are carried,
  variables are carried once, a failure leaves nothing behind (`TagTests`,
  `VariableTests/correctionCarriesVariablesOnce`).
- `Clear=` on updates, and setting and clearing the same column.
- Tag filters, including a mistyped token.
- Transactions: atomic on failure, refused inside a caller's transaction, and
  not half-committed when the driver retries a statement
  (`TagTests/retriedStatementCannotHalfCommit`).
- `runReadOnlyQuery` refuses a write.
- `examples/carasLabDB_demo.m` runs end to end with no warning.

Still to do by hand, on Windows:

- [ ] **Run the suite** on a workstation, with and without
      `CARASLABDB_MTEST_ADMIN`.
- [ ] **`fileChecksum` on a real recording.** Hash one and compare with
      `certutil -hashfile <file> SHA256`. A wrong hash here would register
      wrong checksums, so do not skip it.
- [ ] **Windows path case.** Register a file typed in the wrong case
      (`z:\DATA\...\raw.dat`) and check `info.relative_path` has the on-disk
      spelling. A mapped drive against a UNC `RootPath` should raise
      `fileNotUnderRoot`.
- [ ] **Schema check against a real older database.** Against a version-4
      database the constructor errors with
      `CarasLabDB:schemaVersionMismatch`; with `AllowSchemaMismatch=true` it
      warns instead. (CI checks this with a fake connection only.)
- [ ] **`addHusbandryBatch` input types.** String, cellstr and categorical
      `subject_id` columns all work.

Still to do by hand, on a Mac (CI runs only the tests that need no database
there):

- [ ] **Run the suite with a database**, `CARASLABDB_MTEST_ADMIN` set.
- [ ] **macOS path case.** Register a file typed in the wrong case under
      `/Volumes/...` and check `info.relative_path` has the on-disk spelling.
- [ ] **The windows' keys.** In the Database, Local cache and subject
      windows, Cmd+S, Cmd+E (verify), Cmd+? and the others act and are shown
      as "Cmd"; none is taken by macOS first.
- [ ] **A long hash.** Record an output over the hashing limit and check the
      out-of-process `shasum` job finishes with the same hash as
      `shasum -a 256 <file>`.

## 2. GUI

The desktop app (`@CarasLabDBApp`) is in the repository CarasLabDB-app, which
holds this one as a submodule; its checklist and its GUI tests are there.

## 3. Known limits to keep in mind

- `fileChecksum` needs the Java virtual machine (the normal desktop MATLAB).
- `normalizeVariableName` treats only ASCII whitespace as space; a name
  containing a non-breaking space is refused locally where the database would
  have accepted it.
- Moving an event that has no session to another subject fails, and rolls
  back, if one of its files is filed under a session of the old subject:
  correct the file first.
