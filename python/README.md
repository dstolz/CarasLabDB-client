# caraslabdb — Python client for the Caras Lab metadata database

Read and write the lab's PostgreSQL schema (`lab`) from Python with the
methods of the MATLAB class `@CarasLabDB`, under `snake_case` names:

```python
from datetime import datetime
from caraslabdb import CarasLabDB

db = CarasLabDB(host="nas-main.lab", dbname="lab", user="jdoe")   # password from ~/.pgpass
session = db.add_session(subject_id="SUBJ-ID-0421", label="2026-07-02_pen1",
                         storage_root_id=1, relative_path="SUBJ-ID-0421/2026-07-02_pen1")
event = db.add_recording_event(subject_id="SUBJ-ID-0421", session_id=session,
                               occurred_at=datetime.now().astimezone(),
                               sample_rate_hz=30000, n_channels=64)
files = db.get_artifacts(subject_id="SUBJ-ID-0421", tags="stage:raw")    # a list of dicts
frame = files.to_frame()                                            # a pandas DataFrame
```

Install from a checkout of this repository with `pip install -e python`
(add `[pandas]` for `to_frame()`), or with
`pip install "caraslabdb @ git+https://github.com/dstolz/CarasLabDB-client.git#subdirectory=python"`. It needs Python 3.10 or later and
psycopg 3.

The guide — connecting, the naming rule, what a read returns and a write
takes, and what differs from the MATLAB class — is
[docs/python-r-clients.md](../docs/python-r-clients.md). A
script that walks through the main paths is
[examples/caraslabdb_demo.py](../examples/caraslabdb_demo.py).

For a program with windows there is a browser of the database's rows,
`caraslabdb.gui`, and `caraslabdb.roots`, which says where the storage roots
are on this computer. Install the extra and a Qt binding of your choice
(`pip install -e "python[gui]" PyQt5`, or PyQt6, PySide2, PySide6); section 10
of the guide describes both, and
[examples/caraslabdb_browser_demo.py](../examples/caraslabdb_browser_demo.py)
is a complete program. `import caraslabdb` imports no Qt.

Tests (`python/tests`): `python -m pytest python/tests` runs the ones that
need no database; set `CARASLABDB_TEST_DB` to a scratch database that has
`schema.sql` and `grants.sql` of the server repository ([CarasLabDB](https://github.com/dstolz/CarasLabDB)) applied to run the
rest (`CARASLABDB_SERVER_DIR` names that checkout; see `python/tests/conftest.py`).
