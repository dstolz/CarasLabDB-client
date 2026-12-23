# Outbox and sender internals

*Track: connecting a program.* The MATLAB package `+labclient` writes every
record to a file first and sends it once; nothing waits for the database and
nothing fails because of it. The rules are in the help of the classes, which is
the authority:

| Class | `help` says |
|---|---|
| `labclient.Bundles` | The record format and what the database would refuse |
| `labclient.Outbox` | The states, claims and replacing a record not sent yet |
| `labclient.Sync` | The sender: order, waiting, held and failed records, copies |
| `labclient.Hasher` | Checksums of large files |
| `labclient.SubjectCache` | What the database last said about each subject |

For what a person sees, read [Recording, the lamp and the
outbox](Recording-and-the-Outbox) and [Records that need
you](Records-That-Need-You).
