# Repository instructions

- At the start of a session, read `HANDOFF.md` if present for verified status,
  open questions, and the next step. See `docs/roadmap.md` for long-term plans.
- Check assumptions against the code, protocol documentation, and available
  evidence. Challenge weak assumptions and explain material trade-offs. Ask
  when a consequential choice cannot be resolved from the repository or the
  user's instructions.
- Preserve existing behavior unless the task changes it. Reuse existing code,
  justify new dependencies, and test changes through their normal entry points.
- Keep unrelated changes in separate, cohesive Conventional Commits (for
  example, `feat(protocol): ...`, `fix(device): ...`, `docs(protocol): ...`).
  Include relevant tests and documentation with each change.
- Before committing, run the relevant checks. For the full Python suite, run
  `uv sync --locked --extra viewer`, `uv run --no-sync ruff check .`, and
  `uv run --no-sync pytest -q`. For dependency changes, verify the headless
  install separately with `uv sync --locked`.
- Keep `HANDOFF.md`, local captures, and per-device calibration exports out of
  git. Checked-in hardware fixtures must be deliberate and scrubbed of device
  identifiers. Report hardware verification only for checks actually run.

## Phase closeout

1. Update the local handoff with commit IDs, checks run, unresolved questions,
   and the next step.
2. Report automated and hardware checks separately, including any checks that
   could not be run.
3. Give simple numbered steps for any remaining manual checks, with the
   expected result for each. State explicitly if none remain.
4. Say whether to keep this chat or start a new one. Use the same chat for
   review, test feedback, or fixes; recommend a new chat for a distinct phase.
