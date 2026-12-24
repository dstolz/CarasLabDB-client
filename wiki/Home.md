# CarasLabDB-client

The client of the Caras Lab database: the piece that sits between a lab
program (acquisition, analysis, husbandry, scripts) and the lab's PostgreSQL
server. It is used from MATLAB, Python and R.

This wiki is a guide. The repository's own documents are the authority; where
the two differ, the repository is right
([`INTEGRATING.md`](https://github.com/dstolz/CarasLabDB-client/blob/main/INTEGRATING.md),
[`docs/architecture.md`](https://github.com/dstolz/CarasLabDB-client/blob/main/docs/architecture.md)).

## I use the lab's programs

You run programs that record to the lab database, or you write scripts that
read from it.

1. [What the client is](What-the-Client-Is)
2. [Setting up a computer](Setting-Up-a-Computer): the Database window
3. [Recording, the lamp and the outbox](Recording-and-the-Outbox)
4. [Records that need you](Records-That-Need-You): held records, new animals
5. [The local file cache](Local-File-Cache)
6. [Scripts in MATLAB, Python and R](Scripts-at-a-Desk)
7. [The database browser of Python programs](Python-Browser)
8. [Glossary](Glossary)

In every window of the client, **Help** (F1) opens the matching section of
this wiki.

## I connect a program to the database

Start at [Integrating a program](Integrating-a-Program). The rules are in the
repository, not here.

- [Architecture and contracts](Architecture-and-Contracts)
- [Communicating with the server](Communicating-with-the-Server)
- [Outbox and sender internals](Outbox-and-Sender-Internals)
- [File cache internals](File-Cache-Internals)
- [Testing without a server](Testing-Without-a-Server)
- [Interface versions](Interface-Versions)

## Related wikis

| Repository | What it is | Wiki |
|---|---|---|
| [CarasLabDB](https://github.com/dstolz/CarasLabDB) | The server: the data, the web pages, administration | [CarasLabDB wiki](https://github.com/dstolz/CarasLabDB/wiki) |
| [CarasLabDB-app](https://github.com/dstolz/CarasLabDB-app) | The MATLAB desktop app for browsing and entering data | [CarasLabDB-app wiki](https://github.com/dstolz/CarasLabDB-app/wiki) |
| CarasLabDB-client (this one) | MATLAB, Python and R clients | this wiki |

## Requirements at a glance

- MATLAB R2024b or later with Database Toolbox.
- Python 3.10 or later with psycopg 3.
- R 4.1 or later with DBI, RPostgres, R6, jsonlite and digest.
- Windows, macOS and Linux are all supported.
