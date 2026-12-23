# mi50-lab: a 177-billion-parameter model writing 114 to 122 tokens per second on two AMD MI50 cards, limited to 150 W each

**2× MI50 32 GB · PCIe 3.0 x8 · Intel i7-7700 · 64 GB RAM · model in IQ3_S, 77.8 GiB · 150 W per card**

**Writing short answers went from 76.0 to 114.0 tokens per second (+50 %), with the same limit of 150 W per card. Reading long prompts gained less:** at 26,406 tokens we are 9 % ahead of the version we started from, but 9 % behind Strata 0.2.40.

This repository shows how to rebuild it, step by step: cooling, engine, card firmware, boot options and kernel. It uses [Strata](https://github.com/Niko1221/Strata) 0.2.32 with a commit from [freapsy's MI50 fork](https://github.com/freapsy/strata-mi50) and our own patches. Both are in one patch file, which the build script applies.

> **⚠️ Before you start any split engine on two MI50s, type `export FNX_PEER=0`.** Otherwise its start-up test may let one card read from the other. On our machine that hung the card, and we had to switch the machine off with the power button.

## Result

Our own measurements, 15–23 December 2026. Same machine, model, context size and power limit. Tokens per second, median of at least three starts each:

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/speed-dark.svg">
  <img src="docs/images/speed-light.svg" width="640" alt="Bar chart of the table below. This build is the fastest at writing and at reading the 7,570-token prompt, Strata 0.2.40 at reading the 26,406-token prompt.">
</picture>

| | freapsy's fork (`4505a97`) | Strata 0.2.40, with our fix | this build |
|---|---:|---:|---:|
| Writing, short answers | 76.0 | 75.7 | **114.0** |
| Writing, long answers | 66.9 | 82.7 | **122.2** |
| Reading a 7,570-token prompt | 639.9 | 760.8 | **853.1** |
| Reading a 26,406-token prompt | 845.9 | **1008.9** | 919.7 |

**We do not know of anyone else who has rebuilt this yet.** Mode `safe`, the one without flashing, has only run on our own cards, which were already flashed. If you try it, please [open an issue](https://github.com/mi50-lab/mi50-lab/issues) and say how it went, also if it failed.

- **Short** means four prompts with answers of up to 256 tokens each, **long** the same four prompts with up to 512 tokens each and thinking off.
- **Our draft word list is made for German and English answers.** In other languages, writing will probably be slower. [Part 1](docs/1-SOFTWARE.md#your-own-word-list) shows how to build your own.
- **The fork** is the version we started from (commit `4505a97`), not its latest state.
- **Strata 0.2.40** first gave unrelated answers to longer prompts on our cards. One changed line fixed that ([details](docs/MEASUREMENTS.md#strata-0240)). It ran with settings we chose from its documentation. We did not tune it further, so it may be able to do better. The scripts here do not build it.
- **Strata 0.2.32,** the version our patches build on, is in [MEASUREMENTS](docs/MEASUREMENTS.md#current-build-against-the-fork-and-strata-0232). It writes slower than this build and reads the 26,406-token prompt 1 % faster.
- **Other projects report faster reading,** more than 1,200 t/s on long prompts. See [MEASUREMENTS](docs/MEASUREMENTS.md#other-projects).

## The setup in brief

- **Model:** a mixture of experts with 176.9 billion parameters. Each token uses 10 of the 512 experts, so roughly 6 billion parameters are active (our estimate). Quantised to IQ3_S, 77.8 GiB in two files.
- **Context:** 98,304 tokens.
- **How 77.8 GiB fit on two 32 GB cards:** not all of it is on the cards. The model's two word tables (`token_embd` and `per_layer_token_embd`, 27.5 GiB) stay in system RAM, where the engine looks up each token. The other 50.3 GiB are divided between the two cards, about half each, because both compute every layer together. The rest of the card memory holds the context (8-bit, 98,304 positions) and working buffers.
- **Memory left on the cards:** about 938 and 820 MiB in `full` with pictures, 2,106 and 1,757 MiB in `safe`.
- **Draft model:** a small extra layer (MTP) guesses two tokens ahead, from a list of 43,303 tokens. The engine then checks them. Accepted: 58 % of the guesses for short answers, 65 % for long ones ([MEASUREMENTS](docs/MEASUREMENTS.md#answer-times-draft-guesses-and-free-pictures-18-december), measured with our list of 43,304 tokens).
- **Power at the wall:** 432 W for the whole machine while writing, 4.05 J per token. We measured this on 16 December with an earlier version (stage 9k), before the kernels of 16 to 23 December. See [MEASUREMENTS](docs/MEASUREMENTS.md#energy).

## Two modes

| | `safe` | `full` |
|---|---|---|
| What you change | only software | also card firmware, BIOS, boot options and kernel |
| Risk | heat, if the cooling is poor | **a card can be destroyed** |
| Writing speed, one start each | 109.7 short, 117.8 long | 113.9 short, 122.3 long |
| Reading speed, one start each | 793.5 at 7,570 tokens, 846.9 at 26,406 | 853.8 and 922.0 |
| Pictures | no (not tested) | yes, if you build the picture reader (part 3) |
| Guide | part 1 | parts 1, 2 and 3 |

**Start with `safe`.** On our machine, `full` wrote about 4 % faster than `safe` and read long prompts 8 to 9 % faster. We have not measured what the flash alone brings.

## What you need

- two AMD Instinct **MI50 with 32 GB** each. This setup fills them. We have not tried it with 16 GB cards.
- **strong cooling:** these cards have no fans. Ours climbed from 51 to 77 °C in 13 minutes, doing nothing.
- a power supply with two 8-pin **GPU** plugs per card, best on two separate cables. Never use a CPU cable. [Part 1](docs/1-SOFTWARE.md) explains both.
- 64 GB of system RAM, like ours. The engine's container may use 44 GiB of it.
- at least 150 GB of free disk space
- a machine that already runs Linux. We use Proxmox, with the engine in a container with Ubuntu 24.04. Part 1 shows how to create the container.

Our machine: ASUS PRIME Z270-A, i7-7700, both cards at PCIe 3.0 x8. We have tested nothing else.

## The way through

1. **[Software](docs/1-SOFTWARE.md):** cooling, power limit, build, model, first answer. Nothing is flashed.
2. **[Full bar](docs/2-FULL-BAR.md):** makes all 32 GB visible over PCIe, with firmware, BIOS and boot options. Optional and risky. It begins with a check whether your machine is suitable at all.
3. **[Kernel](docs/3-KERNEL-P2P.md):** lets the cards write directly into each other's memory. Also the picture support and the start of mode `full`. Optional, needs part 2.

To look things up:

- [TUNING](docs/TUNING.md): every switch, what it does and what it brought
- [MEASUREMENTS](docs/MEASUREMENTS.md): method, all stages, comparisons, limits
- [TROUBLESHOOTING](docs/TROUBLESHOOTING.md): error messages and symptoms we have seen, with cause and fix
- [WHAT-DID-NOT-WORK](docs/WHAT-DID-NOT-WORK.md): dead ends, with reasons
- [HARDWARE-NOTES](docs/HARDWARE-NOTES.md): temperatures and other details of our machine
- [`tools/measure.py`](tools/measure.py): our measurement, with the same text prompts and the four free pictures of 18 December. The camera pictures of earlier tests were our own and are not published.

## How far this is tested

- We use this engine and these settings every day. The speeds above come from that installation, from five starts shortly before and after it went into daily use on 23 December.
- In an empty Ubuntu 24.04, the scripts here built the engine, the draft model and the picture reader without errors. We built the engine and the picture reader there again with the patches of 23 December: the compiled GPU code of the engine is byte for byte the same as in our daily version. The measured speeds used a word list with one more entry than the one here (43,304 instead of 43,303).
- That new build runs on our cards, with the settings of both modes. We started each once, on 23 December. Speed and answers matched our daily version, except that `safe` is a little slower, as expected.
- The scripts in `host/` (power limit, emergency shutdown, sensor service, fan control) ran once on our machine, on 18 December, partly in test mode. See [part 1, step 5](docs/1-SOFTWARE.md#5-power-limit-150-w).
- **`safe` has never run on unmodified cards.** Our test used our modified machine, with the new VBIOS and our own kernel, only without direct access between the cards.

## The model

We use [SC117's **abliterated** version](https://huggingface.co/SC117/Swift-1.5-Qwen3.8-Flash-Next-GSQ-RCO-abliterated-GGUF) of [UkisAI's Swift 1.5 Flash-Next](https://huggingface.co/ukisai/Swift-1.5-Qwen3.8-Flash-Next-GSQ-RCO-GGUF), which is based on `Qwen/Qwen3.8-Flash-Next`. Abliterated means that the weights were edited so that the model refuses less. It is an IQ3_S quantisation, 77.8 GiB in two files. The picture file comes from UkisAI.

The model is not MIT. Both pages give the licence as "other". UkisAI's part is under `swift-open-license-1.0`, and the Qwen parts have their own licence. We do not distribute any weights, and no card firmware either.

## Credits

- **Niko1221** and contributors for Strata. Its split engine derives from sFNX by **johnfink8**.
- **freapsy** for the MI50 fork and the split engine branch we built on, and **bigki** for two commits in our base.
- **pfandl** for the [gfx906 fork](https://github.com/pfandl/strata-gfx906) that our picture reader comes from.
- **shjszwh** for the MI50 port in [mixa3607/ML-gfx906](https://github.com/mixa3607/ML-gfx906) (PR 38), which we adapted to measure Strata 0.2.32.
- **evilJazz** for the [MI50 VBIOS notes](https://gist.github.com/evilJazz/14a4c82a67f2c52a6bb5f9cea02f5e13).
- **[Oki92](https://github.com/Oki92) a.k.a. BullnToast** for the kernel, its build steps and the air duct.

**Who did what:** Felix (mi50-lab) provided the hardware, made the decisions and did the hands-on tests. **Most of the code, the measurements and these texts come from AI models,** Claude and GPT-6.3 Astra. The switches are called `FNX_ASTRA_*` because Astra wrote them.

## Licence

Our own code and texts are under the MIT licence, see [LICENSE](LICENSE). Exceptions: two of the four test pictures in `data/images/` (CC BY-SA 2.0; the other two are public domain, see [`data/images/CREDITS.md`](data/images/CREDITS.md)) and the two-line kernel change (`patches/kernel-0458.patch` and part 3, GPL-2.0). The notices of the projects we build on are in [THIRD-PARTY.md](THIRD-PARTY.md).
