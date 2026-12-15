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
Choose it once. A program whose records are about dataset folders that keep a
session file passes three hooks (`help labclient.Sync.registerTool`).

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
| A recording was made | `recording` | acquisition system, modality, sample rate, channels, duration |
| A behavior session was run | `behavior` | task, paradigm, trials completed |
| Data were analyzed | `analysis` | pipeline name, code version, parameters, status |
| An animal was weighed or watered | `husbandry` | measure, weight in g, water in ml |

Record once per thing a person would call one event, when it is finished.
Not per autosave, per click or per plotted figure. Data from a test mode or a
simulation is never recorded.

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
```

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

## MATLAB scripts at a desk

A script run by a person while the server is up can use the class directly:
`db = CarasLabDB(...)` from `matlab/` (`examples/carasLabDB_demo.m`). A
program that records during acquisition or analysis does not: it uses
`+labclient`, so that nothing waits and nothing is lost.

## When something is in the way

| What you see | What it means |
|---|---|
| `useLabClient` names two folders | Another program loaded an older client in this MATLAB. Update that program's submodule or use a second MATLAB |
| A record is *held* | It needs a person: an unknown subject, a file outside the storage roots, another login. The reason is in the Database window. Do not work around it in code |
| The client lacks a field, an event type or a method you need | Say so and stop there. It is a change to the client, and perhaps to the server, that the lab decides on. Do not put the data into `notes` or `attributes` to get past it |
| The server refuses something | Its message says why. Fix what makes the record |
