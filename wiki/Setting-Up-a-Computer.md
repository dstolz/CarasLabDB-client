# Setting up a computer

*Track: using the lab's programs.*

A computer is set up **once**, for every lab program on it.

## The Database window

Every program opens it from its menu entry `Lab Database...` (in the File
menu, or in Help where there is no File menu) or by clicking the lamp in its
status bar. Its title is `Lab database`. It holds three things: the settings,
the storage roots on this computer, and the outbox (the records that have not
been sent: see [Recording, the lamp and the outbox](Recording-and-the-Outbox)
and [Records that need you](Records-That-Need-You)).

### The settings

| In the window | What it is |
|---|---|
| **Use the lab database on this computer** | Turns the database on. Off by default |
| **Server**, **Port**, **Database** | Where the lab's server is (port 5432 and database `lab` by default) |
| **Your login** | Your own database login, never a shared one |
| **Your email (optional)** | Only when your login is not linked to you in the database |
| **Lab time zone** | The zone used to read times written without one (old files, rig clocks). Default: this computer's |

Then:

1. **Set password...** saves the settings and opens MATLAB's own vault
   dialog. The password is stored in MATLAB's vault; the window never shows or
   keeps it.
2. **Test connection** (F5) saves, checks the server, the login and the
   password, and finds which lab person you are, so work recorded while
   offline still names you.
3. **Save** (Ctrl+S) stores the settings without connecting.

## Storage roots

The database stores a file as *(storage root, path below it)*, for example
(`nas-main`, `SUBJ-ID-0123/2026-07-02_pen1/raw.dat`). Each computer says
where each root is mounted.

- Type the root's name, pick its folder with **Browse...**, and press **Add**.
- **Remove / Register...** removes the selected mapping, or registers the
  root in the database (a workstation's own data disk, say) and writes a
  small marker file, `.caraslabdb-root.json`, at its top.
- A folder that holds another root's marker is refused, so a mistyped drive
  letter cannot file data under the wrong root.
- A file written outside every root cannot be recorded as a file; the record
  is held until you sort it out ([Records that need you](Records-That-Need-You)).

**Local cache...** (Ctrl+L) opens the [Local cache window](Local-File-Cache).

## Keys in the Database window

On macOS, Cmd in place of Ctrl.

| Key | Action |
|---|---|
| Ctrl+S | Save |
| F5 | Test the connection (saves first) |
| Ctrl+R | Send now |
| Ctrl+L | Local cache window |
| F1 | Help: this section |
| Esc or Ctrl+W | Close |
| Ctrl+? | List the keys |

## Help

Every window of the client has **Help** (F1), which opens the matching section
of this wiki in the web browser. On a computer without internet access, switch
it off in MATLAB; the button then says where the page is:

```matlab
labclient.Help.settings(Enabled=false)
```

`labclient.Help.settings(BaseURL="https://...")` points it at a copy of the
wiki elsewhere (an https address; `""` goes back to this one).

## Where things are kept on this computer

| What | Where |
|---|---|
| Settings | MATLAB preference group `CarasLabDBClient` |
| Password | MATLAB vault |
| Outboxes, subject cache, file cache | The client folder (below) |

The client folder:

| Platform | Folder |
|---|---|
| Windows | `%LOCALAPPDATA%\caraslabdb\client` |
| macOS | `~/Library/Application Support/caraslabdb/client` |
| Linux | `$XDG_DATA_HOME/caraslabdb/client`, else `~/.local/share/caraslabdb/client` |

The environment variable `CARASLABDB_CLIENT_DIR` overrides it.

## Next

- [Recording, the lamp and the outbox](Recording-and-the-Outbox)
- [The local file cache](Local-File-Cache)
