# achroma-probe runs on the LCA012, 2026-12-15

Software 1.164.2, read from the bulb's Device Information service. Achroma was quit for every run listed here.

| file | probe | rounds | result |
|---|---|---|---|
| release-races-run-1-pr30-head.txt | first version, BulbKit from #30's head | 3 | 33/33 |
| release-races-run-2.txt | first version | 3 | 31/33; both failures were that version's 80 ms assertion |
| release-races-earlier-run.txt (run 3) | 80 ms assertion fixed | 3 | 33/33 |
| release-races-run-4-one-round.txt | CodeRabbit fixes (28aad50) | 1 | 11/11 |
| release-races-6-rounds.txt (run 5) | race checks (704908a) | 6 | 65/66 |
| release-races-run-6-stricter-probe.txt | reopen write checks (1398c17) | 1 | 11/11 |
| release-races-run-7-final-probe.txt | every confirming write checked (ad287b9) | 1 | 11/11 |

The doc's numbers come from run 5 and, for the lost-or-applied split, run 3: `python3 -I analyze-probe.py release-races-6-rounds.txt`.

One more run was made by mistake while Achroma held the bulb. It is left out because Achroma could act on the bulb during it. It showed no ATT error either.
