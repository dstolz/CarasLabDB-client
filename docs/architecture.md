# Architecture: the server, the client, the app and the programs

Decided by the lab on 2026-12-15. This is the contract the repositories are
built to. Where another document disagrees with it, this one is right.

## 1. The repositories

| Repository | Holds | Is used by others as |
|---|---|---|
| `CarasLabDB` | The **server**: schema, grants, web pages, MCP server, NAS importer, backup tools | **Nothing.** Never a submodule, never a folder on a path, never copied, never looked for beside a program |
| `CarasLabDB-client` (this one) | The **client**: `@CarasLabDB` and `+labclient` for MATLAB, the Python and R packages | A git submodule at `external/CarasLabDB-client`; for Python and R also an installed package |
| `CarasLabDB-app` | The MATLAB desktop app `@CarasLabDBApp` | Nothing; a person starts it. It has this repository as a submodule |
| A **program** (ephys_analysis, epsych2, MABR, NEM, histology_analysis, counting_perineuronal_nets, ...) | Its own code, and one small *door* to `+labclient` | - |

```
CarasLabDB (PostgreSQL) <--- network, SQL ---> CarasLabDB-client <--- submodule --- programs, CarasLabDB-app
```

- The server repository names no client and no program, beyond data (a row of
  `lab.acquisition_system`). It has no client code and no test that needs one.
- The client names no program: not its classes, files or folders, in code or
  in comments. A program is a *tool* that registers itself by name (§4).
- A program holds no SQL, no connection code and no table or column name. It
  builds records with `labclient.Bundles` and reads through a backend.
- The server's and the client's agreement is the **schema version**
  (`lab.schema_version`, checked at connection) and the functions and views
  the client calls. Tests of the client against a database take `schema.sql`
  and `grants.sql` from a CarasLabDB checkout named by
  `CARASLABDB_SERVER_DIR` (default: a folder `CarasLabDB` beside this one).
  That is a test input only: nothing that ships reads it.

The server is not live (2026-12-15), so nothing here keeps compatibility with
earlier record formats, outbox folders, settings or interface versions. There
is no migration code.

## 2. Layout of this repository

```
useLabClient.m     the one function a program calls to put the client on the path
matlab/            the only folder that goes on the MATLAB path
  @CarasLabDB/  CarasLabDBJson.m  +labclient/
python/  r/caraslabdb/
  python/src/caraslabdb/roots.py  gui/    for Python programs with windows (§8)
docs/  examples/  tests/
tools/check_integration.py   checks a program's checkout (§6)
INTEGRATING.md     how to connect a program, for a person or a coding agent
```

## 3. One copy at a time on the MATLAB path

Each program pins its own copy of the client, and two programs can run in one
MATLAB. Two copies of a package on the path would be mixed file by file, so:

- A program never adds `external/CarasLabDB-client` with `genpath`, and leaves
  it out of any `genpath` of its own root. It adds only the folder itself
  (which holds `useLabClient.m` and no other MATLAB code) and calls
  `[ok, why] = useLabClient(N)`.
- `useLabClient` adds `matlab/` of its copy only when no `+labclient` is on
  the path yet. When one is, that copy is used if its interface version is N
  or later. Otherwise `ok` is false and `why` names both folders. It never
  puts a second copy on the path and never throws.
- `labclient.Api.Version` is a whole number that goes up by one in every pull
  request that changes what a program can call. It continues from 9, so that
  a package from before the split (9 or less) is refused: this contract
  began at version **10** (the list in `Api.m` says what each version added
  and which is the current one).
- The **code version** of each of the three repositories is something else:
  the last two digits of the year and one capital letter, **27A** first (the
  launch, January 2027), then 27B, ..., and 28A the first of 2028. Each
  repository states its own in a file `VERSION` at its root (here also
  `CarasLabDB.ClientVersion`, `caraslabdb.__version__` and the R field
  `client_version`), and the lab advances it; it is not raised with a change.
  Nothing is decided by it: a program asks for an interface version, and the
  database for a schema version.

## 4. Per computer and per program

In `labclient.DB.folder()` (`CARASLABDB_CLIENT_DIR` when it is set; else
`%LOCALAPPDATA%\caraslabdb\client` on Windows,
`~/Library/Application Support/caraslabdb/client` on macOS,
`$XDG_DATA_HOME/caraslabdb/client` on Linux, or `~/.local/share/caraslabdb/client`
when `XDG_DATA_HOME` is not set (an absolute path only); the temporary
folder only when none of those can be found. `labclient.DB.folderFor(platform,
env)` is that rule, pure, for any platform):

| What | Scope | Where |
|---|---|---|
| Server, login, storage roots, options | computer | MATLAB preference group `CarasLabDBClient` |
| Password | computer | MATLAB vault |
| Subject cache | computer | `subject_cache.json` |
| Local file cache | computer | `filecache/`, or the folder the settings name |
| **Outbox** | **program** | `tools/<tool>/outbox/<state>/` |
| **Hash jobs** | **program** | `tools/<tool>/hashing/` |

- The cache settings (`Cache` in `labclient.Settings`) are part of the
  computer's settings, with the rest of them.
- A tool's name matches `^[a-z][a-z0-9_]*$` (it is a folder name).
- Every record names its tool in a top-level member `tool`
  (`Bundles.event/files/edges(Tool=...)`, required). There is no untagged
  record and no `dataset.tool`.
- `Sync.registerTool(name, hooks)` makes a tool known to this MATLAB. Hooks
  (`readSession`, `copyOfSession`, `assignSubject`) are needed only by a tool
  whose records name a dataset folder; `hooks` may be left out otherwise.
- A MATLAB looks at, counts and sends only the outboxes of the tools
  registered in it. `Outbox.put` writes to the folder of the record's tool
  whether or not it is registered. A record made while sending (an `edges`
  record) has the tool of the record it came from.
- Two MATLABs running the same program share its outbox: the claim by rename,
  the heartbeat and `recoverStale` stay.
- The record format is `caraslabdb-bundle/2`. A record of a format the loaded
  client does not know is left where it is, counted as waiting, never
  changed, failed or deleted. A file that is no record of any format (cut
  short, damaged) is not sent either, and needs a person: it is counted and
  shown as unreadable.

## 5. Recording an event is one server function

`lab.fn_record_event` is the write path for an event with its detail row,
inputs and output files. `CarasLabDB.recordEvent` (MATLAB), `record_event`
(Python, R) and so `+labclient` check their arguments, call it, and return
its answer. They hold none of its rules about tables.

```sql
lab.fn_record_event(p_record jsonb, p_digest text, p_skip_missing boolean DEFAULT false) RETURNS jsonb
```

`p_record`:

```json
{
  "event_id": "uuid, minted by the caller",
  "event_type": "analysis | recording | behavior | husbandry",
  "occurred_at": "2026-11-14T09:30:00.000000-05:00",
  "recorded_at": "optional, same form",
  "subject_id": "optional", "session_id": "optional uuid",
  "recorded_by": "optional person_id uuid; default lab.fn_current_person()",
  "notes": "optional",
  "attributes": { },
  "work_key": "optional: the work this is a record of, as whatever did the work names it",
  "detail": { "<column of lab.<type>_event>": "value" },
  "inputs":  [ { "artifact_id": "uuid", "role": "optional" } ],
  "outputs": [ { "storage_root_id": 1, "relative_path": "...", "checksum": "...",
                 "artifact_id": "optional uuid", "checksum_algo": "optional", "size_bytes": 0,
                 "role": "optional", "format": "optional", "subject_id": "optional",
                 "session_id": "optional", "attributes": { }, "replaces": "optional uuid" } ]
}
```

A member that is absent or JSON `null` is "not given" (the column's default
applies). `p_digest` is 32 to 128 hexadecimal digits, stored in lower case as
`attributes.client_digest`. The answer:

```json
{ "event_id": "uuid", "outcome": "inserted | existing | same_work",
  "outputs": [ { "artifact_id": "uuid", "unchanged": false } ],
  "skipped_inputs": ["uuid"], "skipped_replaces": ["uuid"] }
```

A record without `work_key` is answered `inserted` or `existing` only, as
before there was such a member.

`outputs` is in the order given. The behavior is that of
`CarasLabDB.recordEvent` before the split, steps 1 to 6 of its help, with
these points fixed:

- Two senders of one id at once: the second waits for the first and gets
  `existing` (an advisory lock per event id), never a key violation.
- **One piece of work is one event.** Two programs can come to record the same
  work, one that did it and one that finds its files afterwards, each under an
  event id of its own. A record may therefore name its work: `work_key`, 1 to
  200 printable ASCII characters without a space, the same from every sender
  that records that work, compared byte for byte. A record that names its
  work and whose id the database does not have is looked up by that key,
  under an advisory lock per event type and key, among the events of its
  type. When one records that work already, this record is a second record of
  the same work: nothing is written, the outcome is `same_work` and
  `event_id` is that event's version in force. `outputs` gives for each file
  the active row that describes it (`unchanged` true), or `null` when none
  does (`unchanged` false: the first record did not name the file, and this
  one did not register it); `skipped_inputs` and `skipped_replaces` say, as
  for `existing`, what this record names that the event does not have, so the
  sender can add it to that event. What the two records say beyond the work's
  key is not compared and the first stands, with two exceptions that are
  `CLB14`, nothing written: the event was retracted (a work entered in error
  is not entered again behind the retraction), or this record names a session
  or a subject that is not the event's. Otherwise the key is kept in
  `attributes.work_key` (the database's to set, like `client_digest`: given
  among the attributes it is refused), and one event that is no correction
  holds it per event type, also against a plain `INSERT`.
- A time must state its offset; text without one is refused. A whole-number
  column refuses a fraction (never rounds). Numbers keep every digit.
- An unknown member, at any level outside `attributes` and the jsonb detail
  columns, is refused by name.
- Errors the function raises itself, with the reason as the message:
  `CLB01` the id is another record's (the clients' `idConflict`); `CLB02` the
  record is not valid (`invalidValue`), DETAIL a JSON array of
  `{"field": ..., "problem": ...}`; `CLB04` an output's file is registered
  only by withdrawn rows (`fileWithdrawn`); `CLB14` the work is recorded
  already, as an event this record cannot be a second record of
  (`workConflict`; its HINT, what a person does, is part of the message in Python and R, and in MATLAB when the driver passes it on). Everything else is the constraint's or trigger's own error.
  A driver may hide the SQLSTATE (an older RPostgres does), so the messages begin, word for
  word and no other error of the function does:
  `CLB01` "event <uuid> is in the database already as a different record",
  `CLB02` "the record cannot be stored: ",
  `CLB04` "outputs[N]: no active row describes the file ",
  `CLB14` "the work is recorded already as event <uuid>, and this record
  cannot join it: ". The server's tests hold them.
- `SECURITY INVOKER`, pinned `search_path`, all or nothing.

**A correction, a move and a copy are server functions too**, for the same
reason: what a correction takes over (input edges, files, tags, variables),
and what a file at a new place does, is one rule in one place.

```sql
lab.fn_supersede_event(p_event_id uuid, p_event jsonb, p_detail jsonb,
                       p_carry_columns boolean DEFAULT true, p_carry_inputs boolean DEFAULT true,
                       p_by uuid DEFAULT NULL) RETURNS jsonb
lab.fn_supersede_artifact(p_artifact_id uuid, p_columns jsonb,
                          p_carry_columns boolean DEFAULT true, p_by uuid DEFAULT NULL) RETURNS jsonb
lab.fn_record_artifact_move(p_record jsonb) RETURNS jsonb
lab.fn_record_artifact_copy(p_record jsonb) RETURNS jsonb
```

- `p_event`, `p_detail` and `p_columns` are `{column: value}`. With
  `p_carry_columns` they are the changes to the old row (a `null` sets NULL,
  every other column is copied inside the database: `supersede_event`,
  `supersede_artifact`); without, the whole new record (`supersedes=` of an
  `add` method). `p_by` is the client's current person.
- A move's record is `{artifact_id, storage_root_id, relative_path,
  occurred_at, observed_checksum, verified_at, note, recorded_by}`; a copy's
  has `source_artifact_id` and no `occurred_at`.
- The answers name the new rows and what was carried and left out
  (`retired_tags`, `not_carried`). A client turns those into its warnings and
  does nothing about them itself.
- A client checks what needs no database: that ids are uuids, a time names
  its zone, a whole-number column gets a whole number, `supersedes` is not
  overridden. Whether a name is a column is the function's to say.
- Their own errors, told apart like those above: `CLB02` as above; `CLB05`
  "no event with id " (`eventNotFound`); `CLB06` "no artifact with id " and
  "no active artifact with id " (`artifactNotFound`); `CLB07` "the file at "
  (`checksumMismatch`); `CLB08` "the file is recorded as gone: "
  (`fileRecordedGone`); `CLB09` "no detail row for event "
  (`detailNotFound`); `CLB10` "entry <uuid> has been withdrawn, so "
  (`entryWithdrawn`: a form entry that was retracted is not corrected).

The three clients call them: none writes these rows with statements of its
own.

The other writes of a client (a session, a subject, a storage root, a later
input edge, a later file, a disposition) are single statements or existing
functions and stay in the client. Every time a client is given for a moment
names its zone (`unzonedTime` otherwise), in all three.

**The mutable records are edited in place, and a caller can make the write
conditional.** Subjects, sessions, projects and their members and documents,
breeder pairs, litters, protocols and their approved numbers, scan
directories, tag namespaces and variable definitions are `UPDATE`d by the
clients (`row_history` records each change). `Expect=` / `expect=`, column to
the value the caller loaded, adds `AND <column> IS NOT DISTINCT FROM <value>`
to that one statement, so under `READ COMMITTED` the comparison is made
against the row as committed, also when the update had to wait for another.
Column names come from a fixed list per method (the columns of its table);
values are sent as written ones are. When no row is updated, one read by the
key tells a key that matches nothing (the method's "not found") from a row
that holds something else (`rowChanged`, naming each column that differs and
its value as `<column>::text`; nothing is written). For an approved number,
`approved_n` expected NULL means there is no row yet: the client then only
inserts (`ON CONFLICT DO NOTHING`); any other expectation only updates.

**Until cut-over the colony is entered in the lab's master log.** While
`lab.colony_entry` says `master_log`, the database refuses colony records (a new
subject, pairs, litters, protocols and their assignments, births, endpoints, a
few variables) from everyone but the copy of that log; sessions, recordings,
behavior, analyses, weights and files are not affected (the server's
`design_docs/master-log-sync.md`). The refusal is SQLSTATE `CLB11`, "colony
records are entered in the master log until cut-over: ", and can come from a
plain statement as well as from a function: each client names it
(`colonyInMasterLog`) in the one place its statements go through, and names no
other error there. Two reads: `getColonyEntry` / `get_colony_entry`
(`lab.colony_entry.entered_in`, `"database"` or `"master_log"`) and
`nextPupIds(n)` / `next_pup_ids(n)` (`lab.fn_next_pup_ids`: the subject ids the
next pups get; no client works one out).

## 6. Keeping the boundary

`python external/CarasLabDB-client/tools/check_integration.py .`, run in a
program's checkout, fails when the program names the server repository as a
submodule or looks for a checkout of it, holds a copy of the client, takes
the client from another path than `external/CarasLabDB-client`, calls
something of `+labclient` that its pinned copy does not have, or sends SQL to
schema `lab`.

## 7. The local file cache

`labclient.FileCache` keeps copies of registered files on this computer, for
programs that read files from a slow storage root. The layout is format
`caraslabdb-filecache/1`. It is a contract: the Python and R clients will
share it, so a change to it is a new format number.

```
<cache>/format.json                         {"format":"caraslabdb-filecache/1"}
<cache>/files/<root name>/<relative_path>   the version in force of a path (mirrors the storage root)
<cache>/versions/<first 16 hex of checksum>/<root name>/<relative_path>   another version of the same path
<cache>/index/<key(1:2)>/<key>.json         one entry per cached file
<cache>/byid/<id(1:2)>/<artifact_id>        text file holding the key (lookup by artifact id, offline)
<cache>/locks/<key>/owner.json              fetch claim: the directory is the lock (atomic mkdir)
<cache>/tmp/<token>.partial                 a copy in progress (same volume, so the rename is atomic)
<cache>/roots.json                          storage root id -> name, as the database last said
```

`key` is the SHA-256 (lower-case hex) of the text `<root>|<relative_path>|<algo>|<checksum>`:
`relative_path` with forward slashes, `checksum` in lower case.

An entry (`index/`) is one JSON object with the members `key`, `root`,
`root_id`, `relative_path`, `checksum`, `algo`, `size`, `role`, `subject_id`,
`session_id`, `artifact_ids` (array of text), `local` (path relative to the
cache, forward slashes), `local_bytes`, `local_mtime` (the local copy's
modification time in milliseconds since 1970-01-01 UTC; a copy whose time
differs by 2 seconds or more fails the size and time check), `fetched_at`, `verified_at`, `last_used_at`, `checked_at` (UTC
text `yyyy-MM-dd'T'HH:mm:ss'Z'`, `""` when never), `pinned`, `stale`,
`stale_why` and `source` (`nas` or `local copy`). It is written atomically.

Rules:

- It is optional and off by default. It only reads: the files on the storage
  root and the database are never written.
- Bytes enter only by a fetch, which hashes the copy against the row's
  checksum. A mismatch keeps nothing and writes nothing to the database.
- Whether a copy is still the file is the Recheck setting: none, size, size
  and modification time, or hash (again after `RecheckEveryDays`).
- An entry is stale when no present row describes its file any more. It is
  served only to a request that names an artifact id of the entry.
- It works with the database and the storage root out of reach: the entries,
  `byid/` and `roots.json` are enough to find a copy.
- A path of this computer is never recorded, in the database or in a record.
- The cache folder is not inside a storage root. It should not be a folder a
  cloud client syncs or backs up (OneDrive, Google Drive, Dropbox, ...; on
  macOS anything under `~/Library/CloudStorage` or `~/Library/Mobile
  Documents`); the client warns when it looks like one
  (`FileCache.folderProblem`).
- Whether two paths are the same ignores letter case on Windows and macOS
  (their usual volumes do not tell `A.dat` from `a.dat`) and does not on
  Linux; `labclient.caseBlind` is the one place that says which. A macOS
  volume formatted case-sensitive is still taken as ignoring case. The
  entry's `key` is built from the root and the path as the database has
  them, never from a local spelling. Entries are made only by a fetch of a
  registered row, so a file the system leaves in the cache folder (macOS
  Finder's `.DS_Store`) is never one.
- On Windows a destination path over 259 characters is refused, with the
  reason: choose a shorter cache folder.


## 8. The browser of Python programs

`caraslabdb.gui` is a table of rows of the database in a window, for a Python
program to show, and `caraslabdb.roots` says where the storage roots are on
this computer for such a program. They are part of the Python package and of
no other client; `docs/python-r-clients.md` §10 is their guide.

- **A program describes, the package shows.** A `BrowserSpec` names the rows
  (a function of the client), the columns and the actions. The package names
  no program and has no option for one. One module of the program builds the
  spec (its *door*, as for MATLAB programs); nothing else in the program
  names the client.
- **It reads through the client's methods and holds no SQL.** The one thing it
  writes is tags, through the client's `add_tag`, `remove_tag` and `set_tag`,
  so through `lab.fn_tag`: the database's rules decide, and none is repeated.
- **The window's thread never waits for the database.** Rows, the connection
  and lazy cells are worked out in worker threads. The program works without
  the database (the window says that it cannot be reached) and without the
  extra installed (`import caraslabdb` imports no Qt).
- **Written against `qtpy`**, so a program keeps the Qt binding it has. No
  binding is a dependency of the package.
- **Three files of the computer**, all in the client folder of §4 under
  `python/`, each written whole or not at all, none holding a row of the
  database: `roots.json` (`caraslabdb-python-roots/1`: root name and folder),
  `gui/<app>.json` (`caraslabdb-python-browser/1`: a browser's layout) and
  `help.json` (`caraslabdb-python-help/1`). A change to one of them is a new
  format number. The MATLAB package keeps its own mapping of roots in its
  preferences; the two are set separately.
- **The marker of a storage root** (`.caraslabdb-root.json`, the root's name)
  is honored as the MATLAB package and the server's tools honor it: a folder
  that is another root is never used as this one.
