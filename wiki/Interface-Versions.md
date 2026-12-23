# Interface versions

*Track: connecting a program.* `labclient.Api.Version` is a whole number that
goes up in every change that alters what a program can call, or what a call
means. A program asks for the version it was written for:

```matlab
[ok, why] = useLabClient(N)            % loads the client; never throws
[ok, why] = labclient.Api.atLeast(N)   % when it is on the path already
```

Raise `N` in a program only when it uses something newer. What each version
added is listed in
[`matlab/+labclient/Api.m`](https://github.com/dstolz/CarasLabDB-client/blob/main/matlab/+labclient/Api.m),
which is the only list.
