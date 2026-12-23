# Measurements

Speeds of a patched Strata 0.2.32 on two AMD Instinct MI50 32 GB cards, compared with the fork we started from and with Strata 0.2.32 and 0.2.40. All values are tokens per second (t/s) unless noted. "Reading" means processing the prompt, "writing" means generating the answer.

> Want to repeat any of this? Type `export FNX_PEER=0` before starting a split engine, and begin with [part 1](1-SOFTWARE.md). [`tools/measure.py`](../tools/measure.py) sends the same prompts, reading texts and sensor list as we did. For pictures it uses four free pictures from [`data/images`](../data/images/CREDITS.md), not the camera pictures in the tables below.

## Setup

- **Machine:** 2× MI50 32 GB at PCIe 3.0 x8 each, i7-7700, 64 GB RAM, 150 W limit per card.
- **Model:** abliterated version of Swift 1.5 Flash-Next, IQ3_S, 77.8 GiB in two files. 176.9 billion parameters, of which roughly 6 billion are active per token. (Our estimate: 10 of 512 experts, 120.8 × 10/512, plus 3.7 billion others. The lookup table in system RAM and the embedding and output layers are not counted.)
- **Context:** 98,304 tokens for all builds.
- **Our build:** temperature 0, 8-bit KV cache, two draft tokens per step (MTP).

| Test | What it is | Values per start |
|---|---|---:|
| Writing, short | 4 prompts, up to 256 tokens each; blocks 2 and 3 count, block 1 does not | 2 |
| Writing, long | up to 512 tokens, thinking off | 2 |
| Reading 7.6K | 7,570-token prompt | 3 |
| Reading 26K | 26,406-token prompt | 1 |
| Text and image tasks | total time for 4 questions about a list of 160 invented sensors, and for camera pictures | 1 each |

**One rule for all speeds on this page,** unless noted. The engine counts the tokens. For each start, we divide all counted tokens by all counted time. The tables show the median of the starts, and in brackets the slowest and the fastest start.

The three 7.6K prompts differ in the first line, so that the cache cannot help. The engine counted 7,569, 7,571 and 7,569 tokens. We write 7,570 everywhere.

## Current build against the fork and Strata 0.2.32

Strata 0.2.40 has its own section [below](#strata-0240).

| | freapsy's fork | Strata 0.2.32 | this build | against fork | against 0.2.32 |
|---|---:|---:|---:|---:|---:|
| Writing, short | 76.0 (75.9–76.0) | 70.6 (70.4–70.6) | **114.0** (113.8–114.1) | +50 % | +61 % |
| Writing, long | 66.9 (66.7–66.9) | 76.5 (76.3–76.8) | **122.2** (122.0–122.4) | +83 % | +60 % |
| Reading 7.6K | 639.9 (639.7–641.3) | 711.7 (707.2–714.3) | **853.1** (852.1–858.1) | +33 % | +20 % |
| Reading 26K | 845.9 (842.1–846.3) | **928.1** (928.1–931.5) | 919.7 (916.8–922.5) | +9 % | −1 % |
| Starts | 3 | 3 | 3, for 26K 4 | | |

This build was measured on 23 December, a week after the two others. A control start of Strata 0.2.32 in the same night came close to its old values: 70.8 short, 712.2 and 926.7 for reading. It did not run the long answers.

**This build** is Strata 0.2.32 plus freapsy's commit `1721f1c` plus our patches, in daily use since 23 December 2026, 05:44. It runs with the switches from `config/full.json`. Five starts count here, three of them shortly before that. All had the same program and the same engine settings. In the first two, the picture reader was still on one card.

**freapsy's fork** is commit `4505a97` (Strata 0.2.8) with its recommended switches. It splits the model by layers, so each card holds about half of them. We have not measured later versions.

**Strata 0.2.32** (commit `5b5df5c2`, engine 0.1.81) is our own MI50 build. We adapted shjszwh's port for 0.2.29 (mixa3607/ML-gfx906, PR 38) in three places so that it compiles.

- It ran as a layer split with the two-MI50 settings from its `docs/AMD_HIP.md`: `--pipeline-windows 2 --trim-stage-weights`, all experts on the cards.
- We also set `STRATA_PEER_NO_P2P=1`, turned the sensor reader off and ran without image support.
- The other switches came mostly from our settings for the fork: three draft tokens per step, blocks of 4,096 tokens for reading, and our German and English word list.
- We did not tune it for this version, so someone who knows it better may get more out of it.
- Strata also has an engine that splits every layer across all cards. Its HIP build only accepts gfx11 and gfx12, so we could not test it on the MI50 (gfx906).

**The settings:** [`config/full.json`](../config/full.json) is this build. [`config/compare/fork.json`](../config/compare/fork.json) and [`config/compare/strata-0.2.32.json`](../config/compare/strata-0.2.32.json) are the two others. Both divided the layers with `"layer_split": "24"`.

**You cannot repeat the two comparisons with this repository.** The two files are only a record of our settings. `start.sh` does not start them. They need the two other programs (`@FORK@` and `@STRATA@`), a converted copy of the model and an expert profile from the fork, and none of these are here. We also have not written down our three changes to shjszwh's port.

## Strata 0.2.40

Measured on 23 December, with the same tasks, cards and power limit as above. Median of the starts, in brackets the slowest and the fastest:

| | command line as for 0.2.32 | settings from its documentation | this build |
|---|---:|---:|---:|
| Writing, short | 73.6 (73.6–73.7) | 75.7 (74.5–75.8) | **114.0** |
| Writing, long | 81.7 (81.6–81.8) | 82.7 (82.4–83.1) | **122.2** |
| Reading 7.6K | 735.7 (734.1–737.3) | 760.8 (757.0–766.2) | **853.1** |
| Reading 26K | 961.4 (960.9–962.0) | **1008.9 (1005.2–1009.4)** | 919.7 |
| Starts | 2 | 3 | 3 or 4 |

**It reads the long prompt 10 % faster than this build.** We think this is because it gives each card half of the layers, so the cards exchange very little while reading. While writing, the cards then have to wait for each other.

**These numbers need a one-line fix.** Without it, 0.2.40 gave answers on our cards that had nothing to do with the question:

- **What we saw:** a question about heat pumps got an answer about repeated words. After the 7,570-token prompt it described a picture that did not exist. Questions of up to 64 tokens were fine.
- **Why:** in `engine/include/strata/prefill/gemm.hpp`, some new fields of the class `Gemm` exist only in the `.cpp` files of a gfx906 build, not in the `.cu` files. By our calculation, the two halves of the program then disagree about where the class keeps its data. We think that with `STRATA_HIP_PROMPT_F16=1` the cards then write one 16-bit number format and read it as another. This switch is off by default on gfx906, but our settings use it.
- **The fix:** [`patches/strata-0.2.40-gfx906-layout.patch`](../patches/strata-0.2.40-gfx906-layout.patch). With it, the answers after both long prompts had the same checksums as ours. With the switch off and no fix, the answers to two test texts were right too (one start, speed not measured).
- **Which versions:** the fields came with 0.2.37. On 23 December they were still like this in the main branch.
- **Our mistake:** we first saw 100 tokens per second and believed it. A text that repeats itself is easy to guess ahead, so it looks fast. Now we always read the answers too.

The settings are in [`strata-0.2.40.json`](../config/compare/strata-0.2.40.json) and [`strata-0.2.40-tuned.json`](../config/compare/strata-0.2.40-tuned.json), again only as a record. The first one has the command line of our 0.2.32 comparison, plus six switches: five against direct transfers between the cards, one against extra memory for the word table. In the writing tests, the answers of both differed from ours. Different arithmetic can tip a close word choice, so the writing speeds cover different texts. With the second file, these answers also changed from round to round, even at temperature 0.

## How solid are the current numbers?

**Several starts of the same engine with the same engine settings,** all in the night of 23 December. Not every start ran every test, a dash means not run:

| Started measuring at | 04:23 | 05:14 | 05:29 | 05:46, daily use | 06:16, daily use |
|---|---:|---:|---:|---:|---:|
| Writing, short | 114.0 | 114.1 | 113.8 | – | – |
| Writing, long | – | – | 122.0 | 122.2 | 122.4 |
| Reading 7.6K | 858.1 | 852.1 | 853.1 | – | – |
| Reading 26K | 922.5 | – | 920.7 | 916.8 | 918.8 |

- **The start at 05:46** ran both tests twice. Its value for long answers covers all four blocks. For the prompt only the first reading counts, because the second time it was still in the cache.
- **Rounding:** we round after taking the median. The median of 26K lies between 918.77 and 920.72.
- **Outputs:** in the start at 05:29, all 35 check answers were the same as from the build before (this comparison is from our notes). The other starts ran only some of the tests and gave the same answers in those.
- **Errors:** no kernel messages.
- **Memory and temperature:** 937–939 MiB free on the first card, 819–821 MiB on the second, with the picture reader on both. In the first two starts it was still on one card. At most 73 °C junction.
- **Long text and big pictures together:** a prompt with 26,400 tokens of text and four camera pictures of 1,440 × 1,440 (30,527 tokens in total) took 40.3 s. The answer named the hidden code word and described all four pictures correctly. Free memory did not change.
- **Long-term stability: not tested on this build.** The build from 03:51 on 16 December ran for 60 minutes: 560 requests, no errors, at most 75 °C junction, 139 seconds of cooling pauses in total. The build of 17 December passed 17 tests with aborted requests, odd lengths and conversations, without a restart of the engine, and was in daily use until 23 December.

A really fair comparison would run all four programs in turn, in one session. We have not done that.

**The build you get from this repository.** We built it in an empty Ubuntu 24.04 with only the scripts here. In all 21 object files for the cards, the GPU code is byte for byte the same as in the program we measured. The CPU part differs slightly, for example in stored paths. (This is from our build notes. The checksums of the single parts are not in this repository.) On 23 December we started this build on our cards with `config/safe.json` and `config/full.json`, **once per mode**, at 150 W. Only the paths were changed, to use the model, draft model and ROCm copy that were already there:

| | `safe`, text only | `full`, with pictures | Our daily version, three or four starts |
|---|---:|---:|---:|
| Writing, short | 109.7 | 113.9 | 114.0 |
| Writing, long | 117.8 | 122.3 | 122.2 |
| Reading 7.6K | 793.5 | 853.8 | 853.1 |
| Reading 26K | 846.9 | 922.0 | 919.7 |
| Same answers as the daily version | 28 of 28 | 35 of 35 | reference |
| Free MiB, card 0 / 1 | 2,106 / 1,757 | 938 / 820 | 937–939 / 819–821 |
| Highest junction temperature | 71 °C | 71 °C | 73 °C |

`full` wrote 3.8 % faster than `safe`, and it read the 7.6K prompt 7.6 % and the 26K prompt 8.9 % faster. Loading took 47 seconds in `safe` and 50 seconds in `full`. `safe` has fewer checks because seven of the 35 need pictures.

**What this does not show:** `safe` ran on our modified machine, with VBIOS -111 and our kernel, only without direct access between the cards. It has never run on unmodified cards.

## Every stage, one night

Night of 15–16 December 2026, same tasks at temperature 0. 26 valid runs and one failed run (see [WHAT-DID-NOT-WORK.md](WHAT-DID-NOT-WORK.md)). Most stages were run in mirrored order, with a few extra runs at the end. Stages 1, 2, 3 and 9k each got one more start later. It is included in the speeds, but not in the columns for seconds and free memory.

A *layer split* gives each card about half of the layers. A *tensor split* computes every layer on both cards. *P2P* means the cards write directly into each other's memory instead of going through system RAM.

| Stage | Starts | Short | Long | Read 7.6K | Read 26K | 4 questions, s | 4 images, s | Free MiB, card 0 / 1 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 freapsy's fork | 3 | 76.0 | 66.9 | 639.9 | 845.9 | 21.2 | 7.5 | 1548 / 513 |
| 2 our layer split, until 13 Dec | 3 | 82.8 | 75.1 | 650.9 | 840.1 | 21.5 | 7.6 | 2317 / 1786 |
| 3 first tensor split of this series | 3 | 108.5 | 111.9 | 445.5 | 449.8 | 17.4 | 36.7 | 1786 / 1785 |
| 4 tensor split, in use from 14 Dec | 4 | 107.4 | 115.0 | 601.8 | 610.8 | 11.8 | 6.1 | 622 / 1748 |
| 6 = 4 + less waiting (`PF_LOCAL`) | 2 | 107.4 | 115.0 | 619.5 | 634.0 | 11.5 | 5.9 | 622 / 1748 |
| 7 = 6 + P2P for sums, reading | 2 | 107.4 | 115.1 | 617.2 | 633.0 | 11.8 | 5.8 | 606 / 1734 |
| 8 = 7 + P2P for attention, reading | 2 | 107.4 | 115.2 | 619.0 | 636.9 | 11.4 | 5.8 | 555 / 1682 |
| 9 = 8 + P2P for writing | 3 | 111.4 | 119.3 | 621.4 | 636.9 | 11.4 | 5.8 | 554 / 1679 |
| **9k = 6 + P2P for writing only** | 4 | **111.1** | **119.1** | 620.0 | 634.0 | 11.4 | 5.9 | 619 / 1746 |

There were also two control stages with two starts each: the new program with all switches off, and the same with only `HSA_FORCE_FINE_GRAIN_PCIE=1`. Both were as fast as stage 4.

Medians hide some spread. The starts of stage 2 ranged from 73.5 to 76.7 for long answers, those of stage 3 from 111.1 to 115.4.

What this shows:

- **The step from layer split to tensor split brought most of the writing speed and cost reading speed.** Reading 26K tokens fell by 46 %, 7.6K by 32 %. The cards now exchange data within every layer. Several kernels and settings changed in the same step, so we cannot say how much each part contributed.
- **P2P while writing adds 3.4 to 3.7 %** (stage 6 against 9k, and 8 against 9). The starts with and without it do not overlap. For short answers, stage 8 ranged from 107.3 to 107.4 and stage 9 from 111.2 to 111.4.
- **This first kind of P2P while reading showed no clear benefit.** The 26K prompt gained 0.5 %, the 7.6K prompt lost 0.1 % (stage 6 against 8). It costs about 67 MiB per card, so we leave it off. The direct HC exchange in the next section is a different one, and it did help.
- **Outputs:** stages 4 to 9k gave identical text in all 35 comparisons. Stages 1 and 2 differ from them in 31 of 35, stage 3 in 8. Different arithmetic can tip a close word choice. This says nothing about quality in either direction.

## Reading, 16 to 23 December

| In use from | Build | Starts | Read 7.6K | Read 26K |
|---|---|---:|---:|---:|
| 16 Dec, 03:51 | Stage 9k | 4 | 620 | 634 |
| 16 Dec, 18:28 | Strata 0.2.32 base, expert kernels | 1 | 687.7 | 703.6 |
| 16 Dec, 19:21 | + attention, selection, HC split | 1 | 754.7 | 793.4 |
| 16 Dec, 22:45 | + recurrent scan | 3 | 788.6 | 841.4 |
| 17 Dec, 19:24 | + direct HC exchange | 3 | 801.4 | 864.8 |
| 23 Dec, 05:44 | + copy engine, 3-bit unpacking | 3 and 4 | **853.1** | **919.7** |

The times say when a build went into use, not when it was measured. Writing stayed at about 111 short and 119 long until 23 December, and the outputs did not change.

The next table compares switches one at a time, again with one start each. **Each row has its own starting point, so the gains cannot be added up.** The middle three were tested with the expert kernels already on, the last one with all the others on. Some of these runs had profiling enabled, which cost no measurable speed.

| Switch | Read 7.6K | Read 26K | 26K gain |
|---|---:|---:|---:|
| `FNX_ASTRA_PF_TILES` (experts) | 619.6 → 686.6 | 632.8 → 701.2 | +10.8 % |
| `FNX_ASTRA_PF_ATTN` (attention) | 686.0 → 741.0 | 703.3 → 766.7 | +9.0 % |
| `FNX_ASTRA_PF_SCORE` (selection) | 686.0 → 698.0 | 703.3 → 716.3 | +1.8 % |
| `FNX_ASTRA_PF_HC` (HC split) | 686.0 → 703.2 | 703.3 → 710.5 | +1.0 % |
| `FNX_ASTRA_PF_GDN_SCAN` (recurrent scan) | 765.0 → 786.9 | 796.4 → 835.2 | +4.9 % |

HC is the name of one of the model's building blocks. On top of the attention and selection kernels, its split gained 1.7 % (780.0 → 793.4).

**The direct HC exchange.** With the HC split, the cards had to wait for each other, because the data went through system RAM. Three switches of 17 December let them write it directly into the other card's memory instead. Nothing is read from the other card. One start each, with profiling enabled:

| Switch | Read 26K |
|---|---:|
| none of the three | 833 to 835 |
| `FNX_ASTRA_P2P_HCMIX` (exchange in the middle of the HC part) | 852.0 |
| `FNX_ASTRA_P2P_HCSUM` (sums at its beginning) | 840.3 |
| `FNX_ASTRA_P2P_HCATT` (putting results together after attention) | 842.1 |
| all three | 862.5 |

- **Direct comparison,** without profiling, two starts each on the same evening: 26K rose from 835.5 and 836.6 to 864.3 and 864.8, **+3.4 %**. 7.6K went from 792.0 to 799.4 (median of six readings each). Writing did not change.
- **Waiting** on card 0 fell from 1.73 to 0.31 s (middle), from 0.81 to 0.06 s (sums) and from 0.67 to 0.08 s (after attention). Only about 1.0 s of the total 31.7 s was saved, because part of the waiting ran alongside other work.
- **Cost:** about 95 MiB more memory per card.

Largest remaining costs on the 26K prompt before the direct HC exchange, per card, estimated from profiled runs: recurrent projections 6.3 s, expert gate/up 5.5 s, waiting 3.2 s, HC 3.1 s, recurrent scan 2.6 s, expert down 2.5 s. GPT-6.3 Astra, the AI model that wrote these kernels, estimated a ceiling of 880 to 960 t/s at 150 W at that time. That has not been measured.

## The changes of 23 December

One start per row, all in the same night. Each row adds something to the row before it. "After 7.6K" and "after 26K" are the writing speeds of the short answers (28 and 29 tokens) that follow these two prompts.

| Build | Short | After 7.6K | After 26K | Read 7.6K | Read 26K |
|---|---:|---:|---:|---:|---:|
| all new switches off | 111.4 | 123.8 | 122.3 | 816.6 | 870.6 |
| + copy engine (`PF_SDMA`) | 110.1 | 123.3 | 121.7 | 860.2 | 916.4 |
| + attention loads whole words (`KV_WORDS`) | 112.8 | 129.8 | 128.5 | 852.7 | 914.1 |
| + router loads pairs (`ROUTER_PAIRS`) | 113.0 | 129.7 | 128.4 | 861.5 | 910.8 |
| **+ 3-bit unpacking (`IQ3_GU`, `IQ3_PF`)** | **114.0** | **131.0** | **129.2** | **858.1** | **922.5** |

- **Where the idea came from.** On an MI50, loading a single byte costs about 3.7 times as much as loading a 32-bit word (15.5 against 4.2 in our own loop test, with an addition as 1). Two, three or four words at once cost as much as a byte. So the attention now loads its 8-bit memory in words.
- **The copy engine** sends the data between the cards while the compute units keep working. The sending card does the copying, so nothing is read from the other card.
- **Outputs:** identical in every row.
- **The picture reader** now uses both cards. It did not get faster, but it took the pressure off the first card: about 938 instead of 545 MiB stay free there.

## Answer times, draft guesses and free pictures, 18 December

Measured on 18 December 2026 from 00:02:37 to 00:06:54, against our daily version of that day in mode `full`, 150 W per card. It was in normal use, with its camera jobs paused. One start, every part twice. `python3 tools/measure.py --parts dec18` sends the same requests in the same order. Here both short rounds count; the default measurement drops the first of three.

**Draft guesses.** The small extra layer guesses two tokens ahead, the engine checks them.

| | Guessed tokens | Accepted | Writing, t/s |
|---|---:|---:|---:|
| Short (two rounds, up to 256 tokens per answer) | 1,814 | 57.7 % | 111.2 |
| Long (two rounds, up to 512 tokens, thinking off) | 3,278 | 64.7 % | 119.3 |

The two rounds wrote 2,048 short-answer tokens and 3,946 long-answer tokens in total (one long answer ends after 437 tokens). Writing speed differed by less than 0.5 t/s between rounds. Long answers had both more accepted guesses and a higher speed; we did not measure how much of the speed comes from the guesses. These numbers come from the word list of our daily setup, with 43,304 entries; the one in this repository has 43,303.

**Answer time after a long prompt.** From sending the request until the complete answer has arrived (no streaming), one request at a time:

| Prompt | Answer | Total | Reading | Writing |
|---|---|---:|---|---:|
| 7,570 tokens | 28 tokens | 9.7 and 9.6 s | 9.5 and 9.4 s (796 and 807 t/s) | 130.6 and 130.7 t/s |
| 26,421 and 26,420 tokens | 759 and 807 tokens | 37.4 and 38.0 s | 30.6 and 30.3 s (864 and 871 t/s) | 114.0 and 105.3 t/s |

The shorter prompts ask for the hidden code word and its section in one sentence, with a limit of 512 tokens. The longer ones also ask for a detailed summary, with a limit of 1,024 tokens for the whole answer. After 26K tokens of context, writing is slower than after a short prompt (105 to 114 instead of about 119 t/s).

**Four free pictures** (640 × 360, [`data/images`](../data/images/CREDITS.md)), one question per picture with up to 384 tokens, then all four in one question:

| | Round 1 | Round 2 |
|---|---:|---:|
| 4 pictures, one by one | 15.5 s | 12.1 s |
| 4 pictures in one question | 2.7 s | 1.5 s |

Reading the prompt with its picture took 0.24 s per picture in round 2 (median), against 0.91 s in round 1; the first picture took 1.05 s and 0.43 s. These times include the text. We do not know yet whether a cache or a warm-up causes this. Round 1, round 2 and a third run 10 minutes later gave the same answers (same checksums). The camera pictures in the tables above were our own; we do not publish them, so these numbers are the ones to compare with.

## Energy

**Measured on 16 December, 14:00–15:14, before the reading kernels above.** 16 answers of 1,024 tokens each, counting only the time within the answers. Cards are both cards together. The wall meter reports every 5 seconds.

| | t/s | Cards, W | Cards, J/token | Wall, W | Wall, J/token |
|---|---:|---:|---:|---:|---:|
| freapsy's fork | 61.8 | 166 | 2.68 | 276 | 4.46 |
| Our layer split, until 13 Dec | 67.3 | 152 | 2.26 | 268 | 3.98 |
| Stage 9k | **106.6** | 292 | 2.74 | 432 | 4.05 |
| Strata 0.2.32 | 69.5 | 243 | 3.38–3.58 | 383 | 5.47–5.59 |

Stage 9k is much faster than our older layer split. It used about the same energy per token at the wall (4.05 against 3.98 J), but about 21 % more on the cards alone (2.74 against 2.26 J). Strata 0.2.32 has three runs, the others one each in a fixed order, so small differences mean nothing here. The 432 W come from this one test. Do not size a power supply by them.

## Other projects

Collected from GitHub on 16 December 2026. **These are the projects' own figures. Prompts, power limits, measuring methods and probably the exact model files differ, so this is not a ranking.** We have not reproduced any of them.

| Project | Cards | Writing | Reading | Conditions |
|---|---|---|---|---|
| this build | 2× 32 GB, PCIe 3.0 x8 | 114.0 short, 122.2 long | 853.1 (7.6K), 919.7 (26K) | IQ3_S, 150 W, tensor split, three or four starts |
| [LianHe-BI/dual-mi50-strata-x99](https://github.com/LianHe-BI/dual-mi50-strata-x99) | 2× 16 GB, PCIe 3.0 x16 | 93.9 (geometric mean of 7 tasks), 115.3 (code) | 1,279 (32K), 1,392 (64K) | IQ3_S, 180 W, layer split, Strata 0.2.18 |
| [awidor/VegaRT](https://github.com/awidor/VegaRT) | 2× 32 GB | 95–105, after 20–27K tokens of cached context | ~1,430 (8K), 1,235 (128K) | IQ3_S, 180 W, own engine, different draft method |
| [webzone/strata-gfx906](https://github.com/webzone/strata-gfx906) | 2 | 45–67 | 602 | IQ3_S, from archived single requests |
| Strata issue #3173 | 2× 16 GB | 65–67 | 371 | IQ3_XXS, 1.6K prompt |

LianHe and VegaRT report much higher reading speeds than ours, mostly at prompt lengths we have not tested: our longest text prompts had about 26,400 tokens. Reading is where we have the most to learn from others.

We left out setups with four cards, and QPhuGit/Strata-gfx906-Gemini because we do not know how many cards it uses.

## Limits

- One machine, one model, one quantisation. We have no data for other models or boards.
- With draft tokens, writing speed depends on the text. Your prompts will give different numbers.
- Only one request at a time. We did not measure parallel use.
- The word list for draft tokens in this repository has one entry fewer than the one we measured with (43,303 instead of 43,304).
- The columns of the first table come from different sessions within about eight days. Our notes do not cover every setting and cache state for each of them.
- We measured speed and identical output here, not answer quality.
