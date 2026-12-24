# Reviewing changes

## Compare revisions

In a Shen/JIT checkout on macOS or Linux, a change map shows which definitions changed,
what they call and who calls them. Use a dynamic build with a C compiler and zlib headers.
Run `make deps-tree-sitter` once to include the C analysis.

```sh
make change-map BASE=HEAD
make change-map BASE=HEAD~1 HEAD=HEAD HTML=build/change.html
```

The first command compares the working tree with the current commit. The second writes a
page for the last commit. Open `build/change.html` in a browser. The HTML report can build
both revisions and run changed test cases, so use it with code you trust.

Omit `BASE` to compare from the common ancestor with `main`. Omit `HEAD` to include
uncommitted work. Add `SUITES=1` to list test targets that load or name the changed files.

## Browse history

To browse commits, run `make change-history` and open the loopback URL it prints. Select
a subject for one commit or tick two commits for a range. The server caches completed
commit maps in `build/change-history/` and rebuilds the working tree map on request.
Press Ctrl-C to stop the server.

## Check the analysis

`make check-roots` checks C code for values held across calls that can trigger garbage
collection. `make check-values` does so for the Shen/0 runtime and needs no Tree-sitter.
`make test-change-map` tests the report and history server in a temporary
repository. The first and last use the Tree-sitter dependencies above.
