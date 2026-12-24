# CLAUDE.md

Guidance for a coding agent that changes **this repository**, the lab database
client. An agent that connects some other program to the database follows
[INTEGRATING.md](INTEGRATING.md) instead and changes nothing here.

## What this repository is

The client side of the Caras Lab database: the MATLAB class `CarasLabDB` and
the offline-first package `+labclient` (`matlab/`), and the Python and R
packages `caraslabdb` (`python/`, `r/caraslabdb/`). Programs hold it as a
submodule at `external/CarasLabDB-client`. Read `docs/architecture.md` first:
it is the contract between this repository, the server
(https://github.com/dstolz/CarasLabDB), the desktop app
(https://github.com/dstolz/CarasLabDB-app) and the programs.

Rules for every change:

- **The server is another repository.** Never add it as a submodule, copy its
  files or read it from anything that ships. Tests alone take `schema.sql` and
  `grants.sql` from a checkout of it (`CARASLABDB_SERVER_DIR`, default a
  `CarasLabDB` folder beside this one). The data model, the rules the database
  enforces and the meaning of tags, variables and forms are documented there
  (`design_docs/`); this repository follows them and redefines none.
- **Windows, macOS and Linux are all supported.** A change works on the
  three; code that depends on the platform has a branch for each (`ispc`,
  `ismac`, else), never only `ispc`/else by habit. Whether paths ignore case
  is asked of `labclient.caseBlind` only (Windows and macOS yes, Linux no;
  a case-sensitive macOS volume is taken as ignoring case too).
  Per-user folders follow each platform's convention
  (`labclient.DB.folderFor(platform, env)`, pure, is the rule behind
  `DB.folder`; `FileCache.folderProblem` warns of a cache folder under
  `~/Library/CloudStorage` or `~/Library/Mobile Documents`). The windows take
  Ctrl and Cmd alike and show "Cmd" for "Ctrl" on macOS (`keyText` in
  `+labclient/private`); no shortcut is one macOS takes first (Cmd+H, Cmd+M,
  Cmd+Q). CI runs the MATLAB
  tests on Linux, and those that need no database on macOS and Windows too,
  and a pull request says what was not run on a platform.
- **No program is named or served specially**: no option, branch, method or
  comment for one. A need of one program is met by something any could use.
- **A change programs can see** raises `labclient.Api.Version` and keeps
  `INTEGRATING.md` right. Programs take it when they move their submodule.
- **The code version** is something else: the last two digits of the year and
  one capital letter, **27A** first (the launch, January 2027), then 27B,
  ..., and 28A the first of 2028; the server and the app use the same scheme,
  each with a version of its own. `VERSION` at the root states it, and
  `CarasLabDB.ClientVersion`, Python's `CLIENT_VERSION` (`__version__`) and
  R's `client_version` repeat it; `python tools/code_version.py` (CI) fails
  when a place says something else and `--set 27B` writes them all. The
  packages' metadata cannot hold the letter (Python reads `27A` as a
  pre-release of 27, R wants numbers), so `pyproject.toml` and `DESCRIPTION`
  have the letter's place in the alphabet: 27A is `27.1`. **It is advanced
  only when the repository's owner says so**, never as part of another
  change and never by an agent on its own; nothing is decided by it (a
  program asks for an interface version, the database for a schema version).
- **Programs are kept alike** by `INTEGRATING.md`, "One shape for every
  program": the names in a program's door, where the lamp and the menu entry
  are, the words a person reads, what a record says. Something every program
  should do the same way is written there, in words any program can follow.
- **A change that needs the server changed too** is two pull requests, the
  server's first.
- The server is not live yet (2026-12-15): no code for older formats,
  settings or versions.

## The MATLAB interface (`@CarasLabDB`)

`CarasLabDB.m` is the class definition; large methods are split into their own
files under `@CarasLabDB/` and declared in the `methods` signature block near
the top of `CarasLabDB.m` (the standard MATLAB class-folder pattern — do not
inline a large method back into `CarasLabDB.m`, and do not add a new large
method without also adding its signature to that block).

Key behaviors baked into the class:

- Connects via the **native `postgresql()`** Database Toolbox interface (no
  ODBC/JDBC config).
- Resolves a **"current person"** at construction (`PersonId`/`PersonEmail`/
  `PersonName`, or else the person mapped to the login by
  `lab.fn_current_person()`) and auto-populates `created_by`/`recorded_by` on
  inserts unless overridden per call.
- `UseActiveViews` (default `true`) controls whether `get*` methods read
  `*_active` views or full history; overridable per call with `ActiveOnly=`.
- `getEventsWithDetail(eventType, ...)` (inline) reads the events of one type,
  each joined to its detail row, in one statement: the rows, order, `Limit=`
  and tag filters of `getEvents` (`event_active`, or `event_version` with
  `ActiveOnly=false`), the columns of `getEventDetail`, the detail table from
  the fixed list of nine (`pDetailTable`), never a caller's text.
- All SQL is built by hand and values are escaped via the static
  `sqlLiteral` helper (quote-doubling, typed casts for `timestamptz`/`jsonb`,
  a struct / `containers.Map` / `dictionary` through the static `pJson` (own
  file), the class's one JSON encoder: every number with its digits, NaN and
  Inf `invalidJson`, a datetime without a zone `unzonedTime`, never
  `jsonencode`, which rounds to 15 digits;
  non-integer numbers as the shortest decimal that round-trips the double --
  a `single` as the shortest that round-trips that single, `71.9` and not
  `71.9000015258789`; Python does the same for a numpy `float32` /
  `float16` (`_of_its_class`), also inside JSON -- timestamps to
  microseconds). A value reaches it in the caller's class: a real-number
  argument is declared `(1,1) {mustBeNumeric, mustBeReal}`, never `double`,
  and no `double(...)` stands on the way.
  **Table/column identifiers are always supplied internally, never from
  end-user input** — preserve that invariant in any new method.
- `pSet`/`pIsProvided` implement "omit unset Name=Value args from the INSERT
  so the DB default/NULL applies" — MATLAB's `missing` string / `NaN` / `NaT`
  / `[]` all mean "not provided."
- Event inserts go through `pInsertEvent`, which writes the base `event` row
  and its detail row in one transaction (via `pTransact`), matching the
  schema's paired base+detail design.
- At connection the class sets the session time zone to the workstation's
  zone (unzoned datetimes read back are then local) and reads the schema
  version; a mismatch is an error unless `AllowSchemaMismatch=true`. It warns
  when no current person resolves.
- Tags: `addTag`/`removeTag`/`setTag`/`registerTag`/`addTagNamespace`/
  `getEntityTags`/`findByTags` (own files) and `getTagNamespaces`/`getTags`/
  `updateTagNamespace`/`retireTag` (inline) write through `lab.fn_tag` or the
  vocabulary tables; `Tags=`/`AnyTags=`/`NotTags=` on the `get*` methods keep
  the rows whose id is in `lab.fn_find_by_tags(..., false)` (`pTagWhere`; the
  relation read decides which rows are active). Static `normalizeTag`/`parseTag`/
  `displayTag` mirror `fn_canonical_tag` locally (keep them in step with it:
  in all three clients and in `labclient.Tags` only `A`-`Z` are folded,
  never with `lower()`, and a tag with a character outside ASCII is
  `invalidTag`, never rewritten -- `QC:FAİL` is not `qc:fail`);
  the kind-to-(table, pk) map `pTagEntity` is fixed, like the other
  identifiers.
- `pTransact(fn)` runs a multi-statement write as one transaction (manual
  `AutoCommit` toggle + commit/rollback); use it for any new method that writes more than
  one statement. `pInsertEvent`, `supersedeArtifact`, `addArtifact(Supersedes=)`
  and multi-tag `addTag`/`removeTag` go through it. It marks the transaction
  (`SET LOCAL caraslabdb.txn`) and reads the mark back before `COMMIT`: when a
  statement fails, the Database Toolbox rolls back by itself, starts another
  transaction and, for a `fetch`, runs the statement again, so without the
  check a transaction could commit its second half without its first
  (`CarasLabDB:transactionInterrupted`). Never catch a database error inside
  a `pTransact` body and continue.
- Three ways to send SQL, and which to use (see
  `docs/matlab-database-toolbox-notes.md`): `pSelect` for a read (it
  drops a trailing semicolon, which would make the driver's `SELECT * FROM
  (...) as temp LIMIT 0` probe a syntax error in the server log); `pWrite`
  for a statement that writes and returns rows (`INSERT`/`UPDATE ...
  RETURNING`, `SELECT lab.fn_...()`), which always runs inside `pTransact`;
  `pExec` for a statement that returns nothing.
  `VariableTests/fetchedWritesAreInTransactionsAndReadsAreBare` checks it.
- `supersedeEvent` / `supersedeArtifact` (own files), `Supersedes=` on an
  `add*Event` method (through `pInsertEvent`) and on `addArtifact` are the
  correction workflow: check the arguments, then one call of
  **`lab.fn_supersede_event`** / **`fn_supersede_artifact`**
  (`docs/architecture.md` §5; `pSupersedeEvent` / `pSupersedeArtifact`), with
  the overrides (every other column is copied inside the database) or, from an
  `add` method, the whole new record. What a correction takes over (input
  edges unless `CarryInputs=false`, files, tags, variables), and in which
  order, is the function's and is not repeated here. Checked before anything is
  sent: the ids, `supersedes` among the overrides, and each value against its
  column's kind (`pColumnValue`); whether a name is a column is the database's
  to say. Values travel as JSON, each written as `sqlLiteral` would write it
  (`pColumnsLiteral`: every digit; missing, NaN, NaT and `[]` are `null`, which
  in an override sets NULL). A retired tag left out is a
  `CarasLabDB:retiredTagsNotCarried` warning, from the answer.
- `pCallWrite(call, after)` makes such a call: one statement in a
  `pTransact`, its jsonb answer decoded, the warnings (`after`) before the
  commit, and the functions' own errors under this class's identifiers by
  `pRecordError`, the one map (SQLSTATE `CLB05` `eventNotFound`, `CLB06`
  `artifactNotFound`, `CLB07` `checksumMismatch`, `CLB08` `fileRecordedGone`,
  `CLB09` `detailNotFound`, `CLB10` `entryWithdrawn`, `CLB11`
  `colonyInMasterLog`, `CLB14` `workConflict`, and those of `recordEvent`).
- **`CLB11` is named for every statement, and nothing else is.** Until cut-over
  (`lab.colony_entry`) any colony write is refused, a plain INSERT too, so
  `pSelect`, `pWrite` and `pExec` hand every error to `pRethrow`, the one
  place that names it (Python `_base._send`, R `private$named`): by its
  SQLSTATE or by how the server's message begins, never by words further on.
  Every other error passes as it was raised. Only `runReadOnlyQuery`, which
  cannot write, sends its statement past these. `getColonyEntry()` reads the switch and `nextPupIds(n)`
  `lab.fn_next_pup_ids`; no client works an id out.
- **A datetime for a moment carries its zone** in every typed argument
  (`pZoned`: `OccurredAt`, `RecordedAt`, `StartedAt`, `EndedAt`, `FinishedAt`,
  `VerifiedAt`; `CarasLabDB:unzonedTime` before anything is sent, NaT is "not
  given"), as in Python; a new such argument goes through it. Dates (`BornOn`,
  ...) need none, and what is read back is still unzoned local time.
- Variables: `setVariable(kind, id, name, value, Units=, Label=,
  Description=, Note=)`, `getVariables(kind, id, History=)` and
  `defineVariable` (own files); `unsetVariable`, `getVariableValues(name,
  Kind=)`, `getVariableDefinitions`, `updateVariableDefinition`,
  `retireVariable` (inline). Writes go through `lab.fn_set_variable` /
  `fn_unset_variable` / `fn_define_variable`; static `normalizeVariableName`
  mirrors `fn_canonical_variable` (in all three clients: `A`-`Z` to lower
  case and ASCII white space folded, nothing outside ASCII, which is
  refused; the name sent is the canonical one).
- Projects: `addProject(Name=, Description=, ProtocolIds=, StartedOn=,
  IsActive=, Notes=)` and `updateProject(id, ..., Clear=)` (own file) write
  `lab.project` (`protocol_ids` is free text: the approvals the work is done
  under, several separated by commas); who works on it is
  `addProjectMember` / `updateProjectMember` (the role) /
  `removeProjectMember`, and its documents and logs `addProjectArtifact` /
  `updateProjectArtifact(id, ..., Clear=)` (own file) /
  `removeProjectArtifact`. All are in-place edits of the mutable layer, like
  `updateSubject`; a statement that returns rows (`UPDATE` / `DELETE ...
  RETURNING`) goes through `pWrite`, and a key that matches nothing is an
  error (`CarasLabDB:projectNotFound`, `projectMemberNotFound`,
  `projectArtifactNotFound`).
- **`Expect=` on every in-place edit** (`updateSubject`, `updateSession`,
  `updateProject`, `updateProjectMember`, `updateProjectArtifact`,
  `updateBreederPair`, `updateLitter`, `updateProtocol`,
  `setProtocolSpeciesLimit`, `updateScanDirectory`, `updateTagNamespace`,
  `updateVariableDefinition`; a new update method takes it too): column =
  the value the caller loaded. The database compares, in the writing
  statement (`column IS NOT DISTINCT FROM value`), never a read before it.
  The names come from the method's own fixed list, column to kind, which
  holds every column of its table; each value is sent as that column is
  written (`pExpect`; Python `_values.expected`; R `expected_columns`). No
  row updated and the key matches one: `rowChanged`, one read naming each
  differing column's `::text` (`pRowChanged`, `_row_changed`, `row_changed`).
  Without it the statement is as before. For an approved number, `approved_n`
  expected NULL (and nothing expected that is not) only inserts, `ON CONFLICT
  DO NOTHING`; any other expectation only updates.
- **A path-prefix search is `starts_with` and a range** (`pPrefixWhere`;
  Python `_starting_with`; R `starting_with`): `~>=~ prefix` and `~<~ (prefix
  || chr(127))`, which a `text_pattern_ops` index uses on PostgreSQL 14 too
  and which is exact because stored paths are printable ASCII.
- Retraction and housekeeping: `retractEvent(id, reason)` /
  `retractArtifact(id, reason)` (through `lab.fn_retract`), `checkIntegrity()`
  (`lab.fn_check_integrity()`), `addHusbandryBatch(T, OccurredAt=)` (one
  weigh-in sheet in one transaction; with `EventIds=`, one uuid per row, each
  event goes through `lab.fn_record_event` under its id and the SHA-256 of
  its record, so the same sheet sent again is stored once and another sheet
  under those ids, also one with a row more or less, is `idConflict`), `addArtifactFromFile(path,
  ProducedByEventId=, StorageRootId=, RootPath=)` (computes size and SHA-256).
- Work recorded while the server may be unreachable: ids minted by the caller
  (`EventId=` on every `add*Event`, `ArtifactId=` on
  `addArtifact`/`addArtifactFromFile`, `SessionId=` on `addSession`;
  `pCheckUuid`), and `recordEvent(type, EventId=, Digest=, ...)` (own file),
  which checks its arguments and calls **`lab.fn_record_event`**
  (`docs/architecture.md` §5), in one statement. What the write does
  (idempotence by id and digest, reused and withdrawn files, skipped inputs,
  dispositions, one event per piece of work) is the function's and is not
  repeated here. SQLSTATE `CLB01`, `CLB02`, `CLB04` and `CLB14` are raised as
  `CarasLabDB:idConflict`, `invalidValue`, `fileWithdrawn` and
  `workConflict`, with the database's reason; any other error as it is.
  `WorkKey=` (`work_key=`) names the work itself, for work another program
  may record too: its shape is checked before anything is sent (1 to 200
  printable ASCII characters without a space, by character code, never
  folded), a missing string / `None` / `NULL` is "not given", and the answer
  may then be `same_work` (`EventId` the event that records the work, its
  version in force; an `OutputIds` element `""` / `None` / `NA` for a file no
  active row describes). No client decides whether two records are one work.
  Checked before anything is sent: Detail and Outputs field names against
  fixed lists (`CarasLabDB.recordEventColumns(type)`, static, the one list),
  values against the column's kind (`pColumnValue`, the other clients'
  `column_value`: `_at` a zoned datetime, never text; the whole-number columns
  a whole number). Every datetime must be zoned (`CarasLabDB:unzonedTime`); a
  NaN or Inf in a struct sent to jsonb is `CarasLabDB:invalidJson`, never
  null; a value of several elements is `CarasLabDB:scalarExpected`, never left
  out. A whole number of an integer class (`int64`, `uint64`, ...) is written
  from its own class, never through a double (`sqlLiteral`: `string(v)`, not
  `sprintf("%d")`, which prints a large `uint64` in exponent form).
  **A path is looked up as the database writes it**:
  `lab.fn_normalized_path` (backslashes to `/`, white space at the ends, `//`,
  `.` segments and a trailing `/` removed) is the one definition, applied by
  the `trg_*_normalize_path` triggers; every client lookup by a given path
  (`recordEvent` outputs, `recordArtifactMove`, `recordArtifactCopy`, `RelativePath=` of
  `getArtifacts` / `getSessions`, in all three clients) compares with
  `lab.fn_normalized_path(<given>)` in SQL, never with the text as given.
  `CarasLabDB.jsonText(text)` (a `CarasLabDBJson` value, in
  `matlab/`) sends JSON text to a jsonb column as written, never through
  `jsonencode`. The constructor takes `ConnectTimeout=` (sets
  `PGCONNECT_TIMEOUT` for the `postgresql()` call only), `StatementTimeout=`
  and `LockTimeout=` (session settings). `getArtifacts` takes
  `StorageRootId=`, `RelativePath=`, `PathPrefix=`, `PresentOnly=`;
  `getSessions` `RelativePath=`. `addArtifactDisposition` /
  `getArtifactDispositions(LatestPerFile=)` (inline) write and read the
  disposition log; `recordEvent` records an output's `replaces` row as
  `replaced` and a reused file that was gone as `restored`.
  `recordArtifactMove(id, StorageRootId=, RelativePath=, OccurredAt=,
  ObservedChecksum=, VerifiedAt=, Note=)` records a file found at another path
  with the same bytes, and `recordArtifactCopy(sourceId, StorageRootId=,
  RelativePath=, ObservedChecksum=, VerifiedAt=, Note=)` a copy kept alongside
  its source (own files; `pRecordPlace` is both): they check their arguments
  (every time zoned, `CarasLabDB:unzonedTime`), make one call of
  **`lab.fn_record_artifact_move`** / **`fn_record_artifact_copy`**, which
  writes all of it, and return the answer; what the function did not carry is
  in `NotCarried` and a `CarasLabDB:notCarried` warning.
  `markArtifactCopy(id, SourceArtifactId=, Note=, RecordedBy=)` (inline, one
  INSERT; the database's `trg_artifact_copy_policy` refuses what is not a
  copy) records that two registered files are a copy and its source.
  `getArtifactCopies(ArtifactId=, SourceArtifactId=)` reads the
  records. `addArtifactVerification` records a check through
  `lab.fn_record_verification` (one statement): a result the file's latest
  result already is, is counted as a repeat of that result's row, whose id
  is returned, never appended. `getArtifactVerifications` reads
  `lab.artifact_verification_history` (each result with `n_checks` and its
  latest check); `ByFile=true` lists the checks of the file across every
  row describing it.
- Colony and protocols: `addLitterPups(litterId, pups, ProjectId=,
  SpeciesCode=)` (own file) registers a litter's pups through
  `lab.fn_add_litter_pups`, which decides their date of birth, parents and
  species from the records (none of that is in a client), and
  `addLitter(Pups=)` does it with the litter in one statement (in MATLAB: a
  failed `fetch` is sent again after a rollback, and a second statement would
  then report "there is no litter" in place of the database's reason; Python
  and R use one transaction).
  `getBreederPairs`, `getLitters`,
  `getProtocols` (with `is_expired`), `addBreederPair`, `addLitter`,
  `addProtocol` and `setProtocolSpeciesLimit(protocolCode, speciesCode,
  approvedN, Note=, Clear=)` (an `INSERT ... ON CONFLICT DO UPDATE` of the
  number; none is ever deleted) inline, `updateBreederPair` /
  `updateLitter` / `updateProtocol(key, ..., Clear=)` (own files; in-place
  edits of the mutable layer like `updateProject`, a key that matches
  nothing `CarasLabDB:breederPairNotFound` / `litterNotFound` /
  `protocolNotFound`), `assignProtocol(subjectId,
  protocolCode, AssignedOn=, Note=, Attributes=, AssignedBy=)`,
  `withdrawProtocolAssignment(id, reason)`, `getProtocolAssignments(SubjectId=,
  ProtocolCode=, CurrentOnly=true)`, `getProtocolUsage`, `getColonyEntry()`,
  `nextPupIds(n)`.
- NAS directory searches: `getScanLayouts`, `getScanDirectories` (reads
  `lab.scan_directory_status`, so the schedule is the database's),
  `getScanRuns`, `getScanFiles(Status=, StorageRootId=, PathPrefix=,
  ScanRunId=, LatestPerFile=)` (`mtime_ns` comes back as text), and
  `addScanDirectory` / `updateScanDirectory(id, ..., Clear=)` (own files;
  `Clear=` sets `"window"`, `"rig"`, `"pair_with"` or `"notes"` to NULL, the
  others cannot be) write `lab.scan_directory`, which `lab_rw` may not:
  `canEditScanDirectories()` asks INSERT and UPDATE separately (for
  `current_user`) and the database's refusal reaches the caller with its own
  message. Intervals and the minimum age travel as whole minutes and window
  times as `HH:mm` text; the class checks the window and the mode before any
  SQL, and never the overlap, the time zone or the freeze, which are the
  database's. `PathPrefix=` is `starts_with`, never `LIKE` (with the range
  above).

## The shared client (`+labclient`)

`matlab/+labclient/` is the one client MATLAB programs record through when
the database may be off or out of reach. The invariant: **nothing waits for the database and nothing fails because of
it** — `DB.connect` returns `[]` (never an error), every record is written to
the outbox first, and the sender sends once (the database keeps id + digest).
Rules a change must keep:

- **One setup per computer, one outbox per program**
  (`docs/architecture.md` §4). Settings are one struct in the MATLAB
  preference group `CarasLabDBClient` (`labclient.Prefs`; tests use
  `Prefs.useTemporary`, env `CARASLABDB_CLIENT_PREFS_FILE`), the password is in
  the MATLAB vault, the client folder is `%LOCALAPPDATA%\caraslabdb\client` on Windows,
  `~/Library/Application Support/caraslabdb/client` on macOS and
  `$XDG_DATA_HOME/caraslabdb/client` (else `~/.local/share/caraslabdb/client`)
  on Linux, the temporary folder only when none can be found (env
  `CARASLABDB_CLIENT_DIR`; `DB.useTemporary` in tests), and a program's
  records are under `tools/<tool>/` in it. Read prefs with `ispref` before
  `getpref`.
- **No program is named**, nor its classes or files, in code or in comments.
  A program registers as a *tool*: `Sync.registerTool(name, hooks)`, the hooks
  (`readSession`, `copyOfSession`, `assignSubject`) only for records about a
  dataset *folder*. Every record carries its `tool`; there is no untagged
  record. A MATLAB looks at, counts and sends only the outboxes of the tools
  registered in it. Private JSON helpers live in `+labclient/private`.
- **A write is whole or it raises.** `writeJsonFile` counts the bytes, checks
  `fclose` and the file's size before the rename (`fwrite` and `fclose` raise
  nothing on a full disk), so what was there stays; `Durable=true` (bundles
  and notes) also syncs it. `Outbox.put` then raises and never says "added",
  and a take is undone by renames alone (`untake`), the note with it; a move
  whose note cannot be written is taken back. The tests stand in for the
  reads and writes with `DB.useFiles` (hidden; tests only).
- **A damaged file needs a person.** A file among the unsent records that is
  no record of any `caraslabdb-bundle/` version is counted in
  `Outbox.counts().unreadable` ("need you" on the lamp), listed by
  `Outbox.unreadable` and shown in the Database window; `Outbox.list` has
  records only. A record of another version is left untouched, as waiting.
- **Records sent are never read again.** `done` keeps every record ever
  sent: a tick and the Database window's refresh read the `Outbox.Unsent`
  states only and count directory entries for the rest; what a record names
  in `after` is looked up by its id (`stateOf`).
- **Records that wait hold up none that are new.** `Sync.nextIds` gives the
  records not tried yet first (oldest first), then the "waiting" ones whose
  turn has come (another record sent since, or `EdgesRetry`), the one tried
  longest ago first; a tick that finds one still waiting tries the next,
  `WaitingPerTick` at most. A note keeps `waiting_since`, and an edges record
  that has waited `WaitLimit` (14) days is held with its reason.
- **The timer opens no window.** `SubjectAssignDialog` is opened from the
  Database window only, with nothing chosen in it: Enter neither creates nor
  assigns a subject until a person has chosen. While `Backend.colonyEntry()`
  is `master_log` it does not offer to create one and says where new animals
  are entered.
- **A record whose transaction fails for now steps aside.** `Sync.stepsAside`
  (a deadlock, a serialization failure, a statement cancelled -- SQLSTATE
  40P01 / 40001 / 57014, and 55P03 for a lock timeout) puts it
  back to pending as `waiting: will try again: …`, tried again once another
  record was sent or after `EdgesRetry`, so it holds up none behind it, and
  the connection is kept. A server out of reach (`:Unreachable`), a broken
  connection, `CarasLabDB:transactionInterrupted` (a program's tests of a
  commit whose answer was lost rely on it) or the database starting up
  (57P03) keeps the record's place,
  `DB.lost`, and nothing else is sent. An edges record waits only while an
  end of its edge is not in the database (`Sync.bothEndsThere`); any other
  refusal fails it with the database's reason. Its edges go to the event's
  version in force (`Sync.currentEvent`; a retracted event holds it), and an
  input whose id the database does not have is looked for by its place and
  SHA-256 (`Sync.artifactAt`). **Which of these a failure
  is, is decided by what kind of error it is, before any word of its
  message** (`Sync.kindOf`: the identifier, then the SQLSTATE, then a
  `CarasLabDB:` / `labclient:Refused` identifier, then the server's
  severity -- `ERROR:` answered a statement, `FATAL:` ended the session);
  the words "connection", "timeout", "timed out" decide only for an error
  that is none of those, so a refused statement whose message or DETAIL
  echoes one from a value (notes "lost connection to headstage") fails and
  is never tried again for ever.
- **Two MATLABs of one program share its outbox.** The claim is
  an atomic rename (`Outbox.take`/`claim`); a claim keeps a heartbeat
  (`Sync.beat` during long sends) and `recoverStale` gives back one whose
  MATLAB stopped; the old owner then neither finishes nor beats it
  (`Outbox.owns`: a claim is owned only while its heartbeat file names it).
  `recoverStale` ages a claim with no heartbeat from when it first saw it
  (never by the bundle file's time, which a rename keeps), deletes a stale
  heartbeat before it moves the bundle back (so a new owner's is never
  deleted) and keeps the note's flags. Double sends are harmless by id +
  digest. Two records of one new dataset sent at once both find no session
  of its folder and both make one: the one the database refuses as a
  duplicate reads the folder's session again and uses it
  (`Sync.resolveSession`), judged as one found at the first look; an error
  with no session of the folder behind it is passed on as it is.
- **`Outbox.put`** returns `added|unchanged|replaced`; a record not sent yet
  (pending, held, failed) is replaced through a take (never half old, half
  new; hash jobs dropped), and `labclient:Outbox:Claimed|Sent|Discarded`
  are raised for the rest. `Outbox.update` ignores a capture that was replaced.
- **A record the database would refuse is kept, held, never dropped and never
  thrown back.** `Bundles.problems(b)` is the one judgment (no time, a
  `Detail` field that is not a column of the event's type, a bad analysis
  `status` -- any value given, a number too, as `CarasLabDB.recordEvent`
  judges it -- a husbandry event with no measure, a dataset's
  `recording_start` that is not time text, an output placed under a root
  whose path breaks `Roots.pathProblem`: a character outside printable
  ASCII, one of `< > : " | ? *`, or a file or folder name that ends in a
  period or a space, judged on the path as `lab.fn_normalized_path` writes
  it, as the server's five path CHECKs judge it); `Outbox.put` writes such a
  record in `held` with the sentences as the reason and the flag
  `Outbox.NotSendable`, and returns them as its second output. A path the
  record cannot be judged on when it is made (an output not placed under a
  root yet, a files record's outputs, a dataset's folder) is judged by the
  sender with the same `Roots.pathProblem` and the record held, before
  anything of it is sent. A program's
  capture must not fail and its record must not be lost, so `Bundles.event`
  stays permissive and `problems` never throws. Two rules: `problems` judges
  exactly what the send path judges (a husbandry field that
  `Bundles.notMeasured` is not sent, so its name is not looked at) and never
  faults what the database would take; and `Bundles.detailColumns` is a copy
  of `CarasLabDB.recordEventColumns` (the package has no database at hand
  when a record is made), held equal by
  `LabClientTests/theDetailColumnsAreTheOnesRecordEventTakes`. `FakeBackend`
  refuses the same things as `recordEvent`, so a program's tests against the
  fake see them.
- **The interface has a version**: `labclient.Api.Version`, a whole number,
  with `[ok, why] = labclient.Api.atLeast(n)`. Raise it by one, and add a line
  to the list in `Api.m`, in any change that adds something a program can call
  or changes what a call means (one raise per pull request is enough).
  `useLabClient(n)` is how a program asks; it never puts a second copy on the
  path and never throws.
- **Records of no dataset** (`Bundles.event(..., SubjectId=)`): sent for that
  subject, no session (so never a recording, which the database refuses
  without a session, and `FakeBackend` as it does); an unknown subject holds the record
  (`NeedsSubject`), and `Sync.subjectHolds`/`release` and the subject dialog
  re-target it (rewrite `record.subject_id`, re-seal). The format is
  `caraslabdb-bundle/2`, held byte for byte by a golden bundle in
  `tests/matlab/testdata/`; a record of a format this client does not know is
  left untouched. A JSON
  detail column (`Bundles.JsonDetail`: `parameters`, `environment`,
  `hardware_config`) travels as `<name>_json` text, sent with
  `CarasLabDB.jsonText`; one given as a value is encoded once, by
  `Bundles.event` (a bundle is decoded and encoded again before it is sent).
  **A number in a record keeps every digit**: the JSON of a bundle is
  written by `jsonExact` (`+labclient/private`), which is `jsonencode`'s text
  byte for byte except that a double 15 significant digits do not write
  exactly (`2/3`, `0.1 + 0.2`) gets the shortest decimal that reads back as
  it -- by a marker put in before `jsonencode` and replaced after, never by
  an encoder of its own (`jsonencode` writes `5000000000` as `5.0E+9`, and
  the golden bundle holds that). A record with no such number has the text
  and the digest it always had; never change that.
- **Work two programs record is one event** (`docs/architecture.md` §5,
  `INTEGRATING.md` "What a record says"). `Bundles.event(WorkKey=)` writes
  `record.event.work_key` only when a key is given, so a record without one
  has the text and the digest it always had (the golden bundle holds that);
  `Bundles.isWorkKey` is the shape, and `Bundles.problems` holds a record
  whose key is none. `Sync.sendEvent` passes it on (`req.WorkKey`), and on
  `same_work` the record is done, its note naming the event the work is
  recorded as: the inputs that event has no edge to go into an edges record
  and the outputs no active row describes into a files record, both for
  that event (`out.EventId`), never for the id this record minted.
  `CarasLabDB:workConflict` fails the record with the database's reason
  (`Sync.classify`): a person decides, and nothing sends it under another
  key. `FakeBackend.recordEvent` keeps the rule (its `Superseded` and
  `Retracted` say which version is in force), and `BackendContractTests`
  holds the two kinds to it.
- **Copies.** A recording or behavior record whose raw file is byte for byte
  a file of an event of the same type already in the database (`Sync.copyOf`)
  is recorded as a
  copy of that event, whichever program sent it first: every output becomes a
  file of that event and its inputs that event's (an edges record); its
  notes, and the Detail that event does not give, stay in the record kept
  here, as its note says. **Only when it agrees with that event**: the same
  instant, and the same value of every Detail column both give
  (`Sync.disagreements`, `Backend.differences`: the database compares, as it
  stores them, never through a double; a column one side has not, or has
  blank, is no difference; notes are not compared). Otherwise it is held with
  both values (`CopyDiffers`), nothing of it sent, and a person decides:
  "File as copy" in the Database window (`FileAsCopy`, `Panel.release(ids,
  AsCopy=true)`; the note then says what the database does not hold), a
  correction of the event, or discard. A later record of the folder waits
  meanwhile. An
  event of another type with the same bytes makes nothing a copy (a behavior
  session whose file is a recording's is an event of its own), nor does a
  file with no bytes. It is held when that event is not in force (read with
  `ActiveOnly=false`: retracted, or corrected while its files stayed with it;
  a withdrawn event's files stay active rows), or when the subject the record
  is about -- the one it names, or the one its dataset's session, session
  file or folder name gives -- is not that event's. A later record of a
  folder whose recording is such a copy is held the same way
  (`Sync.resolveSession`): the folder never takes another animal's session,
  and its session file is not rewritten. **An item needs no id**
  (`Bundles.item` without `ArtifactId=`, `artifact_id` `""`): in an event
  record, a files record and a copy the file gets the database's id, and
  sent again it is found by its place and bytes (in a files record: those
  bytes at that place as a file of the event are the file a send before
  registered, and what that send did not reach is finished). `""` is never
  asked for or sent as an id: `CarasBackend.addArtifact` leaves it out,
  `FakeBackend.addArtifact` mints one and `FakeBackend.artifacts` refuses it
  as an id to look for, as the database does.
- **Replacement files**: `Bundles.files(EventId=E, Outputs=items)` with an
  item's `Replaces` registers new bytes at the same path of an event already
  sent and records the old file `replaced` (`Sync.sendFiles`). `Replaces` may
  name any earlier version (a program that saves often may name the first at every save):
  `Sync.replaceFile` follows a version that was replaced since, by its
  `replaced` dispositions, to the one present at the path, and a row that a
  correction superseded since (a correction of the event re-points its files
  to new rows of the same file) to its version in force first
  (`Sync.versionInForce`; a retracted version, or one at another place, is
  noted and left). Whether a file is gone is the file's (`Backend.fileDisposition`,
  `lab.artifact_disposition_latest`), whichever of its rows a disposition was
  recorded against, as the database's policy reads it. Two rules a change
  must keep: a hop is followed only when it happened no later than this
  record's `captured_at` (records can arrive out of order; when the hop is
  later, the file sent late is the one recorded as replaced, never the newer
  bytes by the older), and a time that does not read as a datetime means
  nothing is recorded. `FakeBackend` keeps `occurred_at` and refuses what
  `fn_artifact_disposition_policy` refuses, so the tests hold the sender to
  the database's rules. An EVENT record's output is different:
  `recordEvent`'s `replaces` must name the row present at the path. A files
  record waits only while its event is not in the database: an event
  corrected since gets the files as files of its version in force, a
  retracted one holds the record. A send cut off half way is finished when it
  is sent again (a copy registered before still records what it overwrote).
  An event corrected between that look and the file's insert takes no new file
  (the database refuses it; `FakeBackend` too): the record, a files record or
  a copy, steps aside as waiting (`Sync.addFile`, `labclient:Sync:Corrected`)
  and its next try finds the version in force.
- **Husbandry** events (`measure`, `weight_g`, `water_ml`, `health_status`)
  go through `Bundles.event`, `Sync`, both backends and `CarasLabDB.recordEvent`.
- `SubjectCache` keeps `lab.subject_current` + the `baseline weight` subject
  variable in a JSON file; `status` never touches the network, `refresh` probes
  first and never throws. It also keeps each
  subject's current tags and variable values (`Backend.entityTags` /
  `entityVariables`, read by `refresh` while its budget lasts; when they
  cannot be read the ones in the file stay), given back by `tags` and
  `variables`, each with an as-of time so "none" and "never asked" stay
  apart. `labclient.Tags` is the tag syntax and the filter grammar of
  the server's `design_docs/tagging.md` (§1, §2, §7) for tags held on a computer: pure, no
  vocabulary, so a token nothing carries matches nothing and `unmatched`
  names it. The package only READS tags and variables; they are written
  through `@CarasLabDB` and the GUI.
- **`labclient.FileCache`** keeps copies of registered files (read-only;
  `docs/architecture.md` §7 holds its layout, format `caraslabdb-filecache/1`,
  a contract the Python and R clients will share). Rules a change must keep:
  it is off by default (`Cache` in `labclient.Settings`, shown in the Local
  cache window of the Database window); one cache per computer, shared by the
  programs on it; **bytes enter only through the fetch**, hashed against the
  row's checksum, and a mismatch is `labclient:FileCache:Mismatch`, keeps
  nothing and writes nothing to the database; nothing else throws (a bad
  artifact argument apart: `BadArtifact`), and nothing waits for the database
  (`DB.connect(MaxWait=)`, `[]` is a state); an entry is one JSON file written
  atomically, a fetch is claimed by an atomic `mkdir` of `locks/<key>`
  (a stale claim is taken over); eviction is stale first, then least recently
  used, never a pinned one; a stale entry (no present row describes the file)
  is served only to a request that names one of its artifact ids; no local
  path is in any record; the folder is not inside a storage root (refused),
  a synced or backed-up folder is warned about, and on Windows a destination
  path over 259 characters is refused with its reason.

Tests: `tests/matlab/LabClientTests.m` (`FakeBackend`, temp prefs/vault/folder;
no server, no Database Toolbox), `tests/matlab/FileCacheTests.m` (the file
cache). Backend methods are the only seam to
`@CarasLabDB`; keep `Backend`, `CarasBackend` and `FakeBackend` in step.
`tests/matlab/BackendContractTests.m` holds them to it: every test runs twice
(`Kind` `fake` and `real`) with the same lines, sending records with
`labclient.Sync` and reading through the backend, the real kind connecting
as the client connects (`Settings`, the vault's fake, `DB.connect()`, no
`useBackend`) to the scratch database of `LabScratchDb`. It is the only test
of the send path against PostgreSQL. When the two kinds disagree the database
is right: change `FakeBackend` (or the client), never the assertion for one
kind. A test there keeps to itself on the shared scratch database: its own
subject (`makeWorld`), paths under its own key, bytes no other test writes
(equal bytes are, rightly, a copy of the other event's file).

See `examples/carasLabDB_demo.m` for the intended usage flow end-to-end
(connect → reference data → subject/session → recording event → artifact →
analysis event consuming it → retrieval → supersede correction). It's a
walkthrough script, not an automated test, and assumes a reachable database.

## The Python and R clients (`python/`, `r/caraslabdb/`)

Two more clients of the same schema, for the lab's Python and R users. They
add no table, function or privilege. `python/src/caraslabdb/` is a class
`CarasLabDB` assembled from mixins (`_base.py` connection and SQL plumbing,
`_reference.py`, `_events.py`, `_artifacts.py`, `_tags.py`, `_variables.py`,
`_scans.py`; `_values.py` the helpers that need no database, `_rows.py` the
result type). `r/caraslabdb/R/` is an R6 class defined in `client.R`, its
methods added with `CarasLabDB$set(...)` in the other files, which
`DESCRIPTION` lists under `Collate` (a new file goes there). Rules a change
must keep:

- **One surface, three languages.** A public method of `matlab/@CarasLabDB` is in
  both clients under its name in `snake_case` with its arguments in
  `snake_case`, the positional ones first and in the MATLAB order.
  `tests/check_clients.py` reads the three sources as text and fails
  otherwise, also when an argument's default or a constructor option
  differs; it counts a Python method only on the class `CarasLabDB` (its
  bases in `client.py`) and an R one only in a `Collate` file (a helper
  also exported in `NAMESPACE`). An intended difference is listed there with
  its reason (`ONLY_MATLAB`, `RENAMED`, `EXTRA`, `DEFAULTS_DIFFER`), never
  left to drift. A method added
  to the MATLAB class is added to both clients in the same change, and the
  reverse. Where MATLAB returns several outputs or a struct, both clients
  return one dict / named list with the same keys in `snake_case`.
- **The SQL is the MATLAB class's.** Port a statement, do not redesign it:
  the same views, the same `ORDER BY` (total, so a limit is stable), the same
  write path (`lab.fn_tag`, `fn_set_variable`, `fn_unset_variable`,
  `fn_define_variable`, `fn_retract`), `starts_with` never `LIKE`, `applies_to`
  as comma-separated text, `mtime_ns` as text.
- **Values are bound, never formatted into SQL.** Python: `_values.bind`
  (psycopg `%s`); R: `binder()` / `bind_value` (`$n`, every parameter sent as
  text with the cast it needs). Identifiers in a statement are the package's
  own; a name that comes from a caller (an override key, a `record_event`
  detail or output key, `clear=`) is checked against the row's columns or a
  fixed list first (`_only_keys` / `only_names`, `check_identifier`; an
  override's name by the server function it is sent to as data), and
  its value is held to the column's kind (`column_value` in both: a column
  ending in `_at` takes a date-time, never text, which the session's zone
  would read; `WHOLE_NUMBER_COLUMNS` take a whole number, which PostgreSQL
  would otherwise round).
- **Nothing loses digits on the way in.** A cell of a DataFrame is taken from
  its column (`frame_records`, `cells`), never through `to_dict`, `tolist` or
  iteration, which make a float32 a Python float. A float is sent as the shortest
  decimal that reads back as the same double (`Decimal(repr(x))`;
  `number_text`), a whole one as a whole number at any size (`exact_number`;
  `72`, not `72.0`; `2.0**53` not `...992.0`), a timestamp with microseconds
  and its offset (`time_text`
  in R). R's `number_text` writes the digits itself from the double's exact
  expansion (`exact_digits`, never `sprintf`, which is not exact on Windows)
  and decides "reads back" by exact decimal arithmetic (`reads_back`), never
  with `as.numeric()`, which is not correctly rounded and accepts texts
  PostgreSQL reads as the neighbouring double; a text exactly half-way
  between two doubles is never used (the next length is: `1e23` is sent as
  `9.999999999999999e+22`), and a bit64 `integer64` is sent as its own
  digits, also inside JSON. An `add_*` argument with a default (a flag, or a
  choice such as `sex` or `kind`) given as None / NaN / NULL / NA takes that
  default (Python leaves the column out; R uses `flag_or` / `text_or`),
  never an explicit NULL and never a refusal. `add_artifact_from_file`
  registers the size of the bytes hashed: a file that has another size once
  it is read is `fileReadIncomplete` in all three clients (Python counts
  the bytes read; R, whose hash gives no count, compares the size before
  and after, `measured_file`). A Python `datetime` without a zone is refused (`unzonedTime`), also
  in a JSON value, as is a numpy `datetime64`; text
  is not a timestamp argument. JSON is encoded by the clients' own encoders
  (`json_encode`), which keep every digit; `JsonText` / `json_text` send
  text as written. A correction carries columns inside the database
  (`lab.fn_supersede_event` / `fn_supersede_artifact`, to which the client
  sends the overrides as JSON, each value as `bind` / `bind_value` would send
  it: `json_columns` in both).
- **Corrections, moves and copies are server functions**
  (`docs/architecture.md` §5): `supersede_event`, `supersede_artifact`,
  `supersedes=` of an `add_*` method, `record_artifact_move` and
  `record_artifact_copy` check their arguments and make one call (Python
  `_supersede_event`, `_supersede_artifact`, `_record_place`; R
  `supersede_event_row`, `supersede_artifact_row`, `record_place`).
  What is carried, and in which order, is the function's: never add a step to
  a client. MATLAB calls them too (above).
- **What a read returns.** Python: `Rows` (list of dicts with `columns`),
  uuid as `str`, `numeric` as `Decimal`, jsonb parsed with fractions as
  `Decimal` (loaders registered on the client's cursors only, never on a
  connection it was given). `Rows.to_frame` types each column itself: letting
  pandas infer from an object column passes whole numbers through float64
  when a NULL is among them. R: a data frame, `bigint` as double
  (`bigint = "numeric"`), jsonb as JSON text, driver-specific classes removed
  (`tidy`).
- **Transactions.** Every write of more than one statement runs in
  `_transaction()` (Python, `connection.transaction()`) or
  `private$transact()` (R, `BEGIN` / `COMMIT`, rollback on any exit). A
  connection handed to the client must be in autocommit mode (Python) or
  outside a transaction (R); the client refuses otherwise rather than commit
  somebody else's work, and while the owner has a transaction open a write
  of several statements is refused (`transactionInProgress`), never made a
  savepoint of it (Python: the connection is not idle and the client is not
  inside its own `_transaction`). R finds out with a setting made local to the
  transaction (`foreign_transaction`): `transaction_timestamp() <>
  statement_timestamp()` is true for every prepared statement and must not
  come back.
- **R values may carry names.** `digests["run1"]` is not `identical()` to
  the same text without a name: compare text with `same_text`, and let the
  typed-argument helpers (`as_text`, `check_uuid`) drop names. An empty
  `list()` given for a JSON column is `{}`, not "not given" (`is_provided`,
  `bind_value`), as an empty dict is in Python; inside a record too
  (`record_event`'s `parameters`, `environment`, `hardware_config` and an
  output's `attributes`: `empty_as_object`), where `json_encode` alone would
  write `[]`. A `TRUE` / `FALSE` argument
  given as `NULL` or `NA` takes its default (`flag_or`): `isTRUE(x)` makes
  `NA` FALSE, which is the default only where the default is `FALSE` (it
  would make `active_only = NA` read the full history).
- **R evaluates arguments lazily.** `private$send` forces the SQL text before
  it looks at the parameters, because a caller may build the text while
  binding them; keep that, and prefer building the text into a variable
  before the call.
- **A refused statement must leave nothing open.** With RPostgres a
  statement with parameters is prepared and then bound (`private$send`);
  binding executes it, and when the database refuses it there the result
  object is cleared before the error is passed on. Without that the next
  statement on the connection warns "Closing open result set, cancelling
  previous query". Every statement goes through `private$fetch` /
  `private$run`, never straight to DBI.
- **Errors.** What a client refuses itself carries the MATLAB identifier
  without the `CarasLabDB:` prefix (`CarasLabDBError.identifier`; an R
  condition of class `CarasLabDB_<identifier>`), as do the errors the server
  gives a SQLSTATE of its own (`CLB01` to `CLB11`, and `CLB14`): Python `own_error`, R
  `record_event_failure`, which without a SQLSTATE goes by how the server's
  message begins, after each driver's own words, never by words anywhere in
  it. Any other database error is never wrapped, and none is caught and
  continued.
- **The R driver.** The client is written against DBI and supports RPostgres
  (CI). Its tests can also run through a connection opened by RPostgreSQL
  (`CARASLABDB_TEST_DRIVER=RPostgreSQL`), which is how they are run on a
  computer that has only the Ubuntu packages; that driver cannot bind NULL
  and does not refuse several commands in one text, so nothing may depend on
  it. This repository's development container has no access to CRAN.

Tests: `python/tests` (pytest) and `r/caraslabdb/tests/testthat` (testthat;
`tests/run_r_client_tests.R` runs them against the installed package). In
both, the tests of values need no database and the rest need
`CARASLABDB_TEST_DB`, a scratch database with the server's `schema.sql` and `grants.sql`,
as a superuser; they commit their rows under random names. Assertions about
what was stored read it back as text in SQL (`weight_g::text`), not through
the client. `examples/caraslabdb_demo.py` and `examples/caraslabdb_demo.R`
are the walkthroughs, and each suite runs its own.

## The Python browser (`caraslabdb.gui`) and roots

`python/src/caraslabdb/gui/` is a table of rows of the database in a window,
for Python programs to show, and `python/src/caraslabdb/roots.py` says where
the storage roots are on this computer for them (`docs/python-r-clients.md`
§10, `docs/architecture.md` §8). Neither is in MATLAB or R, and neither adds a
method to the class `CarasLabDB`, so `tests/check_clients.py` does not count
them. Rules a change must keep:

- **A program describes, the package shows.** `BrowserSpec` (`app`, `title`,
  `source`, `columns`, `actions`, `filters`, `tags`, `help_topic`, `row_key`,
  `lazy_workers`), `Column`, `Action`, `Filter`, `TagEditing`, `Problem` are
  the whole interface. No program is named, in code, comments, tests or
  examples, and a need of one program is met by something any could describe.
  Adding a member with a default is a change programs can take; changing what
  a member means is not made without need.
- **No Qt unless a window is asked for.** `import caraslabdb`, and
  `caraslabdb.gui.model`, `state`, `help`, `tagmodel` and `caraslabdb.roots`,
  import no Qt (`test_importing_the_package_imports_no_qt`); `Browser`,
  `BrowserWidget` and `TagDialog` are imported on first use
  (`gui/__init__.py`). The windows are written against `qtpy` only: API that
  Qt 5.15 and Qt 6 both have, an enum through `browser.enum(owner, scope,
  name)` (scoped where the binding wants it), `run_dialog` for `exec`. No Qt
  binding is a dependency (`gui = ["qtpy>=2.4"]`); the test extra brings
  PyQt5 and CI runs the windows' tests under PySide6 too.
- **It reads through the client's methods and holds no SQL**, no table and no
  column name. The one thing it writes is tags, through `add_tag`,
  `remove_tag` and `set_tag`, one row at a time (`tagmodel.TagWork`): the
  database decides, a refusal is shown with the database's own sentence
  (`database_message`: `diag.message_primary`) and the other rows are still
  done. No rule of `lab.fn_tag` is repeated: a namespace's policy is shown,
  and what is checked before sending is only the vocabulary as it was read
  (a retired tag, a closed vocabulary, a kind it does not fit). A typed tag is
  spelled by the package's `normalize_tag`; a spelling that would fit is
  offered (`Judged.offer`) and never applied unseen; a tag that would be new
  is asked about first. More than `MAX_ROWS` (200) rows are refused with the
  reason. A connection with no current person is said.
- **The window's thread never waits for the database.** `source`, `connect`
  and lazy cells run in `browser.Jobs` (worker threads; answers come back by
  a signal). Only the newest read is taken (`_load`), a lazy answer for rows
  read before is dropped (`_generation`), and a window that was shut down
  takes none. With `lazy_workers=1` the lazy cells share the one thread that
  reads the rows, so a lazy function may use the client; with more they must
  not. A dialog over the browser is opened with `open()`, never `exec`.
- **Nothing a program's function raises reaches the program's event loop**:
  a failed `source` or `connect` is the status line's ("The rows could not be
  read", "Database not reachable", with Retry), a failed column function a
  `Problem`, a failed action a sentence in the status line.
- **A value that is not known is never shown as one that is.** A lazy cell is
  `NOT_ASKED`, `PENDING`, its value or a `Problem(reason)`; the first three
  show as `...` and `not known: <reason>`, never as 0 or as an empty answer,
  and they match no filter and sort last.
- **Values are exact** (`model.cell_text`, `_order_key`): a `Decimal` with
  every digit and no exponent, a float as its shortest round-trip text, a
  time with the offset it came with; an int, a `Decimal` and a float are
  compared as decimals (a float by its exact value, so the float 71.9 is not
  the decimal 71.9), never through a float. A day is compared with a time by
  the time's own day as shown. Text is folded for A-Z only (`fold`), never
  with `lower()`. Rows with no value sort last both ways; the sort is stable.
- **Lazy cells are for the rows in view** (`_rows_in_view`, at most
  `LAZY_ROWS`), and the view must stay usable with 50,000 rows: no cell
  widgets, one `QAbstractTableModel` over `model.Table`, typing debounced
  (`DEBOUNCE_MS`), the folded text of a row kept between keystrokes.
- **Files of the computer** are in the client folder (`roots.client_folder`:
  `CARASLABDB_CLIENT_DIR`, else `roots.folder_for(platform, env)`, the port
  of `labclient.DB.folderFor`, pure; keep the two equal) under `python/`:
  `roots.json` (`caraslabdb-python-roots/1`), `gui/<app>.json`
  (`caraslabdb-python-browser/1`) and `help.json`
  (`caraslabdb-python-help/1`), each written by `write_json_atomically`
  (temporary file in the same folder, fsync, one rename). A damaged
  `roots.json` is `rootsFileDamaged`, never read as empty (a save would write
  over the mapping); a damaged layout is ignored, said in the status line and
  left alone. No row of the database and no path of the computer is in a
  layout; a path of the computer is in `roots.json` only.
- **Roots**: `Roots.locate` gives the longest matching root, a path with
  forward slashes, ignores case where `case_blind` says so (Windows and
  macOS) and then spells each part as on disk; a folder whose
  `.caraslabdb-root.json` names another root is never used as this one, and
  one without a marker is taken and said. Every platform's rule is tested on
  any (`folder_for`, `Roots(platform=...)`).
- **Every window has a Help button, F1 and F1 in its list of shortcuts**
  (`SHORTCUTS` in `browser.py` and `tags.py`; "Cmd" for "Ctrl" on macOS by
  `key_text`; never Cmd+H, Cmd+M, Cmd+Q). Its topic is one of
  `gui/help.py`'s `TOPICS`, a copy of those topics of `wiki/help-topics.json`
  (an installed package has no wiki folder) that `tests/check_wiki.py` holds
  equal (`PY_WINDOWS`). `help.url` and `help.open` never raise; only https
  addresses made from the map are opened; a test never opens a web browser
  (`help.use_opener`).

Tests: `python/tests/test_roots.py`, `test_gui_model.py` (no Qt),
`test_gui_browser.py` and `test_gui_tags.py` (the windows, without a display:
`gui_helpers.py` sets `QT_QPA_PLATFORM=offscreen`, makes the one application
and waits with `pump`, never with pytest-qt and never without a timeout). The
made-up client of the tag tests refuses as the database does; one test
changes tags through the real client when `CARASLABDB_TEST_DB` is set.

## The wiki (`wiki/`) and the windows' Help

`wiki/` holds the pages of this repository's GitHub wiki, one Markdown file
per page, `_Sidebar.md`, `_Footer.md` and `help-topics.json` (format
`caraslabdb-help-topics/1`: topic key to page and heading). It is for two
readers: a lab member who uses a program that records through the client or
reads data in a script, and whoever connects a program (short pages that link
to `INTEGRATING.md` and `docs/architecture.md`, which stay the authority: the
wiki repeats no rule). `.github/workflows/wiki.yml` publishes the folder at
each push to `main` that touches it (it adds and changes pages, never deletes
one, so a page is not renamed without need), so the wiki is never edited on
GitHub. Rules a change must keep:

- **A change to a window, a label, a shortcut, a message, a method or an
  error identifier is made in `wiki/` in the same change.**
  `python tests/check_wiki.py` (CI) resolves every link, anchor and topic,
  wants every bold phrase to be a window's text (`LABELS`, with the file and
  the proving text) or listed emphasis (`PLAIN`), and every call written in
  code to exist in that client.
- **Every window of `+labclient` (a `uifigure`) has a Help button, F1 in its
  key handler and F1 in its list of shortcuts**, opening a topic of the map
  through `labclient.Help` (a new window: a topic, a section of a page, a row
  of `WINDOWS` in `tests/check_wiki.py`; `HelpTests` holds them too).
  `Help.url` and `Help.open` never throw; only https addresses made from the
  map are opened; a test never opens a browser (`Help.useBrowser`). A topic's
  key is a valid MATLAB name, since `jsondecode` would rewrite another, and
  its heading is letters, digits and spaces.
- **The windows of `caraslabdb.gui` are held to the same**: a Help button, F1
  and F1 in the list of shortcuts, a topic of the map (a row of `PY_WINDOWS`
  in `tests/check_wiki.py`, which also holds `gui/help.py`'s copy of the
  topics equal to the map), a section of a page, and every text of a window
  written in bold on a page in `LABELS` with the Python file that has it.
- Nothing planned or future; examples are gerbils with ids like
  `SUBJ-ID-0123`; no real person, protocol number, host (`dbhost.example`),
  user's folder, password or spreadsheet id: the wiki is public. Bold is for
  texts of the windows.

## MATLAB coding conventions (enforced, not optional)

- Target **MATLAB R2024b or later** (developed on R2025a).
- Parse all function inputs with the `arguments` block syntax (Name=Value
  style throughout this codebase).
- `arguments` default values are validated eagerly (R2024b and later), so
  `double {mustBeInteger} = NaN` fails even when the argument is omitted —
  use `double {mustBeInteger, mustBeScalarOrEmpty} = []` for optional
  integer scalars (see `NChannels` in multiple files for the pattern).
- Split large methods into their own file under `@CarasLabDB/`, signature
  declared in `CarasLabDB.m`'s `methods` block — do not grow
  `CarasLabDB.m` itself with large method bodies.
- Any official MathWorks toolbox may be assumed available (this project
  relies on Database Toolbox).
- Use `getpref` and `setpref` to store user-specific configuration for all GUIs.
- All GUIs should be efficient and intuitive --- avoid unnecessary clicks.
- All GUIs should include keyboard shortcuts for common actions (e.g., Ctrl+S to save), including Ctrl+? to display a help dialog with the current keyboard shortcuts. Use similar keyboard shortcuts across all GUIs for consistency.

## Running the tests

All of them need no production server and must never use one. On a computer
whose environment sets `PGUSER`, `PGDATABASE` and so on, set every `PG*`
variable yourself.

- **MATLAB**, on macOS and Linux: in MATLAB,
  `addpath("tests"); run_matlab_tests` (what CI runs; no display is started
  by hand on macOS). With `CARASLABDB_MTEST_ADMIN` set (and the other
  `CARASLABDB_MTEST_*` variables, `CARASLABDB_SERVER_DIR`) the database tests
  run; without it they are left out. On Windows: `tests\Run-MatlabTests.ps1 [-Admin <login>]
  [-PrefDir <folder>] [Class[/pattern] ...]`. MATLAB runs on a desktop that is
  never shown (`-Visible` to watch), with a timeout, and exit 3 with an
  `ACTION NEEDED` block if a dialog waits for a person. Without `-Admin` (or
  `CARASLABDB_MTEST_ADMIN`) the tests that need a database are left out.
  `tests/matlab/LabScratchDb.m` makes and drops a scratch database
  (`CARASLABDB_MTEST_DB`, `_HOST`, `_PORT`).
- **Python**: `pip install -e "python[test]"`, then, on a database of its own
  with the server's `schema.sql` and `grants.sql`, as a superuser,
  `CARASLABDB_TEST_DB=<db> python -m pytest python/tests`. The tests of the
  browser's windows open none on the screen (the offscreen platform).
- **R**: `R CMD INSTALL r/caraslabdb`, then `CARASLABDB_TEST_DB=<db> Rscript
  tests/run_r_client_tests.R`.
- **Text checks**: `python tests/check_clients.py` (the three clients have the
  same methods), `python tools/check_integration.py --self-test`, `python
  tests/check_wiki.py` and `--self-test` (the wiki), `python
  tests/check_matlab_syntax.py` (needs Octave).

CI (`.github/workflows/tests.yml`) runs all of these on Linux, and the MATLAB
tests that need no database on macOS and Windows too (jobs `matlab-macos` and
`matlab-windows`). For the schema, a client branch is tested against the server
branch of the same name when there is one (else, and on `main`, the server's
default branch), so the two halves of a change are tested together; the
server's pull request is still merged first.
