# Tuning: what every switch does

This page explains every setting in `config/full.json`. `config/safe.json` has the same ones, except where a line says "only in `full`".

**You do not have to change any of this.** The scripts use these values already. If you want to experiment, change **one** switch at a time in the config file, ask the same question at temperature 0 before and after, and watch the temperature. `start.sh` ignores `FNX_…` switches that you type in the terminal.

Some switches need each other, so you cannot change them alone:

- `PF_HC` and `PF_GDN_SCAN` need `FNX_PF_ROWS=2048`.
- `PF_HC` also needs `PF_LOCAL=1`, and it does not work together with direct writes while reading (`P2P_PF`, `P2P_PFA`).
- `P2P_HCMIX`, `P2P_HCSUM` and `P2P_HCATT` need `PF_HC=1` and `PF_LOCAL=1`.
- `PF_HC_EARLY` needs `PF_HC`.

- `PF_HC` also needs `FNX_PF_PASS=2`. With our settings the engine chooses 2 by itself. If it stops with a message about `FNX_PF_PASS`, add `"FNX_PF_PASS": "2"` to `env`.
- `PF_SDMA` needs at least one of `P2P_HCMIX`, `P2P_HCSUM` and `P2P_HCATT`, and `ROC_P2P_SDMA_SIZE=0`.
- `IQ3_PF` only does something together with `PF_TILES=1` and with `FNX_ASTRA_PF` at `1` or `3`.

If you switch one off, first switch off what depends on it.

> ## ⚠️ Switches that can hang a card
>
> One card must never **read** from the other. Leave these as they are: `FNX_PEER=0`, `FNX_PEER_PROBE_FAIL=1`, `FNX_PF_PEER=0`, `FNX_PF_RCCL=0`. Never set `GGML_CUDA_P2P`, not even to `0`, and never set `HSA_REV_COPY_DIR`: with it, the receiving card does the copying, which is a read. Type `export FNX_PEER=0` before every start, whichever engine you use. These switches protect you only in programs that know them.

**How to read the column "What it brought":**

- Percentages are more tokens per second on our machine, usually from one start each. Each was measured against its own starting point, so **you cannot add them up**.
- *Not measured alone* means that we only know the switch together with others.
- *Not known* means that our notes do not explain it. We then say so instead of guessing.

*Reading* is processing the prompt, *writing* is generating the answer. *Experts* are the model's many small sub-networks, of which only a few work on each token.

## Safety

| Switch | What it does | What it brought |
|---|---|---|
| `FNX_PEER=0` | no direct access between the cards through the engine's original path, which also **reads** | keeps the cards alive |
| `FNX_PEER_PROBE_FAIL=1` | in other builds, treats the original start-up test as failed. Ours no longer contains that test, but does not start without this switch. | second safeguard |
| `FNX_PF_PEER=0` | the original direct exchange while reading stays off | safeguard |
| `FNX_PF_RCCL=0` | AMD's library for exchange between cards (RCCL) stays off | safeguard |
| `STRATA_PEER_NO_P2P=1` | by its name, a similar safeguard in another part of Strata | not known for this engine |
| `STRATA_P2P_HANDOFF=0` | by its name, switches off another direct transfer | not known |
| `STRATA_NO_HW_SAMPLER=1` | the server does not read the cards' sensors itself. Several readers at once caused driver errors on our machine. It only works in the environment of the server, so `start.sh` sets it there. | fewer errors, not more speed |

## Exchange between the cards

| Switch | What it does | What it brought |
|---|---|---|
| `FNX_ASTRA_PF_LOCAL=1` | while reading, each card keeps the half of a sum that it has finished itself, instead of fetching it back from system RAM | reading +2.9 % (7.6K tokens), +3.8 % (26K) |
| `FNX_ASTRA_P2P_DEC=1` (only in `full`, `0` in `safe`) | while writing, the cards write their partial results directly into each other's memory. Short pieces of the prompt use this way too (see `FNX_ASTRA_SHORT`). **Needs [part 2](2-FULL-BAR.md) and [part 3](3-KERNEL-P2P.md).** | writing +3.4 to +3.7 % |
| `FNX_ASTRA_P2P_HCMIX=1` (only in `full`, `0` in `safe`) | while reading, the exchange in the middle of the HC part (one of the model's building blocks) goes directly into the other card's memory. Needs parts 2 and 3 as well. | reading 26K: 852.0 t/s, without it 833 to 835 |
| `FNX_ASTRA_P2P_HCSUM=1` (only in `full`, `0` in `safe`) | the same for the sums at the beginning of the HC part | reading 26K: 840.3 t/s, without it 833 to 835 |
| `FNX_ASTRA_P2P_HCATT=1` (only in `full`, `0` in `safe`) | the same for putting the results together after the attention part | reading 26K: 842.1 t/s, without it 833 to 835 |
| all three together | about 95 MiB more memory per card | reading 26K +3.4 % (two starts each), writing unchanged |
| `FNX_ASTRA_PF_SDMA=1` (only in `full`) | while reading, the card's copy engine (SDMA) sends the data for the three exchanges above, and the compute units keep computing. The sending card does the copying, so this is still a write. | reading +5.3 % at 7.6K and at 26K (one start each) |
| `ROC_P2P_SDMA_SIZE=0`, `GPU_FORCE_BLIT_COPY_SIZE=0` (only in `full`) | make ROCm use the copy engine for every size. Without the second one, copies up to 16 KiB still run on the compute units. | required for the line above |
| `HSA_FORCE_FINE_GRAIN_PCIE=1` (only in `full`) | ROCm then offers the kind of memory in which a card sees what the other one has written. Without it, the data never arrived in our test. The engine then does not start. | nothing alone, but required for all the `P2P_…` switches above |
| `FNX_ASTRA_PF_TRIM=1` | leaves out receive buffers that are not needed | saves memory, amount not measured alone |

## Reading the prompt

| Switch | What it does | What it brought |
|---|---|---|
| `FNX_PF_ROWS=2048` | how many tokens each block has. Two of the kernels below need exactly this value. | In an older version without these kernels, 26K prompt: 2,656 gave 657.4 instead of 634.6 t/s, 4,096 gave 674.9, but with a different answer |
| `FNX_ASTRA_PF=3` | faster expert kernels for reading. 1 = the first two steps of an expert (gate and up), 2 = its last step (down), 3 = both. Basis for `PF_TILES`. | not measured alone |
| `FNX_ASTRA_PF_TILES=1` | newer expert kernels that work through the data in tiles | reading 26K +10.8 % |
| `FNX_ASTRA_PF_ATTN=1` | faster attention kernel, needs `FNX_KV8=1` | reading 26K +9.0 % |
| `FNX_ASTRA_PF_SCORE=1` | faster calculation of which older tokens matter | reading 26K +1.8 % |
| `FNX_ASTRA_PF_HC=1` | divides the HC part between the cards | reading 26K +1.0 to +1.7 % with the exchange through system RAM. The direct exchange (`P2P_HC…` above) comes on top. |
| `FNX_ASTRA_PF_GDN_SCAN=1` | faster kernel for the model's recurrent layers | reading 26K +4.9 % |
| `FNX_ASTRA_IQ3_PF=1` | unpacks the 3-bit weights of the experts with fewer instructions while reading | together with `IQ3_GU`: reading −0.4 % at 7.6K, +1.3 % at 26K (one start each) |
| `FNX_ASTRA_SHORT=96` | text pieces of up to 96 tokens go through the writing path, which starts faster. 0 to 256. Rounds slightly differently. | not measured alone |
| `FNX_ASTRA_TAIL=512` | saves up to two more checkpoints near the end of a long system prompt, so that less has to be read again. 0 to 4096. | not measured alone |

## Writing the answer

| Switch | What it does | What it brought |
|---|---|---|
| `FNX_HC_SPLIT=1` | divides a large HC kernel into three smaller ones that suit the MI50's 60 compute units | not measured alone. Our notes disagree on whether the results are identical to the last bit. |
| `FNX_MOE_IQ3S=1` | our own expert kernel for the IQ3_S number format. With `FNX_ASTRA_IQ=7`, that one comes first where it fits. | not measured alone |
| `FNX_ASTRA_IQ=7` | packed expert kernels, added together: 1 = IQ2_S, 2 = IQ3_XXS, 4 = IQ3_S | 90.0 → 97.6 t/s on 13 December, older version |
| `FNX_ASTRA_HCD=1` | another HC kernel for up to 4 rows | not measured alone |
| `FNX_ASTRA_DN=1` | faster kernel for an expert's last step, for up to 4 rows | not measured alone |
| `FNX_ASTRA_QSA=1` | faster kernel for choosing which older tokens to look at | not measured alone |
| `FNX_ASTRA_KV_WORDS=1` | attention loads the conversation memory in groups of 32-bit words instead of single bytes. A byte load costs an MI50 about 3.7 times as much as a word load. | writing +2.5 % short, +5.3 % after a 7.6K prompt, +5.6 % after 26K (one start each) |
| `FNX_ASTRA_ROUTER_PAIRS=1` | the kernel that chooses the experts loads two 16-bit scale factors at once | nothing measurable in the whole model, although the kernel alone took 31 instead of 45 µs with two rows |
| `FNX_ASTRA_IQ3_GU=1` | unpacks 3-bit weights with fewer instructions, used when one token is computed at a time | with `IQ3_PF`: writing +0.6 to +1.0 % (one start each) |
| `FNX_ASTRA_CONF=0.5` | at temperature 0, guesses a second token only if the drafter is at least 0.5 sure of the **first** one | not measured alone |

## Memory on the cards

Memory is tight. With `full` and picture support, 937 to 939 MiB are free on our first card and 819 to 821 MiB on the second. Below 500 MiB the engine does not start. With `safe` it is 2,106 and 1,757 MiB.

| Switch | What it does | What it brought |
|---|---|---|
| `FNX_KV8=1` | stores the conversation memory (KV cache) with 8 bits | saves memory, and `PF_ATTN` needs it |
| `FNX_ASTRA_KV_FIT=1` | reserves only as much of it as the context needs | saves memory, amount not measured alone |
| `FNX_ASTRA_Q2=1` | computes directly with the 2-bit parts of the experts instead of widening them to 4 bits | saves about 1 GiB per card |
| `FNX_ASTRA_VSHIFT=65536` | moves 65,536 rows of the output table from the first card to the second, to make room for the picture reader. Only for this vocabulary (248,320 entries), in steps of 256. | makes pictures possible |
| `FNX_ASTRA_SPACE=1` | reuses the memory of saved conversation states | saves memory, amount not measured alone |
| `FNX_ARENA=0` | switches off a shared pool for conversation pages and experts | not measured |
| `FNX_EXPERT_RAM_GIB=off` | by its name, no experts in system RAM | not known |

## Loading and conversations

With all of these together, loading took us 47 seconds in `safe` and 50 seconds in `full`. A first start can take longer.

| Switch | What it does | What it brought |
|---|---|---|
| `FNX_ASTRA_LOAD=8` | number of loading threads, 0 to 8 | shorter loading, not measured alone |
| `FNX_ASTRA_SIMD=1` | uses the CPU's AVX2 instructions to convert data | shorter loading, not measured alone |
| `FNX_ASTRA_DIRECT=1` | splits 8-bit data between the cards before the upload | shorter loading, not measured alone |
| `FNX_ASTRA_LATE=1` | loads the word tables only after the experts | not measured alone |
| `FNX_ASTRA_RELEASE=1` | frees loading buffers earlier | not measured alone |
| `FNX_ASTRA_PARK_MIN=128` | keeps conversations from 128 tokens on in system RAM when you switch between them. The original value is 1,024. | short conversations do not have to be read again, not measured |
| `STRATA_MMQ_TIER_SORT=0` | not described in our notes | not known |

## Program arguments

| Argument | What it does | What it brought |
|---|---|---|
| `--native` | path of the first model file | |
| `--mtp`, `--draft-vocab` | folder of the draft model and its word list | |
| `--max-context 98304` | longest conversation in tokens. More needs more memory. | |
| `--spec 2` | guesses two tokens ahead | 3, 4 and 6 were slower |
| `--lookup 15` | by its name, guesses from text that has already appeared | not known |
| `--conversation-cache-mib 3072` | up to 3 GiB of system RAM for saved conversations | |
| `--batch 1` | one request at a time. We did not measure parallel use. | |
| `--vision` (only in `full`) | picture support. The reader needs about 1,070 MiB on the first card and 840 MiB on the second. `start.sh` removes this argument if the picture reader has not been built. | |

## Other entries

| Entry | What it does |
|---|---|
| `ROCM_PATH`, `HIP_PATH`, `lib_dirs` | where the ROCm copy from `build.sh` is |
| `HIP_VISIBLE_DEVICES=0,1`, `gpu` | which two cards the engine uses. Changing this is not enough if your machine has more AMD cards: the engine stops unless it sees exactly two. Pass only two into the container. |
| `vision` (only in `full`) | program and file of the picture reader, at most 1,024 tokens per picture |
| `STRATA_VISION_SPLIT=20` (inside `vision`) | after how many of its layers the picture reader changes from the first card to the second. The data goes through system RAM. Without this line, the whole reader sits on the first card, and there only about 545 MiB stay free. If you remove it, also set `HIP_VISIBLE_DEVICES` to `0` **inside `vision`**, otherwise the reader stops with `invalid HIP visibility`. The reader's flash attention has to stay off. With 20, the raw output for pictures of 64, 256 and 1,024 tokens was byte for byte the same as on one card, and the time was the same too (1.50 against 1.49 s for the largest). |

`STRATA_GPU_BUSY_FILE` is not in our configuration files. It tells the server to take sensor values from the file that `host/mi50-sensors.py` writes. Type `export STRATA_GPU_BUSY_FILE=/run/mi50-sensors/current.json` before `start.sh`. If the engine runs in a container, pass the **folder** `/run/mi50-sensors` into it, read-only. The file alone is not enough, because it is replaced by a new one every 5 seconds. This is only a display. It does not protect the cards.

## Switches we leave off

They are in the engine, but did not help us. The reasons are in [WHAT-DID-NOT-WORK](WHAT-DID-NOT-WORK.md).

| Switch | Why it is off |
|---|---|
| `FNX_ASTRA_P2P_PF`, `FNX_ASTRA_P2P_PFA` | the older way of direct writes while reading, for other sums. They do not work together with `PF_HC`, and an earlier measurement without it showed no clear gain. Both are set to `0` in our configurations. |
| `FNX_ASTRA_PF_GROUP` | slower |
| `FNX_ASTRA_PF_HC_EARLY` | gain too small for the extra risk, and none on top of the direct HC exchange |
| `FNX_ASTRA_PF_GDN_PROJ` | no gain |
| `FNX_ASTRA_PF_QG` | rounds differently, and our start-up test refuses it |
| `FNX_ASTRA_WIDE`, `FNX_ASTRA_BESIDE` | larger work groups, and work next to the exchange: writing 3 to 4 % slower, or no gain |
| `FNX_ASTRA_NL`, `FNX_ASTRA_Q8_PAIRS` | other orders for the expert weights and paired 8-bit loads: no gain in the whole model |
| `HSA_REV_COPY_DIR` | **would make the receiving card read.** `start.sh` removes it. |
| `HSA_ENABLE_SDMA` | changes how data is copied. `start.sh` removes it. |
| `GGML_CUDA_P2P` | **would allow reads from the other card.** `start.sh` removes it. |

## Power limit

We stay at **150 W per card**. All numbers here were measured with this limit. Short peaks above it are possible: in one short test phase, one card averaged 210.5 W over its few readings. The benchmark file does not record which limit was active. Our cards allow more, and other projects use 180 W, but we have not tested this version above 150 W. Lowering the clock saved power and always cost speed. Our cards offer no setting for the voltage.
