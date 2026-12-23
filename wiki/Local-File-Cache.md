# The local file cache

*Track: using the lab's programs.* For the format, see
[File cache internals](File-Cache-Internals).

## What it is for

Files registered in the database usually live on network storage that can be
slow or out of reach. The local cache keeps copies of those files on this
computer's own disk, so programs that read them are faster and can work while
the storage is away.

## What you can rely on

- **It is off by default.**
- **It only reads.** It never writes to the storage root or the database.
- **The bytes are the database's bytes.** A copy is hashed when it is fetched
  and compared with the checksum the database holds. A mismatch is kept
  nowhere, and the program is told not to use the file.
- **A program works the same with it on or off.** The cache is only faster.
- **One cache per computer**, shared by every program and MATLAB on it.
- **It works offline.** Copies already held are found without the server or
  the storage.
- **No path on your computer is ever recorded** in the database.

## The Local cache window

Open it from the Database window with **Local cache...** (Ctrl+L). Its title
is `Local cache`. Settings at the top, then the files held, then the buttons.

| In the window | Default | Meaning |
|---|---|---|
| **Keep local copies of files on this computer** | off | Use the cache at all |
| **Folder** (**Browse...**) | `filecache` in the client folder | Where copies are kept. Not inside a storage root (refused). Avoid cloud-synced folders (OneDrive, Google Drive, Dropbox; on macOS `~/Library/CloudStorage`, `~/Library/Mobile Documents`): you are warned |
| **Layers** | disk | `disk`, `memory` or `both` (memory keeps loaded values in this MATLAB) |
| **Fetch** | on demand | `on demand` (copy a file the first time it is read), or `prefetch only` |
| **Unit** | file | `file`, or `folder` (fetching one file brings the other registered files of its folder) |
| **Recheck** | size+mtime | How a copy is checked before use: `none`, `size`, `size+mtime`, `hash` |
| **Limit (GB)** | 100 | Most room the cache may take |
| **Keep free (GB)** | 20 | Free disk space to leave; 0 means no minimum |
| **Remove after (days)** | 0 (never) | Remove unpinned copies not used for this long |
| **Hash check every (days)** | 30 | With Recheck `hash`; 0 means at every use |
| **Largest file (GB)** | 0 (any size) | Larger files are not copied |
| **Memory limit (GB)** | 0 (a quarter of memory) | Limit of the memory layer |
| **Only roles**, **Never roles** | empty | Copy only, or never, files of these artifact roles, separated by commas |

GB here means 2^30 bytes. **Save** changes only the cache's settings.

The table lists each file held: **File**, **Size**, **Last used**, **Pinned**
and **State** (`ok`, or `stale` with the reason: the database no longer
describes the file). Stale copies go first when room is needed, then the least
recently used. A pinned copy is never removed to make room or for its age.

## Buttons and keys

On macOS, Cmd in place of Ctrl.

| Button | Key | Effect |
|---|---|---|
| **Save** | Ctrl+S | Store the settings |
| **Pin**, **Unpin** | Ctrl+P | Keep the selected files from being removed, or let them go |
| **Remove** | Delete | Delete the selected copies (asks first) |
| **Verify** | Ctrl+E | Hash every copy again and remove one that does not match |
| **Check database** | F5 | Ask whether each file is still the one described |
| **Tidy** | Ctrl+T | Apply the limits now |
| **Fetch folder...** | Ctrl+F | Copy a folder's registered files now |
| **Remove all...** | | Empty the cache (asks first) |
| **Help** | F1 | This section |
| **Close** | Esc or Ctrl+W | Close |
| | Ctrl+? | List the keys |

None of these touches the files on the storage roots.

## Fetch a folder

**Fetch folder...** asks for the **Storage root** and the **Folder** below it
(for example `SUBJ-ID-0123/2026-07-02_pen1`), then **Fetch** (Enter) copies the
registered files of that folder. It needs the cache switched on (with the
disk layer), the database, and a storage root mapped on this computer. The window says how many files were fetched, already
held, refused, did not match, busy or not tried.

## Platform notes

- Windows and macOS treat `A.dat` and `a.dat` as the same file; Linux does not.
  The cache follows the platform.
- On Windows, a cache path longer than 259 characters is refused with the
  reason: choose a shorter cache folder.
