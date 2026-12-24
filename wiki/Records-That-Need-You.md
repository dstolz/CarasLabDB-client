# Records that need you

*Track: using the lab's programs.*

A record the database would refuse, or that the client cannot send without a
decision, is **held**, never dropped. The lamp shows `· N need you`; the
[Database window](Setting-Up-a-Computer#the-database-window) lists each one,
and its note says why. No dialog appears when a record is kept, held or
refused.

## Common reasons

| The note says, in short | What to do |
|---|---|
| The subject is not in the database | [Assign subjects](#assign-subjects). Before cut-over, see [new animals](#new-animals-before-the-change-over) |
| A file or the dataset folder is not under a storage root mapped here, or the root is not in the database | Map it or register it in the Database window ([storage roots](Setting-Up-a-Computer#storage-roots)) |
| Captured under another login | **Send as me**, if you are sending it on that person's behalf; or send it from that person's login. The database stamps the real login |
| A file changed after it was captured, or is no longer there | Look at the file. The bytes recorded are not the bytes on disk; record the work again if needed, then discard this record |
| A name the database does not take (a character outside printable ASCII, one of `< > : " | ? *`, a name ending in a period or a space) | Rename the file or folder by hand, record the work again, discard this record |
| Its files are another event's, which says something else (another time or value) | Compare both. If the database is wrong, correct that event and **Release**. If this record is wrong, **File as copy** (its files become that event's, whose values stay) or discard it |
| Its files are another subject's, or an event that was retracted | Decide which is right. The client does not guess |
| No lab person could be found for it | Your login is not linked to you: ask the database administrator, or give **Your email (optional)** in the Database window and press **Test connection**, then **Release** |
| Conflict: the same id with other content | The database already has a different record under this id. Raise it with whoever looks after the program |
| The work is recorded already as an event this record cannot join (`failed`) | Another program recorded that work first, and its event was retracted or is of another session or subject. Compare both. Correct that event and **Retry**, or discard this record |
| Colony records are entered in the master log until cut-over | [New animals](#new-animals-before-the-change-over) |
| It has waited more than 14 days for its input files | **Release** to wait again, or discard it if they will never be recorded |
| `failed`, with the database's reason | Read the reason. Fix its cause, then **Retry** |

A file shown as `unreadable` was cut short or damaged: nothing sends it. Look
at it with **Details**, record the work again if it was not sent, then
**Discard...** it.

## Actions in the Database window

Select rows first.

| Button | Effect |
|---|---|
| **Send now** | Sends what waits, now (Ctrl+R) |
| **Retry** | Puts a failed record back to be sent |
| **Hold** | Keeps a pending record from being sent |
| **Release** | Lets a held record be sent. It is held again if the reason still holds |
| **Send as me** | Releases a record captured under another login |
| **File as copy** | Only for a record held because it disagrees with the event that has its files |
| **Discard...** | Asks first. The record is never sent; it is kept, marked discarded, with who and why |
| **Details** | Shows the record as written |
| **Assign subjects...** | Opens the window for records waiting for a subject |

## Record details

**Details** opens a small read-only window with the record's state, its note
and the record as written (for an unreadable file, its text). **Close** (Esc)
closes it; F1 opens this section.

## Assign subjects

**Assign subjects...** opens a window titled `Subject <id>` for a subject
that records name and the database does not have. It needs the server.

| Choice | What it does |
|---|---|
| **Assign to existing** | The record belongs to a subject the database has, for example when a folder name is misspelled. The subjects are listed nearest first |
| **Create subject** | Adds the subject: its id, **Project**, **Species** and **Sex** |

Nothing is chosen when the window opens, so **OK** (Enter) does nothing until
you choose. **Next subject** (Ctrl+N) leaves this one held and shows the next.
When several datasets name the same subject, a checkbox applies your choice to
all of them. The data folder is never renamed. **Cancel** (Esc) keeps the
records held.

## New animals before the change over

Until the lab has cut over from its master log, new animals are entered in the
master log, not in the database. The subject window says so and **Create
subject** is greyed out; the record stays held. Enter the animal in the master log,
and after the next copy of it into the database, assign or release the record.
Sessions, weights and files are not affected. What to enter where is in the
server wiki:
[The master log during the transition](https://github.com/dstolz/CarasLabDB/wiki/Master-Log-for-Members).

## What not to do

- Do not edit or delete files in the outbox folder by hand.
- Do not put data into notes or attributes to get a record past a refusal.
- If a field, event type or option you need does not exist, raise it with the
  lab: it is a change to the client, and perhaps to the server.
