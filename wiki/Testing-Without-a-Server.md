# Testing without a server

*Track: connecting a program.* Tests never use the lab's real server and never
a person's settings. Step 8 of
[`INTEGRATING.md`](https://github.com/dstolz/CarasLabDB-client/blob/main/INTEGRATING.md#step-8-test-without-a-server)
says what to cover.

```matlab
prefs  = labclient.Prefs.useTemporary();   % nothing of this computer's settings is touched
folder = labclient.DB.useTemporary();
vault  = labclient.Secrets.useFake();
manual = labclient.Sync.useManual();
fake   = labclient.FakeBackend();          % refuses what the real database refuses
stand  = labclient.DB.useBackend(@() fake);
```

Clear them in reverse order when the test ends.

The client's own tests (MATLAB, Python, R and the text checks) are listed under
"Running the tests" in
[`CLAUDE.md`](https://github.com/dstolz/CarasLabDB-client/blob/main/CLAUDE.md#running-the-tests).
