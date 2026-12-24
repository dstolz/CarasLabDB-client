# Glossary

| Term | Meaning |
|---|---|
| Artifact | A file registered in the database: storage root, relative path, checksum, size |
| Bundle | One record as a file in the outbox |
| Client folder | This computer's folder for outboxes and caches (see [Setting up a computer](Setting-Up-a-Computer)) |
| Cut-over | The day the lab's master log stops being where new animals are entered |
| Database window | The window titled `Lab database`: settings, password, storage roots, waiting records |
| Door | The one class or package in a program that calls the client |
| Event | Something that happened: a recording, a behavior session, an analysis, a husbandry measure and more |
| Held | A record waiting for a person, with its reason |
| Interface version | `labclient.Api.Version`, the number a program asks for with `useLabClient(N)` |
| Lamp | The status light in a program's status bar (`labclient.Lamp`) |
| Local cache window | The window titled `Local cache`, opened from the Database window |
| Master log | The sheet the lab kept its colony in; copied into the database until cut-over |
| Outbox | Per-program folder of records waiting to be sent |
| Record | One event with its inputs and outputs, as a program made it |
| Retract | Withdraw an event or file with a reason; nothing is deleted |
| Schema version | `lab.schema_version`, checked by the client at connection |
| Stale (cache) | A cached copy whose file no present row of the database describes |
| Storage root | A named top-level location of lab data (a network share, a workstation disk) |
| Submodule | How a program holds the client: `external/CarasLabDB-client` |
| Supersede | Correct a row by inserting a new one that replaces it |
| Tool | A program's registered name; its outbox folder and a member of every record it makes |
| Work key | The name of a piece of work that two programs may both record, the same from each, so the database keeps one event for it (`INTEGRATING.md`, "What a record says") |
