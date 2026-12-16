# SMP-SDK

Public SDK of the SMP Lua game modes, one folder per SMP line in `versions/`. Files are in English except
`README.ru.md`, the Russian version of `README.md`: change both together.

- Never edit an exported line by hand. A line is the output of the SMP-Server exporter for that line's
  release commit; `manifest.json` holds the commit and the hash of every file. Replace the whole folder.
- After adding or replacing a line run `python tools/sdk_index.py` and commit the regenerated
  `versions/*/API.md` and `CHANGES.md` with it.
- Server builds are not committed. Publish them as a GitHub release `server-<version>` with one archive per
  system, each with its README and third-party notices, and `SHA256SUMS`.
- Nothing private goes here: no RP rules, saves, keys, certificates or game files.
