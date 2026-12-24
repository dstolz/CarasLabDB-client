# Scripts in MATLAB, Python and R

*Track: using the lab's programs.*

For a script run by a person while the server is up. These have no outbox: if
the server is unreachable, the call fails. A program that records during
acquisition or analysis uses `+labclient` instead
([Integrating a program](Integrating-a-Program)).

The MATLAB class `CarasLabDB`, the Python package `caraslabdb` and the R
package `caraslabdb` have the same methods. Python and R use the MATLAB names
in `snake_case`.

## Installing

```sh
pip install "caraslabdb @ git+https://github.com/dstolz/CarasLabDB-client.git#subdirectory=python"
```

```r
remotes::install_github("dstolz/CarasLabDB-client", subdir = "r/caraslabdb")
```

MATLAB: add the client's `matlab/` folder to the path (R2024b or later, with
Database Toolbox).

## Connecting

Use your own login, never a shared one.

```matlab
db = CarasLabDB(Username="jdoe", Password=pw, Server="dbhost.example", DatabaseName="lab");
```

```python
from caraslabdb import CarasLabDB

db = CarasLabDB(user="jdoe", password=pw, host="dbhost.example", dbname="lab")
```

```r
library(caraslabdb)
db <- CarasLabDB$new(user = "jdoe", password = pw, host = "dbhost.example", dbname = "lab")
```

In Python and R, a setting left out comes from the standard PostgreSQL
environment variables (`PGHOST`, `PGPORT`, `PGDATABASE`, `PGUSER`,
`PGPASSWORD`) and the password file, so a script need not contain a password.

## Reading

```matlab
T = db.getSubjects(SubjectId="SUBJ-ID-0123");
F = db.getArtifacts(SubjectId="SUBJ-ID-0123", Tags="stage:raw");
R = db.getEventsWithDetail("analysis", SubjectId="SUBJ-ID-0123");
```

```python
subjects = db.get_subjects(subject_id="SUBJ-ID-0123")
files = db.get_artifacts(subject_id="SUBJ-ID-0123", tags="stage:raw")
runs = db.get_events_with_detail("analysis", subject_id="SUBJ-ID-0123")
```

```r
subjects <- db$get_subjects(subject_id = "SUBJ-ID-0123")
files <- db$get_artifacts(subject_id = "SUBJ-ID-0123", tags = "stage:raw")
runs <- db$get_events_with_detail("analysis", subject_id = "SUBJ-ID-0123")
```

`get_*` reads show current rows by default (neither superseded nor retracted).
The last line gives the events of one type, newest first, each with the
columns of that type (an analysis run's pipeline name and status).

## Recording a weight

A time always carries its zone.

```matlab
T = table("SUBJ-ID-0123", 71.9, VariableNames=["subject_id", "weight_g"]);
ids = db.addHusbandryBatch(T, OccurredAt=datetime("now", "TimeZone", "local"));
```

```python
from datetime import datetime

ids = db.add_husbandry_batch([{"subject_id": "SUBJ-ID-0123", "weight_g": 71.9}],
                             occurred_at=datetime.now().astimezone())
```

```r
ids <- db$add_husbandry_batch(data.frame(subject_id = "SUBJ-ID-0123", weight_g = 71.9),
                              occurred_at = Sys.time())
```

## Correcting and retracting

Nothing is edited in place: a correction is a new row that supersedes the old
one, and a retraction withdraws a row with a reason.

```matlab
newId = db.supersedeEvent(ids(1), DetailOverrides=struct("weight_g", 72.4));
db.retractEvent(newId, "entered for the wrong animal");
```

```python
new_id = db.supersede_event(ids[0], detail_overrides={"weight_g": 72.4})
db.retract_event(new_id, "entered for the wrong animal")
```

```r
new_id <- db$supersede_event(ids[1], detail_overrides = list(weight_g = 72.4))
db$retract_event(new_id, "entered for the wrong animal")
```

## Saving an edit

Somebody else may change a record between your reading it and your saving it.
Say what you read, and the edit is written only if the record still holds it:

```matlab
T = db.getSubjects(SubjectId="SUBJ-ID-0123");
db.updateSubject("SUBJ-ID-0123", Notes="moved to rig 2", Expect=struct("notes", T.notes(1)));
```

```python
row = db.get_subjects(subject_id="SUBJ-ID-0123")[0]
db.update_subject("SUBJ-ID-0123", notes="moved to rig 2", expect={"notes": row["notes"]})
```

```r
row <- db$get_subjects(subject_id = "SUBJ-ID-0123")
db$update_subject("SUBJ-ID-0123", notes = "moved to rig 2", expect = list(notes = row$notes))
```

If it does not, the call fails with `rowChanged`, says what the record holds
now, and nothing is written. Read it again and decide.

## Before cut over

Until the lab has cut over from its master log, colony records (a new subject,
pairs, litters, protocols and their assignments, and some others) are refused
with `colonyInMasterLog`. Ask where they are entered:

```matlab
where = db.getColonyEntry();   % "database" or "master_log"
```

```python
where = db.get_colony_entry()
```

```r
where <- db$get_colony_entry()
```

See [new animals](Records-That-Need-You#new-animals-before-the-change-over).

## More

- Full reference:
  [`docs/python-r-clients.md`](https://github.com/dstolz/CarasLabDB-client/blob/main/docs/python-r-clients.md)
- Walkthroughs:
  [`examples/`](https://github.com/dstolz/CarasLabDB-client/tree/main/examples)
- What an event, artifact, tag or variable is: the
  [CarasLabDB wiki](https://github.com/dstolz/CarasLabDB/wiki)
