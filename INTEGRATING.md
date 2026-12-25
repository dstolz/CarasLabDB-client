# Connecting a program to the lab database

For a person or a coding agent who makes a program (an acquisition toolbox,
an analysis pipeline, a script collection) record to, or read from, the lab
database. Work through the steps in order. `docs/architecture.md` says why
things are as they are.

## Read this first: which repository is which

| Repository | What it is | In your program |
|---|---|---|
| **CarasLabDB-client** (this one) | The client: MATLAB, Python, R | **A submodule at `external/CarasLabDB-client`** |
| CarasLabDB | The server: schema, web pages, administration | **Never.** Not a submodule, not a path, not a copy, not a folder you look for |
| CarasLabDB-app | A desktop app for people | Never |

If you were told to "add CarasLabDB" to a program, this repository is what is
meant. If the program already has the server repository as a submodule, or code
that looks for a `CarasLabDB` folder or `CARASLABDB_DIR`, remove that first.

Rules that hold everywhere:

1. **The program works without the database.** Server off, submodule missing,
   no toolbox: everything else behaves as before. Recording never raises an
   error into the program, never opens a dialog and never makes a person wait.
2. **One door.** One class or package of the program calls the client. Nothing
   else in the program names it.
3. **No SQL, no table names, no connection code** in the program.
4. **Nothing is guessed.** A subject, person or project is never created to
   make a record go through. A checksum is computed from the file. A time
   carries its zone.
5. **Never edit files under `external/CarasLabDB-client`.** Something missing
   is added by a pull request to the client repository, in a form any program
   could use and without naming yours; then the submodule is moved forward.

## MATLAB programs

Recording needs MATLAB R2024b or later with Database Toolbox. A program that
supports older releases keeps doing so: there, its door says why the database
is off.

### Step 1: add the submodule

```sh
git submodule add https://github.com/dstolz/CarasLabDB-client.git external/CarasLabDB-client
```

Use this path and this https address (not ssh: CI and other people's clones
have no key). In GitHub Actions, `actions/checkout` needs
`submodules: true` (`recursive` if the program's own submodules have some).
Say in the program's README that a clone needs `--recurse-submodules`.

### Step 2: load it, in one function

```matlab
function [ok, why] = available()
%AVAILABLE Whether the lab database client can be used here; WHY is one sentence for a person.
persistent known reason
if isempty(known)
    root = fileparts(fileparts(mfilename("fullpath")));     % adjust to where this file is
    folder = fullfile(root, "external", "CarasLabDB-client");
    if isfile(fullfile(folder, "useLabClient.m"))
        addpath(folder);
        [known, reason] = useLabClient(10);                 % the interface version you wrote for
    else
        known = false;
        reason = "The lab database client is missing: run git submodule update --init.";
    end
end
ok = known;
why = reason;
end
```

**Never put the submodule on the path with `genpath`.** If the program's
startup does `addpath(genpath(root))`, leave `external/CarasLabDB-client` out
of it. `useLabClient` adds the right folder, and only if no other program in
this MATLAB has loaded a client already: two copies on one path would be mixed
file by file.

### Step 3: register the program

```matlab
labclient.Sync.registerTool("my_program")                    % lower case: a-z, 0-9, _
```

The name is the program's outbox folder and is in every record it writes.
Choose it once. A program whose records are about dataset folders, each with
a session file of the program's own, passes three hooks
(`help labclient.Sync.registerTool`); without them such a record waits, unsent.

### Step 4: record

A record is built, sealed and put in the outbox. That writes one small file on
this computer and contacts no server. A timer sends it later.

```matlab
if ~labclient.Sync.enabled(); return; end         % a person turned the database off here, or never set it up
try
    eventId = labclient.Bundles.newId();          % once per event: keep it with the data
    out = labclient.Bundles.item(resultFile, Role="derived", Format="mat");
    out.sha256 = labclient.Hasher.hashNow(out);   % a large file: leave it out, the timer works it out later
    b = labclient.Bundles.event(Tool="my_program", ...
        EventId=eventId, EventType="analysis", SubjectId="SUBJ-ID-0421", ...
        OccurredAt=labclient.Bundles.now(), ...
        Detail=struct("pipeline_name", "my_program/spectrum", ...
                      "code_version", commitHash, "status", "succeeded"), ...
        Outputs=out);
    labclient.Outbox.put(labclient.Bundles.seal(b));
catch ME
    warning("my_program:labdb", "Not recorded in the lab database: %s", ME.message);
end
```

| What happened | `EventType` | `Detail` |
|---|---|---|
| A recording was made (needs a dataset folder, below) | `recording` | acquisition system, modality, sample rate, channels, duration |
| A behavior session was run | `behavior` | task, paradigm, trials completed |
| Data were analyzed | `analysis` | pipeline name, code version, parameters, status |
| An animal was weighed or watered | `husbandry` | measure, weight in g, water in ml |

Record once per thing a person would call one event, when it is finished.
Not per autosave, per click or per plotted figure. Data from a test mode or a
simulation is never recorded.

- **The time.** `OccurredAt` is when it happened, as the data say it (the
  recording's own start time), not when the program got round to recording it,
  and always with its time zone: `labclient.Bundles.timeText(t)` of a zoned
  datetime. A time without one is refused, in a record and by `CarasLabDB`
  alike (`datetime(..., TimeZone="America/New_York")`, or `TimeZone="local"`).
- **A recording belongs to a session.** A session comes from a dataset folder:
  a recording is given as a record of its folder (`Dataset=`, by a program
  registered with the three hooks of step 3), never with `SubjectId=` alone,
  which is for a record of no dataset (a behavior session, an analysis, a
  weighing). A recording with no session is refused by the database, and by
  `labclient.FakeBackend`. One folder is one session, so recordings of
  different animals need folders of their own. A new session's subject is
  the one the folder's session file names, else `subject_folder_id` of
  `Dataset=`.
- **A file another program recorded already.** A recording or behavior record
  whose raw files are byte for byte those of an event in the database is filed
  as a copy of that event, when it agrees with it: the same time, and the same
  value of every `Detail` column both give. When it does not, it is held with
  both values and a person decides in the Database window. So give what the
  file itself says, and leave out what the program does not know.
- **The id.** Mint it once (`labclient.Bundles.newId`), keep it with the data,
  use it again for the same event. Sending a record twice writes it once.
- **A file written again** is a new file that replaces the earlier one
  (`Replaces=` on the item), never an edit of the record.
- **Inputs.** Name the files the event was made from
  (`Inputs=`, each a `labclient.Bundles.item`), so that a result leads back to
  its raw data. Give each one its `artifact_id`, when the program recorded the
  file itself and kept the id, or its `sha256`. An input with neither cannot be
  found in the database: it is only listed in the event's attributes
  (`unresolved_inputs`) and links to nothing.
- **A file that grows or is rewritten** (a log, a notes file) is not an output of
  several events: the same path would be registered again with other contents.
  Record it once, when it is final, or with `Replaces=`.
- **Files.** Name the files the program wrote. One that lies under no storage
  root of the lab holds the record, with the reason, until a person sorts it
  out.
- **A file's id.** An item needs none: the database gives the file one, in
  an event record, in a `labclient.Bundles.files` record and in a record
  that turns out to be a copy alike, and a record sent again finds the file
  by its place and its bytes. Give an item an id
  (`ArtifactId=labclient.Bundles.newId()`) and keep it when the program will
  name that file later: as an input's `artifact_id`, or as the `Replaces=`
  of the file saved in its place.
- **File and folder names.** The database takes only printable ASCII in a
  name, none of `< > : " | ? *`, and no name that ends in a period or a
  space (`REV-1.` as a folder: Windows drops the period, so it would be the
  same folder as `REV-1`). A record that names such a file is kept and held
  with that reason, never sent and never renamed: the file is renamed by a
  person, and recorded again.
- **Numbers.** A number in `Detail` or `Attributes` is stored with every
  digit it has (`2/3` as `0.6666666666666666`). Give a value read from a
  JSON file as its text (`parameters_json`), which is stored as written.

### Step 5: send, and stay out of the way

```matlab
labclient.Sync.start(Parent=fig, IfEnabled=true)   % once, when the program's window opens

busy = labclient.Sync.suspend();                   % before acquiring or running: the timer sends nothing
% ... the run ...
clear busy                                         % the timer goes on
labclient.Sync.flush(Budget=10);                   % optional, after a run: send now, 10 s at most
```

Nothing may be sent while hardware is being driven or a timing-critical run is
going. Keep `busy` in the function or object that owns the run, so that it is
cleared when the run ends, also by an error. `flush` sends at once, whatever is
suspended: never call it during a run.

### Step 6: let a person see it

`labclient.Lamp` is a small status light for the window, and
`labclient.Panel.open` the settings window: server, login, password, storage
roots, waiting records. Add them to the program's window and menu. Do not
write settings, password or outbox windows of your own; the server, login and
password are set once per computer for all programs.

Nor a window that creates subjects: `labclient.Panel` has one (*Assign
subjects...*). Until the lab has cut over from its master log, new animals are
entered there and the database refuses them here
(`CarasLabDB:colonyInMasterLog`); that window then says so and offers only the
subjects there are. The record stays held, and is released once the animal
has arrived with the next copy of the master log. Nothing else a program
records is affected.

### Step 7: read (only if the program needs it)

```matlab
b = labclient.DB.connect(MaxWait=2);     % [] when off or out of reach; never an error
if ~isempty(b)
    T = b.subjects(struct());            % see help labclient.Backend for what can be read
end
T = labclient.SubjectCache.status(ids);  % weights and baselines kept on this computer, no network
```

Keep working when the answer is `[]`. What is read is for showing and finding;
an analysis result must not depend on whether the server answered.

A program that reads a registered file asks the client for a path, and reads
from it (needs `useLabClient(13)`):

```matlab
[p, info] = labclient.FileCache.pathOf(row);   % row: a row of getArtifacts, or an artifact id
if p ~= "", x = readmatrix(p); end             % info.Where: "cache", "nas" or "none"
v = labclient.FileCache.load(row, @loadSession);   % a loaded value kept in memory
```

`p` is the local copy when there is one, else the path on the storage root,
and `""` when neither. It must work the same with the cache off: the cache
is only faster. Given a row or an id, the one error `pathOf` raises is
`labclient:FileCache:Mismatch`: the file on the storage root is not the bytes
the database describes. Do not analyse it. `load` raises it too, and
`labclient:FileCache:NotAvailable` when the file can be read from nowhere.

### Step 8: test without a server

```matlab
prefs  = labclient.Prefs.useTemporary();            % nothing of this computer's settings is touched
folder = labclient.DB.useTemporary();
vault  = labclient.Secrets.useFake();
manual = labclient.Sync.useManual();
fake   = labclient.FakeBackend();                   % refuses what the real database refuses
stand  = labclient.DB.useBackend(@() fake);
```

Clear them in reverse order when the test ends. The fake needs settings that
say the database is on (`labclient.Settings.save` with `Enabled=true`, a
server, a login and a storage root) and the rows a record names
(`tests/matlab/GuideTests.m` here is a complete small example). Cover at least: a record goes to the outbox and
is sent once; the server out of reach costs nothing and loses nothing; **the
program's own results are the same with and without the client**; a missing
submodule turns recording off with a sentence; **an analysis sent after its
recording has an input edge to it** (`fake.Inputs`). Tests never use the lab's real
server, and never a person's settings.

### Step 9: check, and keep checking

```sh
python external/CarasLabDB-client/tools/check_integration.py .
```

It needs Python 3 and nothing else, and reads the files git tracks (`git add` new
ones first). It fails when the program has crossed one of the lines above, or calls
something its pinned client does not have. Add it to the program's CI or test
runner.

### Step 10: tell the next agent

Copy this block into the program's `CLAUDE.md` (or `AGENTS.md`), with the two
names filled in:

```markdown
## Lab database

This program records to the lab database through the submodule
`external/CarasLabDB-client` (https://github.com/dstolz/CarasLabDB-client).
Before changing anything about it, read `external/CarasLabDB-client/INTEGRATING.md`.

- The server repository `CarasLabDB` is never used here: not as a submodule,
  not as a path, not as a copy, not as a folder to look for. Do not add it.
- All calls to the client are in <THE DOOR>. Its name in the database is
  `<tool name>`. No other code here names `labclient`.
- No SQL, table names or connection code in this repository.
- Recording never raises an error, opens a dialog or waits for the server, and
  nothing is sent while a run or an acquisition is going.
- Never edit files under `external/CarasLabDB-client`. A missing feature is a
  pull request there; then move the submodule.
- Run `python external/CarasLabDB-client/tools/check_integration.py .` before
  you finish.
- The door, the lamp, the menu entry, the wording and the records follow
  "One shape for every program" in `INTEGRATING.md`, so every lab program
  looks and reads alike.
```

## One shape for every program

A person uses several of the lab's programs, and an agent works in several of
their repositories. The database must look the same in each: the same
functions in the door, the same light in the same corner, the same words, the
same kind of record. Follow this section in new code. A program written
before it moves toward it when its door is next changed; nothing is renamed
for its own sake. `check_integration.py` does not check this section.

### The door

One package or class, with these names. A program that needs fewer leaves
some out; it does not give one of them another name or another meaning.

| Name | What it does | Without the client |
|---|---|---|
| `available()` | `[ok, why]`. Loads the client (step 2) and registers the tool (step 3), once per MATLAB | `false`, and `why` is one sentence for a person |
| `start(Parent=fig)` | Starts the sender when the database is turned on here (`labclient.Sync.start`, `IfEnabled=true`) | Nothing |
| `suspend()` | Returns the object to hold while a run goes (`labclient.Sync.suspend`) | An object whose clearing does nothing |
| `flush(Budget=seconds)` | Sends now. Does nothing while `labclient.Sync.suspended()` | Nothing was sent, and it says so |
| `lamp(grid, Row=, Column=, Parent=)` | The client's lamp (`labclient.Lamp`) | A grey button in the same place, see below |
| `openWindow(Parent=fig)` | The Database window (`labclient.Panel.open`) | Says `why` |
| `openHelp(topic, Parent=fig)` | Opens the program's own "Lab database" page (`"page"`, the default), or the client's help on the lamp or the Database window (`"lamp"`, `"database_window"`: `labclient.Help.open`) | Opens the program's own page |
| `record<What>(...)` | One function per kind of event the program records. Returns whether a record was kept | `false` |
| `isolate()` | For tests: temporary settings, folder and vault, no sender, until its result is cleared (step 8) | An object whose clearing does nothing |

- Every one of them catches its own errors and never throws. The program calls
  them with no `if available` and no `try` around them.
- Whether to keep a record is the client's answer, `labclient.Sync.enabled()`.
  The program has no switch of its own for it.
- The tool's name is the repository's name in lower case, with `_` for any
  other character.
- What the door could not do goes to the program's own log, one line, never to
  a dialog: `Lab database: the <what> was not recorded (<reason>).`

### What a record says

- **The subject** is the id as the person typed or chose it where the work was
  done. It is never reformatted, completed or made canonical, and every record
  the program makes about that animal names it the same way: a recording and
  the analysis of it must reach the same subject.
- **The step** is `pipeline_name` `<tool>/<step>`; `code_version` is the
  commit, with `-dirty` when there were uncommitted changes; `status` is the
  outcome; `started_at` and `finished_at` are the run's own.
- **The person** is whoever did the work: the login and person set up on the
  computer where it was done. A record put in an outbox later, or on another
  computer, still names them.
- **The same record everywhere.** Everything in a record comes from what is
  kept with the result (a file beside it, the result itself), never from the
  computer that queues it. Then it has one digest wherever it is queued from.
  A path of this computer is no attribute.
- **Ids are kept with the data**: the event's id and each output's artifact
  id, in a file beside the outputs or in the result. They are what a later
  record needs to name this one.
- **A file written again.** Compare its SHA-256 with the version the program
  recorded before, not its time. The same bytes are the same file: the same
  artifact id, no `Replaces=`. Other bytes are a new file whose `Replaces=`
  is the id of the file that was there. The database registers a file's bytes
  once and keeps the first id, so an id minted for bytes it already has is an
  id it never has, and every later record that names it points at nothing
  (only an input that also has its `sha256` is still found, by its place and
  its bytes).
- **Work another program may record too** names itself. Some work is seen by
  two programs: the one that did it, and one that finds its files afterwards
  and records what it finds. Each mints an event id of its own, so only the
  work can say that the two records are one. Such a record carries a work
  key, `WorkKey=` of `labclient.Bundles.event` (`work_key=` of `record_event`
  in Python and R; needs `useLabClient(25)`):
  - The key is made of what the work itself wrote down, where every program
    that may record it can read it: an identifier of the run or the save and
    its time, from a log the work leaves beside its files. Never something
    only one program knows (an id it minted for its record), never a path or
    a name of one computer, never the time a program happened to look.
  - Every program builds it the same way, character for character: it is 1
    to 200 printable ASCII characters without a space
    (`labclient.Bundles.isWorkKey`), compared exactly. Begin it with a word
    for the kind of work, so that two kinds never share a key, and write a
    time as its text in the log, not converted.
  - A record of work that only this program can ever record carries none.
    One without a key is the record it always was.
  - The database keeps one event per work. The record that arrives second
    writes nothing and is sent like any other: its note, kept with the sent
    record, names the event the work is recorded as, and the inputs and
    files that event lacks follow as records of their own, added to that
    event. The two records are not compared, and the first stands.
  - A work whose event was retracted, or that the other record filed under
    another session or subject, is refused (`CarasLabDB:workConflict`) and
    the record fails with the database's reason. That is a person's to
    decide (correct that event, or discard this record): do not send it
    again under another key.
- **Not recorded:** a test mode, a preview, a simulation, an autosave.

### When it is recorded and sent

- The object that owns a run holds `suspend()` from its start to its end.
  The record is made when the run has ended, once.
- `flush` is called only after a run, by a script or a batch that has no
  window. A program with a window lets the timer send.
- A script with no window calls `start()` once it has put a record in the
  outbox, or `flush` when it ends. Otherwise nothing sends what it recorded.
- The program's page about the database says what becomes of work done while
  the database was off: whether it can be recorded afterwards, and how.

### What a person sees

- **The lamp** is at the right end of the status bar of every main window of
  the program, in a column 190 pixels wide. Making it starts the sender.
- **The menu entry** reads `Lab Database...` and opens the Database window. It
  is in the File menu; in a program with no File menu, in Help. Where the
  program has keyboard shortcuts it is Ctrl+Shift+D, listed with the others.
- **Without the client** the lamp's place holds a grey button,
  `Database: not available`, whose tooltip and click give `why`, and the menu
  entry stays and says the same. A missing submodule is always this sentence:
  `The lab database client is missing: run git submodule update --init.`
- **The local cache** is set in the Local cache window, opened from the
  Database window. A program has no cache window or cache settings of its
  own, never writes into the cache folder and never records a path inside it.
- **Help.** The client's windows have their own (Help, F1: the client's
  wiki, `labclient.Help`; needs `useLabClient(23)`). A program's own Help
  points to the program's own documentation, and has three entries about
  the database, each calling `openHelp`: `Lab Database Help` (`"page"`, the
  program's own "Lab database" page), `Help: the lamp` (`"lamp"`) and
  `Help: the Database window` (`"database_window"`).
- **Nothing else.** No window of the program's own for the server, the
  password, the storage roots or the waiting records. No dialog when a record
  is kept, held or refused: the lamp shows it, and the Database window is
  where a person acts on it.
- **The words** are the lamp's and the Database window's: the *lab database*,
  the *Database window*, a *record*, *kept* on this computer, *sent*, *held*,
  *needs you*. Do not use other words for these in the program's windows,
  messages or pages.

### What the program's pages say

One page, called "Lab database", with these sections in this order: what is
recorded; when it is sent; turning it on; records that need you; working
without the client; for developers (the door, the tool's name, the tests).

### Tests

The program's test runner holds `isolate()` for the whole run, so a test that
opens a window or runs an analysis cannot read a person's settings, put a
record in their outbox or start their sender. The tests of the door set up
the fake on top of it (step 8).

## Moving to a newer client

```sh
git -C external/CarasLabDB-client fetch origin
git -C external/CarasLabDB-client checkout origin/main
python external/CarasLabDB-client/tools/check_integration.py .
git add external/CarasLabDB-client
```

Run the program's tests, raise the number given to `useLabClient` only if the
program uses something newer, and commit the submodule alone. Two programs
used in one MATLAB share whichever client was loaded first, so keep programs
that are used together on the same commit.

The client's code also has a version, the last two digits of the year and a
capital letter (`CarasLabDB.ClientVersion`, "27A" first; `caraslabdb.__version__`
in Python, `client_version` in R). It says which client a computer has, for a
log or a report of a problem. A program decides nothing by it: what it asks
for is the interface version, the number given to `useLabClient`.

## Python and R programs

The packages are the client. They have no outbox: they need the server while
they run.

```sh
pip install ./external/CarasLabDB-client/python                        # from the submodule
pip install "caraslabdb @ git+https://github.com/dstolz/CarasLabDB-client.git@<commit>#subdirectory=python"
```

```r
remotes::install_local("external/CarasLabDB-client/r/caraslabdb")
remotes::install_github("dstolz/CarasLabDB-client", subdir = "r/caraslabdb")
```

`docs/python-r-clients.md` has the methods. A script that records an event uses
`record_event` with an id and a digest of its own, so running it again is
harmless.

### A window on the database (Python)

A Python program with windows can show rows of the database in the client's
browser, `caraslabdb.gui` (`docs/python-r-clients.md` §10). The rules of the
top of this page hold for it too:

1. **One door.** One module of the program imports `caraslabdb` and builds the
   `BrowserSpec`: the rows (a function of the client that calls its `get_*`
   methods), the columns, the actions. Nothing else in the program names the
   client, and the program holds no SQL.
2. **The program works without the database and without the extra.** Import
   `caraslabdb.gui` inside the function that opens the browser, and catch
   `ImportError` there: a program installed without `caraslabdb[gui]` says so
   and goes on. Give the browser `connect=` (a function that makes the
   client), not a client made beforehand: it is called off the window's
   thread, and when the server is out of reach the window says so and offers
   to try again. Make the client with `connect_timeout=` and
   `statement_timeout=`: a read that never returns keeps its worker thread,
   and the program's exit, waiting.
3. **Nothing is guessed.** A column whose value has to be found out (a file
   read, a second query) is a `lazy` column; when it cannot be found out it
   returns a `Problem` with the reason, never 0 and never an empty value.
   Where a file is on this computer is asked of `caraslabdb.roots`; a root
   that is not mapped here is a `Problem`, not a guessed path.
4. **The program's Qt binding stays.** The browser is written against `qtpy`
   and takes whichever of PyQt5, PyQt6, PySide2 and PySide6 the program uses.
5. **Tags are the only thing the window changes**, and only when the spec
   says `tags=`. Everything else a program records, it records as before.

The browser's words, keys and Help are the same in every program; a program
chooses its `app` name (which keeps the person's layout), its title, columns
and actions.

## MATLAB scripts at a desk

A script run by a person while the server is up can use the class directly:
`db = CarasLabDB(...)` from `matlab/` (`examples/carasLabDB_demo.m`). A
program that records during acquisition or analysis does not: it uses
`+labclient`, so that nothing waits and nothing is lost.

## Editing a record somebody else may have changed

A program that shows a record (a subject, a session, a project, a litter, a
protocol, a scan directory, ...) and saves what a person changed tells the
database what it showed: `Expect=` (MATLAB, a struct), `expect=` (Python, a
dict), `expect =` (R, a named list) on the `update*` methods and
`setProtocolSpeciesLimit`, column name to the value loaded.

```matlab
T = db.getSubjects(SubjectId="SUBJ-ID-0123");
db.updateSubject("SUBJ-ID-0123", Notes=typed, Expect=struct("notes", T.notes(1)));
```

- The database compares in the statement that writes, so no change between
  the read and the write is overwritten. When a column holds something else,
  `rowChanged` is raised, naming each such column and what it holds now, and
  nothing is written. Show both and let the person decide; do not send it
  again with the new value expected on their behalf.
- Name the columns the decision rested on, normally those being written. A
  column left out is not compared. "No value" is given as `missing`, `NaN`,
  `NaT` or `[]` (Python `None`, R `NA`).
- The names are the table's columns: `window_start_text` of
  `getScanDirectories` is `window_start`, and `limit_note` of
  `getProtocolUsage` is `note`.
- A time needs its zone. MATLAB reads a time back as this computer's local
  time without one: set `TimeZone="local"` on it first. A local time in the
  hour that repeats when clocks go back may then be refused as changed.
- Adding the first approved number of a species is
  `Expect=struct("approved_n", missing)`: it raises `rowChanged` when
  somebody else added one first.

## When something is in the way

| What you see | What it means |
|---|---|
| `useLabClient` names two folders | Another program loaded an older client in this MATLAB. Update that program's submodule or use a second MATLAB |
| A record is *held* | It needs a person: an unknown subject, a file outside the storage roots, another login, input files that have not come in for 14 days. The reason is in the Database window. Do not work around it in code |
| A file is *unreadable* in the Database window | It was cut short or damaged and is no record any more: nothing sends it. Look at it (Details), record the work again if it was not sent, then discard it |
| The client lacks a field, an event type or a method you need | Say so and stop there. It is a change to the client, and perhaps to the server, that the lab decides on. Do not put the data into `notes` or `attributes` to get past it |
| The server refuses something | Its message says why. Fix what makes the record |
| A record is *failed* with "the work is recorded already as event ..., and this record cannot join it" | Another program recorded that work first, and its event was retracted or is of another session or subject (`CarasLabDB:workConflict`). A person compares the two, then corrects that event or discards this record. Do not change the key to get past it |
