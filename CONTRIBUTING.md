# How to contribute

## Open an issue

Everyone can open an issue. [Choose a form](https://github.com/gordysc/vein/issues/new/choose):

- **Bug report:** something does not work.
- **Feature idea:** something is missing.
- **Task:** a piece of work with a clear end.

Search the open issues first. If one fits, add a comment there.

**Caution:** issues are public. Remove host names, user names, account IDs, private paths, passwords and keys from your text, logs and screenshots.

If you find a security problem, do not write the details into an issue. Follow the [private contact instructions](SECURITY.md#report-a-problem).

## Pull requests are closed

Only collaborators can open a pull request. GitHub refuses all others.

If you have a fix, describe it in an issue. A small code sample there is welcome.

You can fork the project and change it under the terms of the [MIT license](LICENSE).

## Rules for collaborators

1. Start a branch from `main`. Put one idea into each pull request.
2. Write commit messages and titles as [Conventional Commits](https://www.conventionalcommits.org), for example `fix: keep the settings after a restart`.
3. Write a test for each change of behavior. The test must fail without the change.
4. Say in the pull request what you did not test.
5. Write `Closes #<number>` only if each point of "Done when" is proved. If not, write `Part of #<number>`.
6. Merge only after a review of the complete change. If CI runs on the change, it must be green.

A new package, a new network call or a change of the CI needs an agreement in an issue first.
