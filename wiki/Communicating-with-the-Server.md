# Communicating with the server

*Track: connecting a program.* A program never talks to PostgreSQL itself:
`+labclient` and the `caraslabdb` packages do. This page only says where the
rules are.

| What | Where it is written |
|---|---|
| Recording an event with one server function, and its errors | [`docs/architecture.md`, section 5](https://github.com/dstolz/CarasLabDB-client/blob/main/docs/architecture.md#5-recording-an-event-is-one-server-function) |
| Corrections, moves and copies, also server functions | the same section |
| Python and R: values, times, transactions, errors | [`docs/python-r-clients.md`](https://github.com/dstolz/CarasLabDB-client/blob/main/docs/python-r-clients.md) |
| MATLAB's Database Toolbox behaviour | [`docs/matlab-database-toolbox-notes.md`](https://github.com/dstolz/CarasLabDB-client/blob/main/docs/matlab-database-toolbox-notes.md) |

In MATLAB, `help labclient.DB` and `help labclient.Sync` say how the
connection is kept and what happens to a record the server refuses.
