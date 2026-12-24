# The database browser of Python programs

*Track: using the lab's programs.* For whoever writes the program, see
[For a program](#for-a-program).

A Python program that reads the lab database can show its rows in a window of
the client: a table you filter, sort and choose from. Which rows and columns
it has, and what can be done with the rows you choose, is the program's. How
the window behaves is the same in every program.

## What you can rely on

- It reads. The one thing it can change is tags, and only in a program that
  offers that ([Changing tags](#changing-tags)).
- The window never waits for the database. The rows are read in the
  background; when the server cannot be reached the window says so.
- A value that is not known says so. A cell shows `...` while its value is
  being found out and `not known:` with the reason when it could not be. It
  never shows 0 or an empty cell for something nobody found out.
- Values are shown as the database holds them: a number with every digit, a
  time with the zone it was stored with.
- The layout you leave (columns, their order and width, the sort, the
  conditions on columns) is kept on this computer, per program.

## The browser window

Type in the line at the top to filter: a row is shown when every word you
typed is in one of its columns shown. The case of A-Z does not matter. The
table follows a moment after you stop typing, and at once on Enter.

- Click a heading to sort by that column, and again to sort the other way.
  Shift+click sorts by it after the columns already sorted by. Rows without a
  value come last either way.
- Right-click a heading to put a condition on that column (it contains some
  text, it is a value, or it lies between two numbers, dates or times), to
  remove the condition, or to hide the column.
- The line below the table says how many rows are shown, when they were read
  and which conditions are in use. **Clear filters** shows every row again.
- When the rows could not be read the line says why, for example
  `Database not reachable`, and **Retry** reads them again.

The program's own buttons come first. The first of them is also what Enter
and a double click do, with the rows chosen. Then:

| Button | Key | What it does |
|---|---|---|
| **Refresh** | F5 | Reads the rows again. The rows you chose stay chosen |
| **Tags...** | Ctrl+T | Changes the tags of the rows chosen, in programs that offer it |
| **Columns...** | Ctrl+Shift+C | Chooses which columns are shown, and their order |
| **Help** | F1 | Opens this page |
| **Close** | Esc | Closes the window and keeps its layout |

Ctrl+F puts the cursor in the filter line, Ctrl+Shift+F puts a condition on
the column of the cell chosen, and Ctrl+? lists the keys. On macOS, Cmd takes
the place of Ctrl.

A column whose values take time to find out (a file that has to be read) is
filled in only for the rows in view, a few at a time. Sorting and filtering
use such a column's values as far as they are known.

## Changing tags

**Tags...** opens a window for the rows chosen, at most 200 at a time. It
lists each tag those rows carry and on how many of them, with the rule of the
tag's namespace as the database holds it.

- **Add to all** puts the tag chosen on the rows that lack it; **Remove**
  takes it off the rows that carry it.
- To put another tag on the rows, choose it in the box or type it, then
  **Add** (or Enter). The box offers the registered tags that fit this kind
  of row.
- The database decides. When it refuses a change for a row, the window shows
  its reason, and the other rows are still done.
- A tag is never corrected behind your back. When what you typed is no tag
  but a registered one is close, the window names it and **Use the tag
  offered** puts it in the box; nothing is changed until you press **Add**.
- A namespace with registered values only takes no new value from here. In
  one that takes new values, the window asks before a new tag is made.
- When the connection names no person, the window says so: a change is then
  recorded with the login only.

After a change the browser reads its rows again.

## Storage roots on this computer

The database stores a file as a storage root and a path below it. A Python
program finds the file on this computer through a mapping of root names to
folders, kept in the file `python/roots.json` of the client's folder
([Setting up a computer](Setting-Up-a-Computer)). A folder that carries
another root's marker is never used as this one, so a share mounted in
another place cannot be mistaken for it. MATLAB programs keep their own
mapping in the Database window; the two are set separately.

## For a program

A program describes its browser and the package shows it: the rows (a
function that reads through the client), the columns, the actions.

```python
from caraslabdb.gui import Action, Browser, BrowserSpec, Column

spec = BrowserSpec(
    app="session_browser", title="Sessions",
    source=lambda db: db.get_sessions(),
    columns=[Column("subject_id", "Subject"), Column("label", "Session")],
    actions=[Action("choose", "Choose", default=True)],
    row_key="session_id")
chosen = Browser(spec, connect=connect).run()
```

It needs the package's `gui` extra and the Qt binding the program already
uses. The rules, the whole description and what the package keeps to are in
[`docs/python-r-clients.md`](https://github.com/dstolz/CarasLabDB-client/blob/main/docs/python-r-clients.md#10-storage-roots-and-the-browser)
and
[`INTEGRATING.md`](https://github.com/dstolz/CarasLabDB-client/blob/main/INTEGRATING.md#a-window-on-the-database-python).
