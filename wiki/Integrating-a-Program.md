# Integrating a program

*Track: connecting a program.* Follow
[`INTEGRATING.md`](https://github.com/dstolz/CarasLabDB-client/blob/main/INTEGRATING.md)
step by step: it is the authority, with the full code and the rules, and a
coding agent working in the program follows it too. Why things are as they are
is in
[`docs/architecture.md`](https://github.com/dstolz/CarasLabDB-client/blob/main/docs/architecture.md).

In outline: the program adds this repository as a submodule at
`external/CarasLabDB-client`, loads it with `useLabClient`, records through
one "door" with `labclient.Bundles` and `labclient.Outbox`, shows the lamp,
tests without a server, and runs `tools/check_integration.py` in CI. The
server repository is never a part of a program.

For what a person sees in the program, and what its own Help should point to,
see "One shape for every program" in `INTEGRATING.md`. The client's windows
have their own Help (F1) to this wiki.
