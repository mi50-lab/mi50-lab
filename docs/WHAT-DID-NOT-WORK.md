# What did not work

Failures and dead ends from running a large mixture-of-experts model on two AMD Instinct MI50 cards with a patched Strata engine. "Reading" means processing the prompt, "writing" means generating the answer. Percentages are changes in tokens per second on our machine (Z270 board, i7-7700, 150 W per card unless noted).

> **If you try any of this yourself:** type `export FNX_PEER=0` before every start of a split engine. The first entry says why. The steps that do work are in parts [1](1-SOFTWARE.md), [2](2-FULL-BAR.md) and [3](3-KERNEL-P2P.md).

## Things that can cost you a day, or a card

**Reading from the other card hangs it.** With direct card-to-card access (P2P), writes work on our machine and reads do not. We suspect the CPU's PCIe controller (Kaby Lake) but have not isolated the cause. The card could not be reset. We had to switch the whole machine off with the power button, so unsaved work in all other systems on it can be lost. The engine's original start-up test contains such a read, and `FNX_PEER=0` turns that test off. Our build no longer contains it. This switch does nothing for other programs, and allowing P2P in the kernel does not protect you either, because it allows reads as well.

**New VBIOS plus Above 4G Decoding: no start.** We flashed the first card while Above 4G Decoding was still on. After the restart, our board hung before the boot menu until we turned the setting off. The card then had no addresses, and the flash tool could not open it. We had to give it addresses by hand (`setpci`) before we could flash the original VBIOS back. That worked, but only because the card still responded. The record is [below](#how-we-got-our-first-card-back). After that we did it in the order of [part 2](2-FULL-BAR.md): first the BIOS setting and the boot options with the old VBIOS, then the flash.

**`pci=nocrs` without `iommu=pt`: no disk.** The NVMe drive and USB disappeared, in two attempts. We needed `pci=nocrs` because, with Above 4G Decoding off, Linux has to assign the card addresses itself. Our explanation: with this option, Linux reserved so much address space for PCI that nothing was left for the other devices. With `iommu=pt` added, the next start worked. That fits, but we have not proved it, and it may not help on another board.

**Letting the cards sleep probably crashed their firmware.** After 83 sleep and wake cycles, sensors could only be read in part, so our temperature monitoring was blind. Since we set the driver option `runpm=0`, it has not come back.

**Connecting only one of the two 8-pin sockets.** The card beeps and does not start.

**Setting the power limit too early.** After a restart, one card was back at its default of 225 W, because our service had run before the driver was ready. Since then a timer sets the limit again every five minutes.

## Getting P2P writes to work

**ROCm silently gives you the wrong memory.** Without `HSA_FORCE_FINE_GRAIN_PCIE=1`, `hipExtMallocWithFlags` with the fine-grained flag returned ordinary cached memory and no error. The receiving card never saw the data while its kernel was running. Our first test simply timed out.

**`hipDeviceCanAccessPeer` grants nothing.** It only says whether access is possible. Our first real run ended in a page fault on the first write to the other card. The target memory has to be opened with `hsa_amd_agents_allow_access`. The two AI models that write and review most of our code, Claude and GPT-6.3 Astra, had both missed this. We open only the small transfer buffers, nothing else.

**A buffer race with changing block sizes.** The position of a shared buffer depended on the block length, so transfers of different sizes could overlap. Astra found this in a second review, not in a test. The buffer now starts at a fixed position.

**Our first P2P for reading showed no clear benefit** (`FNX_ASTRA_P2P_PF` and `_PFA`). In isolation the transfers were about twice as fast (4.13 → 1.71 ms and 8.15 → 4.29 ms per exchange). We calculated at most 8 % less reading time, assuming that the cards never compute and transfer at the same time. In the engine, the 26K prompt gained 0.5 % and the 7.6K prompt lost 0.1 %. It also cost about 67 MiB per card. It stays off. For another part of the work, direct writes did help later, see the HC split below.

## Making reading faster

**The first tensor split of our December series nearly halved reading speed.** In a tensor split, both cards work on every layer. Writing rose from 82.8 to 108.5 t/s, but reading 26K tokens fell from 840.1 to 449.8 t/s (7.6K: 650.9 to 445.5). Our four-image test took 36.7 s instead of 7.6 s. Most of the later work went into winning this back.

**Bigger blocks help, but not enough.** Reading in blocks of 2 × 4,096 tokens instead of 2 × 2,048 gave 674.9 instead of 634.6 t/s, but the answer to the 26K prompt changed. 2 × 2,656 gave 657.4 with the same answer. We measured both with image support off. Moving the image reader to the other card left 210 MiB free there, so we stopped that run. By our estimate, even endless blocks would have ended at about 740 t/s. New kernels got us further.

**Grouping the expert work** (`FNX_ASTRA_PF_GROUP`) was slower: 624.1 instead of 632.8 t/s.

**Splitting the HC work between the cards needed three attempts** (HC is one of the model's building blocks). The first version failed its own self-test and switched itself off. The second one worked and cut HC time from 6.79 to 3.12 s. But waiting grew from 0.57 to 3.25 s, because the data went through system RAM. What remained was 1.0 to 1.7 %, depending on which other kernels were on. In the third version, the cards write this data directly into each other's memory. That brought another 3.4 % on the 26K prompt, and it is now part of `full`.

**Starting that exchange earlier** (`FNX_ASTRA_PF_HC_EARLY`) looked like 0.24 s saved in the profile, but only about 0.1 s by measured speed (796.4 → 798.7 t/s). We left it off: that is too little for more coordination between the cards, where a mistake can mean a hang. On top of the direct writes it brought nothing either (two starts with it: 866.1 and 864.8 t/s, two without it: 864.8 and 864.3).

**Faster recurrent projections** (`FNX_ASTRA_PF_GDN_PROJ`) saved 0.05 s in the profile and nothing in measured speed (796.4 → 795.3 t/s).

**Merging the attention's Q and gate projections** (`FNX_ASTRA_PF_QG`) rounds differently, and the start-up test refused it. It would need a quality test first.

The next three experiments are not part of this repository. We timed the first two on 20 December. For each, we used the same build with the change off and on, three starts each, in the order off, on, on, off, off, on. The speeds are medians.

**A kernel for small expert jobs** read a little faster: 870.3 → 874.3 t/s for the 26K prompt (+0.5 %) and 798.6 → 811.7 t/s for the 7.6K prompts (+1.6 %). Writing speed barely changed, and all test answers matched. We left it out. That is too little for one more code path.

**Reusing the inputs of overlapping windows.** In the model's recurrent layers, each output row of a short convolution reads four input rows, so neighbouring rows share three of them. Our version computed two rows at once. Both cards passed the start-up checks, and all test answers matched. But reading got slightly slower: 868.2 → 863.8 t/s (26K, −0.5 %) and 808.1 → 801.1 t/s (7.6K, −0.9 %). There was not much to gain anyway: in an earlier profile, this convolution and the update of its history together took about 2 % of the time on each card.

**Trying to speed up the QKVZ projection.** In an earlier profile of the 26K prompt, this matrix product in the recurrent layers took about 4.3 of 30.2 seconds on each card. The new version failed its first test on one card: with one synthetic input row, the results were not identical to the original. So we stopped before timing it. An earlier test kept the unpacked weights of this projection in memory. This saved 82 to 90 ms of preparation per card, but we saw no overall gain (33.20 s with it, 33.16 s without it, one run each).

The next experiments are from 23 December. All answers stayed the same.

**Larger work groups for the expert kernels** (`FNX_ASTRA_WIDE`) made writing 3 to 4 % slower. **Doing other work next to the exchange** (`FNX_ASTRA_BESIDE`) brought nothing. We expected more, because the same idea had helped with another model.

**A faster kernel, but not a faster model.** `FNX_ASTRA_ROUTER_PAIRS` loads two 16-bit scale factors at once, and the kernel that chooses the experts then takes 31 instead of 45 µs with two rows. In the whole model we could not measure any difference.

**Swapping data inside the card with DPP instructions** was up to 35 % faster in single kernels. In the whole model, writing stayed at 114 t/s. Together with two other changes, reading the 7.6K prompt went from 850 to 868 t/s in one start. We left all three out of this repository.

## Switches that did nothing for us

Tested on 2–3 December with Strata as a layer split. They may behave differently in newer versions.

| Setting | Effect on writing |
|---|---:|
| `--pipeline-windows 1` instead of 2 | −10 % |
| `--spec 4` (four draft tokens) | −5 % |
| Layer split 26/22, two comparisons | −3.1 / −4.6 % |
| `STRATA_EXPERT_V2` | −3.1 % |
| `STRATA_GDN_SPLIT` | −0.8 % |
| `STRATA_FUSE_CONVAB` | ±0 |
| `STRATA_EXP_DOWN_H2` | within noise, and different text in 1 of 3 starts |

On the tensor split, 3, 4 or 6 draft tokens were slower than 2.

**Undervolting** is not available: our cards do not offer the voltage controls. Capping the clock saves power, but all three caps we tried made writing slower. With llama.cpp at 130 W, a cap of 1,485 MHz drew 21 % less power and was 6.5 % slower.

## Mistakes in our own process

**We lost 3 % in a merge.** After moving to Strata 0.2.32, writing dropped from about 111 to 107.6 t/s. We first suspected the newer kernels for the IQ formats, wrongly. What was missing was a commit by freapsy, `1721f1c`: we had compared only the split engine folder, and the change is outside it. With the commit back in, it was about 111 again. Compare the whole source tree.

**Small benchmarks mislead.** One change saved 5 µs per operation in isolation and gave +0.1 % in the engine. Moving the layer split to 25/23 gave +3.1 % in a short test and +1.1 % with long, realistic answers.

**Our script skipped two measurements.** It found an error message from the previous run in the log and stopped. Two combinations of reading switches were therefore never measured.

**We mislabelled our prompts.** The first version of our tables said 6.5K and 23K tokens. Those were estimates. The engine counted 7,570 and 26,406.

## How we got our first card back

> **This is a record, not a recipe. Do not copy it.** The addresses fit only our machine and our first card. A wrong one changes another device.

We had flashed the first card too early, with Above 4G Decoding still on. After we had turned it off, the card had no addresses, and the flash tool could not open it. At that time we did not know the boot options yet. With them you should not need any of this.

**1. Let Linux find the card again, without its driver.** `0000:00:01.0` is the PCIe port of the CPU that the card is plugged into.

```
echo 0 > /sys/bus/pci/drivers_autoprobe
echo 1 > /sys/bus/pci/devices/0000:00:01.0/remove
sleep 2
echo 1 > /sys/bus/pci/rescan
sleep 3
./amdvbflash -i
```

The tool still reported `register aperture not available … device detection failed`, because two of the card's memory windows had no address.

**2. Give the card addresses by hand.** `03:00.0` is the card, `01:00.0` and `02:00.0` are two bridges that belong to it. The last two lines put the windows at `0x40_0000_0000` and `0x48_0000_0000`.

```
setpci -s 03:00.0 COMMAND=0x0002:0x0002
setpci -s 01:00.0 COMMAND=0x0006:0x0006
setpci -s 02:00.0 COMMAND=0x0006:0x0006
setpci -s 03:00.0 BASE_ADDRESS_1=00000040
setpci -s 03:00.0 BASE_ADDRESS_3=00000048
./amdvbflash -i
```

Now the card was in the list, with `113-D1631700-111` and `pass`.

**3. Write the original back,** with `-p`, then read it with `-s` and compare the checksums. Then we switched the machine off completely.

**What was weak about it:**

- **The order was wrong.** The first line switches the card's memory access on, and only then come the addresses. It should be the other way round.
- **We wrote only the upper half of each address.** This is only right if the lower half is empty (`setpci -s 03:00.0 BASE_ADDRESS_0 BASE_ADDRESS_2` prints `0000000c` twice).
- **The range must be free.** Nothing in `/proc/iomem` may lie between `4000000000` and `4fffffffff`, and the CPU needs at least 39 bits of physical addresses. Even then, a free range in this list is no proof. Linux does not know about addresses you set by hand.
- **The bridges in front probably did not pass these addresses on.** We assume that the tool only needed a small window below 4 GB that kept its address. So it may fail on other boards.
- **`-s 03:00.0` names no domain.** On a machine with several PCI domains, it can hit a second device.
- **The first commands affect more than the card.** `remove` takes away everything behind that port, and `drivers_autoprobe` and `rescan` apply to the whole machine.
- The second card has another port and other bridges. We have not done it there.

**About our test entry in part 2, step 5a:** it also had `panic=15`, which restarts the machine 15 seconds after a kernel crash. It was there when we flashed. We would leave it out today.
