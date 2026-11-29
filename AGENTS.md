# Agents

Rules for any AI agent working in this repository.

- Never list an agent as a co-author on GitHub. No `Co-Authored-By:` trailers in commits, and no "Generated with" or similar attribution lines in commit messages, pull requests, issues, or release notes. Commits are authored by the repository owner only.
- When work is split across several agent sessions, the extra sessions only write the code, with quick targeted checks while they work. They don't run the full test suite, the full lint or CI. The coordinating session gathers their work and runs the full tests, `swift format lint --strict` and CI itself.
