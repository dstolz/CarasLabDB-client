# Recording, the lamp and the outbox

*Track: using the lab's programs.*

## What happens when a program records

1. When a run or an analysis step **ends**, the program makes one record: one
   event (a recording, a behavior session, an analysis, a weighing) with the
   files it read and the files it wrote.
2. The record is written as one small file into that program's **outbox** on
   this computer. No server is contacted, so this cannot fail because of the
   network.
3. A **timer** in MATLAB sends waiting records when the server answers within
   2 seconds. While a program is acquiring or running something
   timing-critical, the timer waits. The timer never opens a window.
4. The server writes the record once. If the same record arrives again, it
   answers "existing" and writes nothing. Work that two programs both record
   (one that did it, one that finds its files afterwards) is one event too:
   the record that arrives second is filed as the first one's event.

What is **not** recorded: a test mode, a preview, a simulation, an autosave.

## The lamp

Each program shows the lamp at the right end of its status bar. Clicking it
opens the [Database window](Setting-Up-a-Computer#the-database-window).

| Lamp | Colour | Meaning |
|---|---|---|
| `Database: off` | grey | Not set up, or turned off, on this computer |
| `Database: connected` | green | The connection is open |
| `Database: offline` | orange | The server is out of reach, or not tried yet. Programs keep working; records wait here |
| `Database: attention` | red | Something on this computer must be fixed: no password stored, the login refused, the client class or Database Toolbox missing. The tooltip says what |

While the database is on, the lamp adds what waits: `· 3 to send`, or
`· 2 need you` (shown red: held, failed or unreadable). The tooltip says why.

A grey button reading `Database: not available` is the program's own, shown
when it could not load the client; its tooltip gives the reason. A missing
submodule reads: *The lab database client is missing: run git submodule update
--init.*

While offline, the client tries again after a pause that grows with each
failure: 5 s, 10 s, and so on, up to 5 minutes.

## The words used

| Word | Meaning |
|---|---|
| lab database | The server's database |
| Database window | The one window for settings and waiting records |
| record | One event with its files, as the program made it |
| kept | Written to the outbox on this computer |
| sent | Delivered to the database |
| held | Waiting for a person |
| needs you | Held, failed or unreadable |

## Outbox states

Each program has its own outbox. The Database window lists the records not yet
sent (**State**, **Captured**, **What**, **Dataset**, **Note**, and the
program's name when several run in this MATLAB). Its title counts them, and
the sent ones.

| State | Meaning |
|---|---|
| `pending` | Waiting to be sent |
| `hashing` | A large file's checksum is still being worked out |
| `claimed` | Being sent by one MATLAB right now |
| `held` | Waiting for a person; the note says why |
| `failed` | The database refused it; the note gives its reason |
| `unreadable` | A damaged file that is no record any more |

Sent records stay on the computer as a log, and discarded ones stay marked
discarded; neither is listed. A MATLAB only looks at, counts and sends the
outboxes of the programs running in it. Two MATLABs running the same program
share its outbox safely.

A record that has to wait (for example, for input files that are not in the
database yet) steps aside so it holds no other record up.

## Sending now

**Send now** (Ctrl+R) sends what can be sent, for up to 30 seconds, and says
what came of it. Do not press it while a run is going.

## Large files

Every file is stored with its SHA-256 checksum. Small files are hashed at
once. Files above a size limit (256 MB by default) are hashed by a separate
process, so the program never waits for them; the record is sent once the
checksum is known. If a file changes between being recorded and being hashed,
the record is held.

## Next

- [Records that need you](Records-That-Need-You)
