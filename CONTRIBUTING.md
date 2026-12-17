# Contribution Guidelines

Thanks for your interest in contributing! 🎉

## Code of Conduct

Be respectful and assume good intentions. All contributors must follow our
[Code of Conduct](CODE_OF_CONDUCT.md). To report a violation, see the
[reporting instructions](CODE_OF_CONDUCT.md#enforcement).

## Where to Contribute

- **Bugs and features:** Issues labeled `bug` and feature issues labeled
  `Ready for Dev` are open to anyone, unless they are also labeled
  `internal team only`. Those are reserved for the team, so please don't
  start work on them.
- **Beginners:** Look for the `good first issue` and `Ready for Dev` label.
- **Documentation:** Docs are a great place to start.
- **Refactoring:** Cleanup is welcome. Keep PRs small and rely on existing tests.
- **Not sure?** Comment on the issue and ask a maintainer.

> For bug fixes, features, and other substantial changes, we recommend checking
> for an existing issue and claiming it (see below), or opening one if none
> exists, before starting work. PRs without a related issue may still be merged.
> For small fixes, such as typos or minor doc edits, you can open a PR directly.

## How to Contribute

### Create an Issue
1. Search existing issues first.
2. Use the issue template and include clear steps to reproduce, expected
   behavior, and screenshots or logs if possible.

For suspected vulnerabilities, follow [the security policy](SECURITY.md)
before sharing details publicly.

### Claim an Issue
- Comment on the issue to claim it.
- If you can't finish it, please say so, so someone else can take over.

### Make Your Changes
- Include tests for new code and bug fixes. Our current focus is backend
  regression tests. Frontend changes may require more extensive manual review
  by users, so describe UI changes clearly in your PR.
- AI-assisted pull requests are welcome, but we turn away low-quality "slop".
  All submissions must maintain high standards of code quality and meaningful
  utility. AI agents should also read [AGENTS.md](AGENTS.md).
- Follow the project's code style and linter rules.
- Consider accessibility in UI changes.
- Use inclusive language in code, comments, and docs.

### Open a Pull Request
1. Fork the repo and create a branch.
2. Make your changes and run the tests.
3. If there is a related issue, reference it in your PR (for example, `Refs #123`).
   Use `Closes #123` only if your PR fully resolves the issue.
4. Fill out the PR template.

## Pull Request Reviews

- A maintainer will review every PR.
- Make sure the tests and all required checks pass.
- Resolve requested changes with code or discussion, then re-request review.
- Avoid style debates in reviews. Propose linter changes in a separate PR.

### About Force Pushing
Please don't force push unless you need to rebase. Add new commits for
feedback instead. We squash PRs when merging, so there's no need to
squash yourself.

---

For more detailed documentation on our guidelines, check out our [Forem Contribution Guide!](https://developers.forem.com/contributing-guide/forem)
