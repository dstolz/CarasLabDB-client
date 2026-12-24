# Python and R Clients — the MATLAB Class's Interface in Two More Languages

The lab database can be read and written from Python and from R with the
same methods the MATLAB class [`@CarasLabDB`](../matlab/@CarasLabDB/CarasLabDB.m)
has. Both clients are in this repository (`CarasLabDB-client`, the client side of [docs/architecture.md](architecture.md)); the schema and the server are in [CarasLabDB](https://github.com/dstolz/CarasLabDB):

| Client | Where | Class | Driver |
|---|---|---|---|
| Python (3.10 or later) | [`python/`](../python/) — package `caraslabdb` | `caraslabdb.CarasLabDB` | psycopg 3 |
| R (4.1 or later) | [`r/caraslabdb/`](../r/caraslabdb/) — package `caraslabdb` | R6 class `CarasLabDB` | DBI with RPostgres |

They are clients of the same schema and nothing more: no table, function or
privilege was added for them. Each one sends the SQL the MATLAB class sends
and writes through the same paths — `lab.fn_tag`, `lab.fn_set_variable`,
`lab.fn_retract`, a superseding row for a correction — so the rules in
[overview.md](https://github.com/dstolz/CarasLabDB/blob/master/design_docs/overview.md) and [database-design.md](https://github.com/dstolz/CarasLabDB/blob/master/design_docs/database-design.md) of the server repository apply
to all three alike, and a row written from one is read by the others.

What is **not** here: the GUI (`@CarasLabDBApp`, in the `CarasLabDB-app` repository), the
offline outbox of the MATLAB programs ([`+labclient`](../matlab/+labclient/)) and
form entry ([forms.md](https://github.com/dstolz/CarasLabDB/blob/master/design_docs/forms.md): the browser tool writes observations). An
observation event can be read and corrected from every client.

---

## 1. Install

**Python.** From a checkout of this repository, or straight from GitHub:

```sh
pip install -e python                 # from the repository root; add "[pandas]" for data frames
pip install "caraslabdb @ git+https://github.com/dstolz/CarasLabDB-client.git#subdirectory=python"
```

It needs `psycopg` 3 (installed with it). `pandas` is optional and only used
by `Rows.to_frame()`.

**R.** From a checkout, or from GitHub with `remotes`:

```r
install.packages("r/caraslabdb", repos = NULL, type = "source")   # from the repository root
remotes::install_github("dstolz/CarasLabDB-client", subdir = "r/caraslabdb")
```

It needs the packages `DBI`, `RPostgres`, `R6`, `jsonlite` and `digest`.

**From a program that holds this repository as a submodule.** A program pins
the client at `external/CarasLabDB-client` (see
[architecture.md](architecture.md) section 1 and `INTEGRATING.md`). The Python
and R packages are then installed from that folder, so the program runs the
version it pinned:

```sh
pip install ./external/CarasLabDB-client/python
```

```r
install.packages("external/CarasLabDB-client/r/caraslabdb", repos = NULL, type = "source")
```

A Python program lists `caraslabdb` as installed from that path in its own
environment file; an R program does the same in its own setup script. Neither
puts `external/CarasLabDB-client` on a search path or copies the packages.

## 2. Connect

Every lab member connects with a login of their own (a member of `lab_rw`;
see [deployment-windows.md](https://github.com/dstolz/CarasLabDB/blob/master/design_docs/deployment-windows.md)), exactly as from MATLAB.
A login in `lab_ro` can use every `get_*` method and nothing that writes.

| | MATLAB | Python | R |
|---|---|---|---|
| Connect | `db = CarasLabDB(Username="jdoe", Password=pw, Server="nas-main.lab", DatabaseName="lab")` | `db = CarasLabDB(user="jdoe", password=pw, host="nas-main.lab", dbname="lab")` | `db <- CarasLabDB$new(user = "jdoe", password = pw, host = "nas-main.lab", dbname = "lab")` |
| Name the person | `PersonEmail="jdoe@lab.org"` | `person_email="jdoe@lab.org"` | `person_email = "jdoe@lab.org"` |
| Close | `db.disconnect()` | `db.disconnect()` | `db$disconnect()` |

In Python and R every connection setting is optional. One that is left out
comes from the standard libpq environment variables (`PGHOST`, `PGPORT`,
`PGDATABASE`, `PGUSER`, `PGPASSWORD`) and the password from the password file
(`~/.pgpass`; on Windows `%APPDATA%\postgresql\pgpass.conf`), so a script
need not contain a password. The database falls back to `lab`.

The **current person** is resolved as in MATLAB: the one named by
`person_id`, `person_email` or `person_name`, else the person the login is
mapped to (`lab.person.db_login`). With neither, the client warns
(`noCurrentPerson`) and rows are written with a NULL `recorded_by` /
`created_by`; the database still stamps the login. `set_person(...)` changes
it later.

The schema version is read at connection; a version other than the one the
client was written for (currently 1) is an error unless
`allow_schema_mismatch` is set.

Other constructor arguments, the same in both: `schema`, `use_active_views`,
`connect_timeout`, `statement_timeout`, `lock_timeout` (seconds),
`time_zone`, and `connection` to hand over a connection that is already
open (a psycopg connection in autocommit mode; a DBI connection that is not
inside a transaction). While a transaction of the connection's owner is
open, a write of several statements and `run_read_only_query` are refused
(`transactionInProgress`) rather than committed or rolled back with it. The
R client returns `bigint` as a double whatever the connection was opened
with.

## 3. One naming rule

A method has the MATLAB method's name in `snake_case`, and an argument has
the MATLAB argument's name in `snake_case`, which is nearly always the
database column:

| MATLAB | Python | R |
|---|---|---|
| `db.addRecordingEvent(SubjectId="SUBJ-ID-0421", SessionId=sid, OccurredAt=t, NChannels=64)` | `db.add_recording_event(subject_id="SUBJ-ID-0421", session_id=sid, occurred_at=t, n_channels=64)` | `db$add_recording_event(subject_id = "SUBJ-ID-0421", session_id = sid, occurred_at = t, n_channels = 64)` |
| `db.getArtifacts(SubjectId="SUBJ-ID-0421", Tags="stage:raw", NotTags="qc:fail")` | `db.get_artifacts(subject_id="SUBJ-ID-0421", tags="stage:raw", not_tags="qc:fail")` | `db$get_artifacts(subject_id = "SUBJ-ID-0421", tags = "stage:raw", not_tags = "qc:fail")` |
| `db.setVariable("session", sid, "probe depth", 1200, Units="um")` | `db.set_variable("session", sid, "probe depth", 1200, units="um")` | `db$set_variable("session", sid, "probe depth", 1200, units = "um")` |
| `db.supersedeEvent(eid, DetailOverrides=struct("weight_g", 71.9))` | `db.supersede_event(eid, detail_overrides={"weight_g": 71.9})` | `db$supersede_event(eid, detail_overrides = list(weight_g = 71.9))` |
| `db.retractEvent(eid, "entered twice")` | `db.retract_event(eid, "entered twice")` | `db$retract_event(eid, "entered twice")` |

So the help of a MATLAB method (`help CarasLabDB/supersedeEvent`) is the
description of the Python and R method too; the Python docstrings and the
comments above each R method repeat the essentials.

The rule is checked, not just promised: `python tests/check_clients.py`
reads the three sources and fails when a public MATLAB method has no Python
or R counterpart, or when the arguments of one, their defaults or the
constructor's options differ. A method counts only where the client really
has it: on the Python class `CarasLabDB` (its own or a base's in
`client.py`), in an R file that `DESCRIPTION`'s `Collate` field loads. The
few intended differences are listed in that script with their reasons, and
in [§8](#8-what-differs-from-the-matlab-class) below.

The static helpers of the MATLAB class are functions of the two packages:
`normalize_tag`, `parse_tag`, `display_tag`, `normalize_variable_name`,
`record_event_columns`, `file_checksum`, and `json_text` (Python also has the
class `JsonText`).

## 4. A walkthrough

The same steps as [`examples/carasLabDB_demo.m`](../examples/carasLabDB_demo.m).
Complete scripts that run against a scratch database:
[`examples/caraslabdb_demo.py`](../examples/caraslabdb_demo.py) and
[`examples/caraslabdb_demo.R`](../examples/caraslabdb_demo.R).

**Python**

```python
from datetime import datetime
from caraslabdb import CarasLabDB

db = CarasLabDB(host="nas-main.lab", dbname="lab", user="jdoe")    # password from ~/.pgpass
project = db.add_project(name="Gerbil AC plasticity")
db.add_subject(subject_id="SUBJ-ID-0421", project_id=project,
               species_code="meriones_unguiculatus", sex="M")
session = db.add_session(subject_id="SUBJ-ID-0421", label="2026-07-02_pen1",
                         storage_root_id=1, relative_path="SUBJ-ID-0421/2026-07-02_pen1")
recording = db.add_recording_event(subject_id="SUBJ-ID-0421", session_id=session,
                                   occurred_at=datetime.now().astimezone(),
                                   acquisition_system_code="intan_rhx",
                                   sample_rate_hz=30000, n_channels=64, duration_s=1800)
raw = db.add_artifact_from_file("/mnt/data/SUBJ-ID-0421/2026-07-02_pen1/raw.dat",
                                produced_by_event_id=recording, storage_root_id=1,
                                root_path="/mnt/data", role="raw", session_id=session)
db.set_tag("artifact", raw["artifact_id"], "stage:raw")
db.set_variable("session", session, "probe depth", 1200, units="um")

files = db.get_artifacts(subject_id="SUBJ-ID-0421", tags="stage:raw")   # Rows: a list of dicts
frame = files.to_frame()                                           # a pandas DataFrame
```

**R**

```r
library(caraslabdb)

db <- CarasLabDB$new(host = "nas-main.lab", dbname = "lab", user = "jdoe")
project <- db$add_project(name = "Gerbil AC plasticity")
db$add_subject(subject_id = "SUBJ-ID-0421", project_id = project,
               species_code = "meriones_unguiculatus", sex = "M")
session <- db$add_session(subject_id = "SUBJ-ID-0421", label = "2026-07-02_pen1",
                          storage_root_id = 1, relative_path = "SUBJ-ID-0421/2026-07-02_pen1")
recording <- db$add_recording_event(subject_id = "SUBJ-ID-0421", session_id = session,
                                    occurred_at = Sys.time(),
                                    acquisition_system_code = "intan_rhx",
                                    sample_rate_hz = 30000, n_channels = 64, duration_s = 1800)
raw <- db$add_artifact_from_file("/mnt/data/SUBJ-ID-0421/2026-07-02_pen1/raw.dat",
                                 produced_by_event_id = recording, storage_root_id = 1,
                                 root_path = "/mnt/data", role = "raw", session_id = session)
db$set_tag("artifact", raw$artifact_id, "stage:raw")
db$set_variable("session", session, "probe depth", 1200, units = "um")

files <- db$get_artifacts(subject_id = "SUBJ-ID-0421", tags = "stage:raw")   # a data frame
```

## 5. What a read returns

The `get_*` methods read the `*_active` views by default (rows neither
superseded nor retracted); `active_only=False` (or `use_active_views=False`
at construction) gives the full history, as in MATLAB.

- **Python** returns `Rows`: a list with one dict per row, plus `columns`
  (the column names, also when there are no rows), `column(name)` and
  `to_frame()` for a pandas DataFrame.
- **R** returns a data frame.

`get_events` gives the columns every event has, and `get_event_detail` one
event with the columns of its type. `get_events_with_detail(event_type, ...)`
(MATLAB `getEventsWithDetail`) gives both for every event of one type in one
read -- the analysis runs of a session with their `pipeline_name`, say --
with the filters, the order (newest first), `limit` and the tag filters of
`get_events`:

```python
runs = db.get_events_with_detail("analysis", session_id=sid)
```

```r
runs <- db$get_events_with_detail("analysis", session_id = sid)
```

| PostgreSQL | Python | R |
|---|---|---|
| `uuid` | `str` | character |
| `text` | `str` | character |
| `integer`, `smallint` | `int` | integer |
| `bigint` | `int` | double |
| `numeric` | `decimal.Decimal`, with the stored digits | double |
| `double precision` | `float` | double |
| `boolean` | `bool` | logical |
| `timestamptz` | `datetime` with its zone | `POSIXct` |
| `date` | `datetime.date` | `Date` |
| `jsonb` | `dict` / `list`; a number with a fraction is a `Decimal` | JSON text (`jsonlite::fromJSON` parses it) |
| NULL | `None` | `NA` |

Three columns are text in every client so that nothing is lost in a double:
the `value` of a variable (the number with its exact digits, beside
`value_num`), `mtime_ns` of the scan memory, and the `applies_to` lists
(comma-separated).

Python keeps a `numeric` column exact. For arithmetic with floats convert
explicitly (`float(row["weight_g"])`), or ask for it in a frame:
`rows.to_frame(decimal_as_float=True)`. `to_frame()` gives whole-number
columns the nullable `Int64` type, so a NULL beside a large id does not turn
the column into floats.

Timestamps are instants in every client. Python returns them in the
session's time zone (the server's or the login's default; `time_zone=`
chooses one), R shows them in this computer's zone (`time_zone =` chooses
another).

## 6. What a write takes

A value is always bound as a parameter of the statement. Neither client
formats a value into SQL text, and the names that do go into the text
(tables, columns) are the package's own or are checked against a fixed list.

| Column type | Python | R |
|---|---|---|
| text, uuid | `str` (a `uuid.UUID` is accepted for an id) | character |
| whole number | `int` | a whole numeric |
| `numeric` | `int`, `float` or `Decimal` | numeric |
| `boolean` | `bool` | logical |
| `timestamptz` | a `datetime` **with its zone** | `POSIXct` |
| `date` | `datetime.date`, or text `YYYY-MM-DD` | `Date`, or text `YYYY-MM-DD` |
| `jsonb` | `dict` / `list`, or `JsonText(text)` | a named list, or `json_text(text)` |
| not given | `None` | `NULL` or `NA` |

- **Numbers keep their digits.** A float is sent as the shortest decimal
  that reads back as the same double, as the MATLAB class does: `71.9` is
  stored as `71.9`, not `71.900000000000006`, and a whole number as a whole
  number of any size (`72.0` as `72`, `2.0**53` as `9007199254740992`, not
  `9007199254740992.0`), in a column as inside a JSON value. A numpy or
  pandas `float32`, also in a DataFrame column, is stored as the shortest
  decimal that reads back as that `float32` (`71.9`). A Python `Decimal` is stored digit for digit
  (`Decimal("71.900")` as `71.900`). NaN means "not given"; an infinite
  number is refused (`nonFiniteValue`). R works out the digits itself from
  the double's exact expansion and decides which text reads back by exact
  decimal arithmetic, never with `as.numeric()`, which is not correctly
  rounded, nor with `sprintf()`, which is not exact on every platform (on
  Windows); a shorter decimal that lies exactly half-way between two doubles
  is not used (`1e23` is one: the double is written
  `9.999999999999999e+22`, the same number), and the next length is.
  An `integer64` (bit64) keeps every digit, in a column as inside a JSON
  value.
- **Times are instants.** They are sent with microseconds and their UTC
  offset. Python refuses a `datetime` without a time zone (`unzonedTime`)
  rather than guessing one, also inside a JSON value, and a numpy
  `datetime64`, which names no zone: use `datetime.now().astimezone()` or
  give a `tzinfo`. (The MATLAB class refuses an unzoned datetime too; an R
  `POSIXct` is always an instant, and a `POSIXlt` is taken as the `POSIXct`
  it stands for.) Text is not accepted for a timestamp.
- **A column named by the caller is held to its kind.** The overrides of a
  correction (`event_overrides`, `detail_overrides`, `overrides`) and the
  `detail` and `outputs` of `record_event` name columns. There, too, a
  column whose name ends in `_at` takes a date-time and never text, and the
  whole-number columns (`n_channels`, `trials_completed`, `size_bytes`,
  `storage_root_id`, `form_version`) take a whole number: PostgreSQL would
  read the text in the session's time zone and round `64.5` to `65` without
  a word. Anything else is `invalidValue`, before a statement is sent. The
  MATLAB class holds them to the same rule (`pColumnValue`).
- **JSON.** A dict or list (Python) or a named list (R) is encoded by the
  client, numbers with every digit. `JsonText` / `json_text` sends JSON text
  as written, like `CarasLabDB.jsonText`: use it for a document read from a
  file. In R a named list is a JSON object and an unnamed one an array; a
  vector of length one is a scalar (`I(x)` makes it an array). An empty
  `list()` given for a JSON column is the empty object `{}` (the schema's
  JSON columns hold objects), not "not given"; inside a document it is `[]`,
  and `setNames(list(), character())` is `{}` there.
- **Not given** means the column is left out of the INSERT, so the database
  default or NULL applies. To set a column to NULL in a correction, give
  `None` / `NA` in the overrides; in an update use `clear=`. An R
  `TRUE` / `FALSE` argument given as `NULL` or `NA` takes its default
  (`active_only = NA` reads the active views, `carry_inputs = NA` carries
  the inputs), never `FALSE`.
- **An edit in place can be made conditional.** Every `update_*` method and
  `set_protocol_species_limit` take `expect` (Python a dict, R a named list):
  column name to the value you loaded for it. The row is written only if each
  still holds that value, decided by the database in the `UPDATE` itself;
  otherwise `rowChanged`, naming what each column holds now, and nothing is
  written. `None` / `NA` expects NULL (in R, `list(notes = NULL)` keeps the
  name, `x$notes <- NULL` removes it). A column not named is not compared; a
  name that is not a column of the table is `invalidValue`.
  `expect={"approved_n": None}` (R `list(approved_n = NA)`) adds an approved
  number only if there is none.

## 7. Corrections, retraction, records that can be sent twice

These are the MATLAB class's workflows, unchanged:

- `supersede_event` / `supersede_artifact`, and `supersedes=` on an
  `add_*_event` method or `add_artifact`, insert a superseding row in one
  transaction. Every column not overridden is carried forward exactly: the
  database copies it (`lab.fn_supersede_event`,
  `lab.fn_supersede_artifact`; [architecture.md](architecture.md) section 5),
  so it never passes through a float or a date-time of the client. The correction takes over the input edges
  (`carry_inputs`), re-points the files the event produced, and carries the
  current tags (a retired tag is skipped with the warning
  `retiredTagsNotCarried`); the database carries the variables.
- `retract_event` / `retract_artifact` need a reason and go through
  `lab.fn_retract`.
- `record_event` writes an event, its inputs and its output files once,
  keyed by an id and a digest the caller mints. It checks its arguments and
  makes one call of the server function `lab.fn_record_event`
  ([architecture.md](architecture.md) section 5), which holds the rules: the
  record travels as one JSON text with every number's digits (a `Decimal`, a
  large integer, a bit64 `integer64`) and `JsonText` / `json_text` as
  written. Sending it again is `"existing"` (and says again what the first
  send left out: `skipped_inputs`, `skipped_replaces`); another record under
  the id is `idConflict` (SQLSTATE `CLB01`), a record the database finds not
  valid `invalidValue` (`CLB02`, the database's reasons in the message). An
  output already registered with the same bytes at the same path keeps the
  file's active row; one whose rows are all withdrawn is refused
  (`fileWithdrawn`, `CLB04`). With `work_key` (the name of the work itself,
  the same from every program that records that work: 1 to 200 printable
  ASCII characters without a space, checked before anything is sent), a
  record under a new id whose work an event of its type records already is a
  second record of the same work: nothing is written, the outcome is
  `"same_work"`, `event_id` is that event's version in force, and
  `output_ids` has `None` (R: `NA`) for a file no active row describes. A
  work whose event was retracted, or a `session_id` or `subject_id` that is
  not that event's, is `workConflict` (`CLB14`), with what a person does in
  the message. Any other database error reaches the caller
  unwrapped. Paths are compared as the database writes them
  (`lab.fn_normalized_path`), here and in `record_artifact_move`,
  `record_artifact_copy` and the `relative_path` filter of `get_artifacts` /
  `get_sessions`.
- `record_artifact_move`, `record_artifact_copy` (both carry the file's
  current tags and variables onto its row at the new place, overwriting
  nothing there, and return `tags_carried`, `variables_carried` and
  `not_carried`), `mark_artifact_copy`, `get_artifact_copies`,
  `add_artifact_disposition`,
  `add_artifact_verification`, `add_husbandry_batch` (a list of dicts or a
  DataFrame in Python, a data frame in R) and the scan-directory methods
  work as in MATLAB. With `event_ids`, one uuid per row, a husbandry sheet
  whose answer was lost can be sent again: it is stored once, and another
  sheet under those ids is refused (`idConflict`).

Every write of more than one statement is one transaction: it commits whole
or not at all.

**Errors.** What the client itself refuses carries the MATLAB identifier
without its `CarasLabDB:` prefix:

```python
from caraslabdb import CarasLabDBError
try:
    db.get_event_detail(event_id=eid)
except CarasLabDBError as error:
    if error.identifier == "eventNotFound": ...
```

```r
tryCatch(db$get_event_detail(event_id = eid),
         CarasLabDB_eventNotFound = function(e) NULL)
```

What the database refuses — a constraint, a trigger, a missing privilege —
is not wrapped: it reaches the caller as the driver's error (`psycopg.Error`
in Python, an ordinary R error) with the database's own message. The
exceptions are the refusals the server gives a code of its own, which carry
an identifier in all three clients. One of them any write of a colony record
can meet: `colonyInMasterLog`, while colony records are entered in the lab's
master log (`get_colony_entry()` is then `"master_log"`, and `"database"` once
the lab has cut over); its message says what was not written and what to do.
`next_pup_ids(n)` gives the subject ids the next pups get. Warnings
are `CarasLabDBWarning` (Python) and conditions of class
`CarasLabDBWarning` / `CarasLabDB_<identifier>` (R).

## 8. What differs from the MATLAB class

| | MATLAB | Python | R |
|---|---|---|---|
| Values in SQL | formatted by `sqlLiteral` | bound parameters; no `sql_literal` | bound parameters; no `sql_literal` |
| `run_query`, `run_command`, `run_read_only_query` | SQL text | SQL text and `params` (`%s`) | SQL text and `params` (`$1`) |
| A time without a zone | refused (`unzonedTime`) | refused (`unzonedTime`) | cannot occur |
| Session time zone | set to the workstation's | left as it is; `time_zone=` | UTC, shown in this computer's zone; `time_zone =` |
| `numeric` and `jsonb` columns read | as the Database Toolbox returns them | `Decimal`; parsed JSON | double; JSON text |
| Several outputs (`setTag`, `addArtifactFromFile`) | `[id, changed] = ...` | one dict | one list |
| `recordEvent`, `recordArtifactMove`, `recordArtifactCopy`, `canEditScanDirectories` result | struct (`out.EventId`) | dict (`out["event_id"]`) | list (`out$event_id`) |
| `addHusbandryBatch` input | table | list of dicts or DataFrame | data frame |
| `normalizeTag`, `displayTag`, `normalizeVariableName` | arrays | one value | vectors |
| Progress while hashing a file | `ProgressFcn=` | `progress=` | none |
| A connection handed over | Database Toolbox connection | psycopg, in autocommit mode | DBI, not inside a transaction |
| Two result columns of one name (`run_query`) | as the Database Toolbox returns them | refused (`duplicateColumns`) | as DBI returns them |

`run_read_only_query` refuses a text that holds several commands in both
clients (the statement is sent as one prepared statement), which the MATLAB
class documents as a limit of its own guard.

## 9. Tests, and what has been checked

- `python tests/check_clients.py` — the three clients have the same methods,
  arguments, defaults and constructor options (no database).
- `python/tests/` — pytest. `test_values.py` needs no database;
  `test_client.py` runs every method against a scratch database named by
  `CARASLABDB_TEST_DB` (with the server repository's `schema.sql` and `grants.sql` applied, as a
  superuser: one test creates a throw-away login in `lab_rw`):

  ```sh
  createdb lab_pyclient
  psql -X -q -v ON_ERROR_STOP=1 -d lab_pyclient -f "$CARASLABDB_SERVER_DIR/design_docs/schema.sql" -f "$CARASLABDB_SERVER_DIR/design_docs/grants.sql"
  CARASLABDB_TEST_DB=lab_pyclient python -m pytest python/tests
  ```
- `r/caraslabdb/tests/` — testthat, the same split and the same
  environment variable:

  ```sh
  createdb lab_rclient
  psql -X -q -v ON_ERROR_STOP=1 -d lab_rclient -f "$CARASLABDB_SERVER_DIR/design_docs/schema.sql" -f "$CARASLABDB_SERVER_DIR/design_docs/grants.sql"
  R CMD INSTALL r/caraslabdb
  CARASLABDB_TEST_DB=lab_rclient Rscript tests/run_r_client_tests.R
  ```

`CARASLABDB_SERVER_DIR` names a checkout of the server repository ([CarasLabDB](https://github.com/dstolz/CarasLabDB)); the default is a folder `CarasLabDB` beside this repository. The two SQL files are a test input only: nothing that ships reads them.

CI (`.github/workflows/tests.yml`) runs the Python tests on PostgreSQL 14 to
17 and the R tests with RPostgres on PostgreSQL 16, on Linux. The tests
check that values are stored exactly (`weight_g::text`, timestamps to the
microsecond, JSON text), that a correction carries them exactly, that every
multi-statement write is all or nothing, and that the database's refusals
reach the caller.

Not checked anywhere yet: either client on Windows or macOS. The part that
depends on the operating system is `add_artifact_from_file` (how a path is
made relative to the storage root's mount: letter case is ignored on Windows
and macOS, as in the MATLAB class, and counts on Linux; on both the relative
path is spelled as on disk, on macOS by `_disk_spelling` / `disk_spelling`).
On a Windows workstation or a Mac,
register the first few files this way and compare the `relative_path` and
the checksum (`certutil -hashfile <file> SHA256`; `shasum -a 256 <file>` on
a Mac) with what you expect, as
the MATLAB class's help asks for its own method.

---

## 10. Storage roots and the browser

Two parts of the Python package are for a program with windows. Neither is in
the MATLAB class or the R package, and neither adds a method to the client:
they use the methods above.

**Storage roots (`caraslabdb.roots`).** The database stores a file as a
storage root and a path below it; the root's folder differs from computer to
computer. `Roots` keeps that mapping for Python programs, in one file of the
computer: `python/roots.json` in the client folder (the folder the MATLAB
package uses: `CARASLABDB_CLIENT_DIR`, else the platform's place for a user's
application data; `roots.client_folder()`).

```python
from caraslabdb.roots import Roots

roots = Roots.load()                              # no file: no roots
roots.set("nas-main", "/mnt/nas-main")            # refused when the folder is another root's
roots.save()                                      # whole, or not at all
path = roots.resolve("nas-main", "SUBJ-ID-0123/s1/s1_extract.mat")   # None: not mapped here
name, relative_path = roots.locate(path)          # None: under no mapped root
ok, why = roots.check_marker("nas-main")
```

- A root's folder may hold the marker `.caraslabdb-root.json`, `{"name":
  "<root>"}` (the server's `design_docs/nas-import.md`, section 3.1). A folder
  whose marker names another root is never used as this one (`set` raises
  `rootMarkerMismatch`, `locate` gives None); a folder with no marker is
  taken, and `set` and `check_marker` say that nothing confirms it.
- `locate` gives the longest matching root and a path with forward slashes.
  On Windows and macOS the match ignores letter case and each part is
  spelled as it is on disk; on Linux case counts.
- A file that is not a `caraslabdb-python-roots/1` mapping is
  `rootsFileDamaged`, never read as empty. A path of this computer is written
  to this file only.

**The browser (`caraslabdb.gui`).** A table of rows of the database in a
window, for a program to show: filtered, sorted, chosen from. The program
says what the rows and columns are; the package knows no program. It needs
the extra and a Qt binding of the program's choice:

```sh
pip install "caraslabdb[gui]" PyQt5        # or PyQt6, PySide2, PySide6 (through qtpy)
```

```python
from caraslabdb import CarasLabDB
from caraslabdb.gui import Action, Browser, BrowserSpec, Column, Problem, TagEditing
from caraslabdb.roots import Roots

roots = Roots.load()

def sessions(db):                                  # runs off the window's thread
    names = {r["root_id"]: r["name"] for r in db.get_storage_roots()}
    return [dict(s, root=names[s["storage_root_id"]]) for s in db.get_sessions()]

def folder_here(row):                              # a lazy cell: only for rows in view
    path = roots.resolve(row["root"], row["relative_path"])
    if path is None:
        return Problem(f"storage root {row['root']} is not mapped on this computer")
    return str(path)

spec = BrowserSpec(
    app="session_browser",                         # names the layout kept on this computer
    title="Sessions",
    source=sessions,
    columns=[Column("subject_id", "Subject"), Column("label", "Session"),
             Column("started_at", "Started"),
             Column("folder", "Folder on this computer", lazy=folder_here)],
    actions=[Action("open", "Open", run=lambda rows: print(rows[0]["label"]), default=True)],
    tags=TagEditing("session", "session_id"),      # the rows' tags can be changed
    row_key="session_id")

chosen = Browser(spec, connect=CarasLabDB).run()   # the rows Open was done with; [] when closed
```

`examples/caraslabdb_browser_demo.py` is a complete program. What the package
keeps to, whatever the program:

| | |
|---|---|
| Reading | Through the client's methods, in the program's `source`. No SQL and no table name is in `caraslabdb.gui` or `caraslabdb.roots` |
| Writing | Tags only, and only with `tags=`: through `add_tag`, `remove_tag` and `set_tag`, one row at a time. The database decides; a refusal is shown with its own words and the other rows are still done. At most 200 rows at once |
| The window's thread | Never waits for the database. `source`, `connect` and lazy cells run in worker threads; a closed window takes no late answer; an error of a function the program gave is said in the status line and never raised into the program |
| A value that is not known | Shown as `...` while it is found out and as `not known: <reason>` (a `Problem`); never as 0 or as an empty answer |
| Numbers and times | As the database holds them: a `Decimal` with every digit, a time with the offset it came with. Comparisons in filters and sorting are exact: a `Decimal`, an `int` and a `float` are compared as decimals, so the float `71.9` is not the decimal `71.9` |
| Text | Matched whatever the case of A-Z; no other letter is folded |
| Rows with no value | Sorted last, whichever way the column is sorted |
| The layout | Columns shown, their order and width, the sort and the conditions on columns, per `app`, in `python/gui/<app>.json` of the client folder (`caraslabdb-python-browser/1`). A file that cannot be read is left alone and said |
| Help | A Help button and F1 in each window open the client's wiki (`caraslabdb.gui.help`; `help.settings(enabled=False)` on a computer without internet access) |

`BrowserWidget` is the same browser as a widget, for a window of the
program's own (`shutdown()` when it is done with). The parts without a window
(`caraslabdb.gui.model`, `state`, `help`, `tagmodel`) import no Qt, and
neither does `import caraslabdb`.

Tests: `python/tests/test_roots.py`, `test_gui_model.py`, `test_gui_browser.py`
and `test_gui_tags.py` run without a display (`QT_QPA_PLATFORM=offscreen`,
which they set themselves) and without a database, except one test of tag
editing through the real client. CI runs them under PyQt5 and under PySide6,
on Linux. Not run on Windows or macOS: there the per-user folder and the
letter-case rules are checked through the pure functions only
(`roots.folder_for`, `Roots(platform=...)`), and no window was opened.
