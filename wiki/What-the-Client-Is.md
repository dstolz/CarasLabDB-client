# What the client is

*Track: using the lab's programs.*

## An adapter between programs and the database

The lab keeps one PostgreSQL database of subjects, sessions, events
(recordings, behavior sessions, analyses, husbandry and more) and the files
they produced. Programs do not talk to that database themselves. Each program
holds a copy of this repository, the **client**, and records and reads through
it.

```
CarasLabDB server (PostgreSQL)  <-- network -->  CarasLabDB-client  <-- held by -->  lab programs, CarasLabDB-app
```

The client gives a program:

- a place to **record** what it did, also while the server is off or out of
  reach;
- a **sender** that delivers those records later, without getting in the way
  of an experiment;
- a small **status light** (the lamp) and one window where a person sets up
  the computer and looks after waiting records (the Database window);
- **reads** of what the database knows (subjects, files, tags, variables);
- an optional **local copy of files** kept on slow network storage.

## Three repositories

| Repository | What it is | Who uses it |
|---|---|---|
| [CarasLabDB](https://github.com/dstolz/CarasLabDB) | The server | Administrators. Programs never include it |
| CarasLabDB-client | The client (this repository) | Every program that records or reads; Python and R users as an installed package |
| [CarasLabDB-app](https://github.com/dstolz/CarasLabDB-app) | A desktop app to browse and enter data | People, directly |

## What you can rely on

- **The program works without the database.** With the database off, the
  server down, or the client missing, a program behaves as it did before.
  Recording never stops a program, never opens a dialog and never makes you
  wait.
- **Nothing recorded is lost.** Every record is written to a file on your
  computer first (the outbox) and sent later. Restarting MATLAB or the
  computer does not lose it.
- **Nothing is written twice.** Each record carries an id and a digest;
  sending it again writes nothing new.
- **Nothing is guessed.** A subject, person or project is never created to
  make a record go through. A record the database would refuse is kept and
  shown to you, not dropped.
- **Nothing is sent during a run.** While a program is acquiring or running a
  timing-critical step, the sender waits.

## Two ways to reach the database from MATLAB

| | `+labclient` | `@CarasLabDB` |
|---|---|---|
| For | Programs that record during acquisition or analysis | Scripts run at a desk while the server is up |
| Server off | Records wait in the outbox | The call fails |
| Who uses it | Lab programs | A person writing a script |

Python and R have only the second kind: the `caraslabdb` package, which needs
the server while it runs. See [Scripts at a desk](Scripts-at-a-Desk).

## Where to go next

- [Setting up a computer](Setting-Up-a-Computer)
- [Recording, the lamp and the outbox](Recording-and-the-Outbox)
