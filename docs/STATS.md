# The run record

Gemleap keeps your best run of each level with Gateri Stats (`gateri-godot-stats`),
vendored in `addons/gateri_stats/`. See `docs/VENDORED.md` for the exact commit.

`game/stats/run_record.gd` (`RunRecord`) listens to a level's `finished` signal and writes the run into a
`GateriStatBlock`, one block per level, over the table in `game/stats/run_stats.tres`: `time` (in physics ticks),
`gems`, `deaths` and `jumps`, each from zero to a million. A run goes in as one FLAT modifier per stat under the source
`run`, so `block.final(&"gems")` is the number of gems. A faster run replaces the old one and a slower one is ignored, so a
level has one entry at most. The level-complete card shows the run, and says NEW BEST when it is one.

## What was awkward

The addon is built for derived numbers (a sword plus a rune plus a blessing), and a run record is a plain list of
counters. Using it that way works, but:

- There is no counter or "set this value" call. A recorded number has to be modelled as a FLAT modifier on a base of
  zero, which reads as bookkeeping, not as what it is.
- A block gives the final of each stat, summed over every source, and no way to read what one source contributed.
  Per-level numbers therefore need one block per level, because the single block with a source per level that we
  tried first can only answer "all levels together".
- The table's default ceiling is 1,000,000, and we had to know that to set it. A tick count fits, but a value past
  the ceiling is clamped without a warning.
