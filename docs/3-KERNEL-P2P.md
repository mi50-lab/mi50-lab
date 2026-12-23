# Part 3: direct writes from card to card (kernel and mode `full`)

> ## ⚠️ Writing is fine, reading hangs the card
>
> After this part, each card can reach the other card's memory directly. On our machine **only writing works. Our read test hung a card.** The card could not be reset, and the machine had to be switched off with the power button.
>
> The kernel change allows **both**. It does not protect you. From now on, **any** program that may use both cards can hang one by reading from the other. So:
>
> - `export FNX_PEER=0` before you start any split engine, not only ours
> - never set `GGML_CUDA_P2P` (llama.cpp), **not even to `0`**: the program only looks whether it exists
> - never set `FNX_PEER`, `FNX_PF_PEER` or `FNX_PF_RCCL` to `1`
> - never set `HSA_REV_COPY_DIR`: the receiving card would then do the copying, and that is a read
> - do not run general "P2P" or "peer bandwidth" tests. Most of them read as well.
> - these switches only work in programs that know them. **Before you try other GPU software, start the normal kernel.**

**The gain:** `safe` against `full`, one start each:

- writing: 109.7 → 113.9 t/s for short and 117.8 → 122.3 t/s for long answers
- reading: 793.5 → 853.8 t/s at 7,570 tokens and 846.9 → 922.0 t/s at 26,406 tokens

**You need first:** [part 2](2-FULL-BAR.md), complete, including step 8. Both cards must show `[size=32G]`. With 16 GB visible, the kernel change does nothing.

## Why the kernel needs a change

The two cards sit on two ports of the CPU. Between such ports, Linux allows direct traffic only if it knows that this CPU passes it on. It has a list of known chips for this, and ours is not on it. The driver then logs:

```
PCIe P2P access from peer device … is not supported by the chipset
```

Our CPU (Kaby Lake, i7-7700) reports itself as `8086:591f`. You have checked yours at the beginning of part 2. With another number, the lines below do nothing for you. Now look for the message:

```
dmesg | grep -i 'P2P access'
```

**Stop if** it does not appear. Then this list is not what is missing on your machine.

**AMD Zen (Ryzen, Threadripper, EPYC): probably no kernel change.** Linux treats every AMD CPU from Zen (family `0x17`) on as able to pass this traffic on, and it checks this before the list (`cpu_supports_p2pdma()` in `drivers/pci/p2pdma.c`). Thanks to a reader on Level1Techs for the hint. On such a machine, the message above should not appear. If you go through part 2 there anyway, at your own risk, skip the kernel and go on with [check 1](#check-1-does-linux-allow-it) on your normal kernel. **We have not tested this on any AMD machine.** Also, the normal kernel then already allows reads between the cards, for every program. The warning at the top of this page applies to you as soon as part 2 is done.

The change applies to **all** devices on this CPU, not only to the two MI50s.

## The two lines

The kernel patch comes from Oki92.

In the kernel source, in `drivers/pci/p2pdma.c`, the list is called `pci_p2pdma_whitelist`. These two lines are added:

```
	/* Intel Kaby Lake host bridge (local test, ASUS Z270) */
	{PCI_VENDOR_ID_INTEL,	0x591f, REQ_SAME_HOST_BRIDGE},
```

As a patch, in the form used for our kernel. The same patch is in this repository as a file, [`patches/kernel-0458.patch`](../patches/kernel-0458.patch), with a short header:

```diff
--- a/drivers/pci/p2pdma.c
+++ b/drivers/pci/p2pdma.c
@@ -540,6 +540,8 @@ static const struct pci_p2pdma_whitelist_entry {
 	{PCI_VENDOR_ID_INTEL,	0x3c01, REQ_SAME_HOST_BRIDGE},
 	/* Intel Xeon E7 v4/Xeon E5 v4/Xeon E3 v4/Xeon D */
 	{PCI_VENDOR_ID_INTEL,	0x6f00, REQ_SAME_HOST_BRIDGE},
+	/* Intel Kaby Lake host bridge (local test, ASUS Z270) */
+	{PCI_VENDOR_ID_INTEL,	0x591f, REQ_SAME_HOST_BRIDGE},
 	/* Intel Xeon E7 v3/Xeon E5 v3/Core i7 */
 	{PCI_VENDOR_ID_INTEL,	0x2f00, REQ_SAME_HOST_BRIDGE},
 	{PCI_VENDOR_ID_INTEL,	0x2f01, REQ_SAME_HOST_BRIDGE},
```

The line with `0x6f00` comes from commit `e7b44579a6b4495c03720da49f2eeaf13a94ba69` in the main Linux kernel. The Proxmox source we used did not have it yet, so that commit is applied first, as a patch of its own.

We will not propose our two lines to the Linux kernel, because they also allow the reads that hang the cards.

## Building it on Proxmox

Oki92 built our kernel and gave us the steps from the build log. We installed the result. We have run steps 1 to 4 ourselves in an empty Debian 13, and they worked as described. **We have not repeated the long build in step 5.**

**Where:** in a Debian 13 (trixie) container, as root, not on the machine whose kernel you want to change. Use a fast computer. With 32 CPU cores it took about 17 minutes of compiling, and about 49 minutes with all package checks. `dpkg` warns that running as root is not recommended. It worked anyway.

**Which version:** 7.0.14-31 is what we run. If your host already has a newer kernel, do not go back to this one: build from the source of your version, with its names and numbers in all commands below, or stay with `safe`.

**1. Get the source.** About 1.8 GB.

```
apt update
apt install git build-essential devscripts equivs debhelper dh-python python3 \
  sphinx-common dh-autoreconf python3-sphinx
git clone https://git.proxmox.com/git/pve-kernel.git
cd pve-kernel
git checkout a98696cc3c2e
git submodule update --init --depth 1
( cd submodules/zfsonlinux && git submodule update --init --depth 1 )
git submodule status --recursive
```

This commit is version 7.0.14-31. Expected at the end, four lines:

```
 d28b7c099eda… submodules/ubuntu-kernel
 7970b7192632… submodules/zfsonlinux
 71a9f9578616… submodules/zfsonlinux/upstream
-3331601f6dc5… submodules/zfsonlinux/upstream/scripts/zfs-images
```

**The first three must not begin with a sign** like `-` or `+`. The `-` in the last line is fine: these are only test images for ZFS. Because of `--depth 1`, git may first report that it cannot find the commit of `ubuntu-kernel`. It then fetches that commit directly, by itself.

**If one of the first three lines begins with a sign:** run `git submodule update --init --recursive` (a larger download) and look again. Only go on when these three are right.

**2. Add the patches.** Put both files into `patches/kernel/`. The build applies them in the order of their numbers. Ours were called `0456.patch` (the commit from the main kernel) and `0458.patch` (the two lines).

The first one comes out of the Linux source with `git format-patch -1`:

```
git clone --filter=blob:none --no-checkout https://github.com/torvalds/linux.git ../linux-upstream
git -C ../linux-upstream format-patch -1 --stdout e7b44579a6b4495c03720da49f2eeaf13a94ba69 > patches/kernel/0456.patch
cat patches/kernel/0456.patch
```

Expected: the full commit name in the first line, and a change that only adds a comment and the line with `0x6f00`. (The `clone` needs about 2 GB more.)

The second one is in our repository. Do not copy it from a web page or a PDF: it contains tabs, and they get lost.

```
git clone --depth 1 https://github.com/mi50-lab/mi50-lab.git ../mi50-lab
cp ../mi50-lab/patches/kernel-0458.patch patches/kernel/0458.patch
sha256sum patches/kernel/0458.patch
```

Expected: `094c7f1310556c7408ee4ccf08500d170f2ee63a7b0ea7ff181fb91f891f839a`

**3. Give the kernel its own name,** so that it is installed next to the normal one and does not replace it:

```
sed -i 's/^KREL_EXTRA=$/KREL_EXTRA=-p2pkbl/' Makefile
grep -n '^KREL_EXTRA' Makefile
```

Expected: `13:KREL_EXTRA=-p2pkbl`. **Stop if** there is anything else after the `=`, or nothing. With nothing, the new kernel would have the same name as the normal one.

**4. Install what the build needs.** The list of packages only exists after the first command, which also applies the patches:

```
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
unset LIBCLANG_PATH
make build-dir-fresh
mk-build-deps -ir -t "apt-get -y -qq" proxmox-kernel-7.0.14/debian/control
```

**Stop if** one of the last two commands reports an error, for example that a patch does not fit. If both went well, do the **source check**:

```
grep -n '0x6f00' proxmox-kernel-7.0.14/ubuntu-kernel/drivers/pci/p2pdma.c
grep -n '0x591f' proxmox-kernel-7.0.14/ubuntu-kernel/drivers/pci/p2pdma.c
grep -x 'Package: proxmox-kernel-7.0.14-31-p2pkbl-pve' proxmox-kernel-7.0.14/debian/control
```

Expected: exactly one line from each command. **Stop if** one shows nothing or more.

**5. Build.** In the same terminal:

```
export LC_ALL=C DEB_BUILD_OPTIONS=parallel=$(nproc)
make clean
nice -n 10 make SKIPABI=1 deb
```

`make clean` deletes the prepared folder. The build creates it again, with the patches. **So do the source check from step 4 once more after the build.**

`$(nproc)` uses all CPU cores. Write a smaller number there if the machine has other work to do. The first two lines of step 4 matter if ROCm is installed on that machine: its compiler breaks the kernel build. `SKIPABI=1` turns a check of the kernel's symbols into a warning.

Expected: eight `.deb` files. Look at the one you need, and write down its checksum:

```
dpkg-deb -f proxmox-kernel-7.0.14-31-p2pkbl-pve_*.deb Package Version Architecture
sha256sum proxmox-kernel-7.0.14-31-p2pkbl-pve_*.deb
```

**6. Install only the kernel,** on the machine with the cards. Copy the file into a new, empty folder there, and compare the checksum. First let `apt` only show what it would do (`-s`):

```
uname -r
df -h /boot
sha256sum proxmox-kernel-7.0.14-31-p2pkbl-pve_*.deb
apt -s install ./proxmox-kernel-7.0.14-31-p2pkbl-pve_*.deb
```

**Stop if** the checksum is different, or if `apt` wants to remove a kernel. `uname -r` shows your normal kernel, for us `7.0.14-31-pve`. Use your name in the commands below. Then install:

```
apt install ./proxmox-kernel-7.0.14-31-p2pkbl-pve_*.deb
ls -l /boot/*p2pkbl*
proxmox-boot-tool kernel list
```

Expected: a `vmlinuz` and an `initrd.img` with the new name, and the new kernel in the list. If you build driver modules of your own (DKMS), also copy and install the matching `proxmox-headers-7.0.14-31-p2pkbl-pve`, in the same command. Leave out the other packages, above all `proxmox-kernel-7.0` and `proxmox-headers-7.0`.

**This kernel is not signed.** Secure Boot must be off, or it will not start.

**7. Try it once.** First **switch off the automatic start of the container and of every other program that uses the cards.** With the new kernel, one that reads from the other card can hang it. Cooling, power limit and emergency shutdown stay on.

Write down which kernel is pinned now, if any:

```
proxmox-boot-tool kernel list | tee /root/kernel-before.txt
```

Then pin the normal kernel as the default, and the new one for the next start only:

```
proxmox-boot-tool kernel pin 7.0.14-31-pve
proxmox-boot-tool kernel pin 7.0.14-31-p2pkbl-pve --next-boot
proxmox-boot-tool kernel list
```

Expected: both kernels in the list, the normal one pinned, the new one only for the next boot. If a command asks whether to refresh, say yes. These commands also worked on a second Proxmox machine, which has GRUB without the separate boot partition. Then `reboot`.

If only one card works with the new kernel, type `systemctl stop mi50-guard.timer`, or the machine switches itself off after about five minutes. Start the timer again before you put load on the cards.

**Way back,** at any time:

```
proxmox-boot-tool kernel unpin --next-boot
proxmox-boot-tool kernel pin 7.0.14-31-pve
proxmox-boot-tool refresh
reboot
```

The first line only matters if the one-time choice is still open. If the machine hangs, choose the normal kernel in the boot menu first. Afterwards `uname -r` must show `7.0.14-31-pve`. Only then can you remove the new kernel (and its headers, if you installed them):

```
apt remove proxmox-kernel-7.0.14-31-p2pkbl-pve
```

At the end, restore what `kernel-before.txt` shows: pin that kernel, or type `proxmox-boot-tool kernel unpin` if none was pinned. Then `proxmox-boot-tool refresh`.

**8. Make it the default,** but only after the checks below and a successful start of the engine. Then you can also switch the automatic start of the engine's container on again:

```
proxmox-boot-tool kernel pin 7.0.14-31-p2pkbl-pve
proxmox-boot-tool refresh
```

From now on, the machine stays on this kernel. Updates from Proxmox do not contain the two lines. For every update, also for security fixes, you have to build again.

## Other systems (not tested by us)

The idea is the same everywhere: take the source of the kernel you are running, add the two lines to `drivers/pci/p2pdma.c`, build, and install it next to the old kernel. Follow your distribution's own guide. These settings were on (`=y`) in our kernel. We did not change them, and they were not enough without the two lines:

```
CONFIG_PCI_P2PDMA  CONFIG_ZONE_DEVICE  CONFIG_HSA_AMD  CONFIG_HSA_AMD_P2P  CONFIG_DMABUF_MOVE_NOTIFY
```

Many distributions store them in a file. This shows them: `grep -E 'PCI_P2PDMA|ZONE_DEVICE|HSA_AMD|DMABUF_MOVE_NOTIFY' /boot/config-$(uname -r)`

## Check 1: does Linux allow it?

On the host, after the restart:

```
uname -r
dmesg | grep -i 'P2P access'
grep p2p_links_count /sys/class/kfd/kfd/topology/nodes/*/properties
```

Expected:

- the name of the new kernel
- **no** line with `not supported by the chipset`
- the value `1` for both cards. On our machine these are `nodes/1` and `nodes/2`. `nodes/0` is the CPU and does not matter. With other graphics chips in the machine, the numbers can be different.

**Stop if** the value is `0` for a card. Check that both cards still show `[size=32G]`, and that you started the new kernel.

Also check the power limit (part 1, step 5), and that all disks are there.

## Check 2: do the writes arrive?

[`tools/pushbench.hip`](../tools/pushbench.hip) is our test program. **It only writes to the other card.** Each card then checks its own memory for errors. On our machine it ran 196 series without a single wrong value.

> Do not replace it with another P2P test. If it reads from the other card, the card hangs.

Build it where the engine is, with the three paths from part 1 set. (We have built it with exactly these lines in an empty Ubuntu 24.04. The runs on our cards used a ROCm that was already installed.)

```
export ROCM_PATH=$WORK/rocm HIP_PATH=$WORK/rocm
export PATH=$WORK/rocm/llvm/bin:$WORK/rocm/bin:$PATH
export LD_LIBRARY_PATH=$WORK/rocm/lib
hipcc -O3 --offload-arch=gfx906 "$REPO/tools/pushbench.hip" -o "$WORK/pushbench"
```

**Stop if** `hipcc` reports an error.

Stop the engine. On the host, check the power limit with `/usr/local/sbin/mi50-powercap.sh --status` and that `systemctl is-active mi50-guard.timer` says `active`, and watch the temperatures as in part 1, step 12. Stop the test at 80 °C, if readings go missing or if a fan stops. Then, in the container, run three stages, **one at a time**. The first one transfers nothing:

```
export HSA_FORCE_FINE_GRAIN_PCIE=1
unset HSA_ENABLE_SDMA GGML_CUDA_P2P HSA_REV_COPY_DIR
"$WORK/pushbench" info
```

Expected: two lines with `"type":"device"`, both with `"can_access":1` and `"wall_khz":25000` (the engine needs this clock value), and a last line with `"type":"done"`. Only then go on with the short write test:

```
"$WORK/pushbench" push-small
```

If it also ends with `"type":"done"`, run the complete one:

```
"$WORK/pushbench" all
```

**Stop if** a line says `"type":"error"`, if the line with `done` is missing or if nothing moves any more. Do not simply try again. Look at the kernel log first, and restart with the normal kernel.

| Message | Meaning |
|---|---|
| `peer_unavailable` | the kernel does not allow access. Back to check 1. |
| `HSA_FORCE_FINE_GRAIN_PCIE=1 missing` | the switch is not set. The test stops before it does anything. |
| `kernel_timeout` | one card waited in vain for the other. |
| `process_timeout` | the test as a whole took too long (limits: 15, 20 and 200 seconds). |
| `mismatch` | wrong data arrived. Do not use mode `full`. |
| `fp16_range` | a value was too large for the FP16 number format. It did not happen in our runs. Do not use mode `full`. |

Close this terminal afterwards, so that the settings do not stay.

## Picture support (optional)

Skip this if you only want text. Only mode `full` uses it. `safe` is text only because we have tested pictures only in `full`.

You need UkisAI's picture file. If you left it out in part 1, step 9, download and check it now as described there. Then, in the container, in a new terminal with the three paths from part 1 set:

```
bash "$REPO/scripts/build-vision.sh" "$WORK"
```

Expected at the end: `VISION-OK`.

If it stops in the middle, run it again. If it stops at the same place, delete `$WORK/fork`, `$WORK/llama.cpp` and `$WORK/build-vision` first. **Without `VISION-OK`, pictures will not work.** If the reader program is missing, `full` starts for text only, even if the folder is there. A reader that is there but not checked, or a missing picture file from part 1, step 9, stops the start. To go on without pictures, move `$WORK/build-vision` away.

## Start the engine in mode `full`

Without the picture reader, the script says `no picture reader found, starting without pictures` and starts for text only. We have measured `full` only with pictures.

**On the host,** check the power limit and the guard timer again, as before the write test, and keep the temperature display open. Stop the server at 80 °C, if readings go missing or if a fan stops.

**In the container,** stop the old server and move `$WORK/engine.log` away, because both modes write to it. Then, in a new terminal there, with the three paths from part 1 set:

```
export FNX_PEER=0
bash "$REPO/scripts/start.sh" "$WORK" "$MODELS" full
```

We have started the build from this repository once in this mode. All 35 check answers were the same as from our daily version, at most 71 °C. Loading took 50 seconds.

`$WORK/engine.log` should contain the lines from part 1, with two differences: `fnx: MI50 host-only build …` is missing, because the push switches are on now, and `PF_LOCAL=1` now says `push exchange`. The reading start-up test stays off, as in `safe` (part 1, step 12). These lines are from our log. The ones with `card 0` appear for `card 1` too:

```
astra: card 0 P2P_DEC=1 (bundled)
astra: card 0 P2P_HCATT=1
astra: card 0 P2P_HCSUM=1, scatter and full sums
astra: card 0 P2P_HCMIX=1, FP32 mixed only
astra: card 0 PF_LOCAL=1 (push exchange)
astra: HC push scatter and gather match PF_LOCAL on both cards (FP32 bits)
astra: push self-test OK, both directions, 2 patterns, receiver checked every word
astra: PF_SDMA=1 HIP 0 -> 1, sender stream, local flag wait
astra: PF_SDMA=1 HIP 1 -> 0, sender stream, local flag wait
```

**Stop if** one of the last four lines is missing, or if it says `host exchange` (then reading still goes through system RAM). Compare `config/full.json` with the original.

At every start, the engine tests its direct writes before it uses them: 16 KiB in each direction, with two patterns. It opens only its transfer buffers on the other card, not the whole memory.

Then ask the test question from part 1 and check the kernel log. To test the pictures too, run this in the container:

```
python3 "$REPO/tools/measure.py" --parts v --out "$WORK/pictures.json"
```

The file then holds five answers, one per picture and one about all four. Read them and compare them with the pictures in `data/images`. (`VISION-OK` only confirms that the reader built successfully.)

Expected speed for text at 150 W: about 114 t/s for short and 122 t/s for long answers, and about 920 t/s for reading a prompt of 26,000 tokens.

| Message | What to do |
|---|---|
| `astra: no push access between devices` | back to check 1 |
| `astra: less than 500 MiB free after warmup` | something else uses memory on a card. With pictures, ours have about 938 MiB left on the first and 820 MiB on the second. If nothing else uses the card, start without pictures: move `$WORK/build-vision` away. |
| `astra: P2P requires …` or `astra: HC push needs …` | a switch in `config/full.json` was changed. Restore it. |
| `astra: fatal exchange timeout (450 ms), stopping engine` | one card waited too long in an exchange. Check the kernel log before you start again. |
| no message, but nothing moves any more | not every wait has a time limit. Stop the engine, check the kernel log, and restart the machine if a card no longer answers. |

**Back to `safe` at any time:** start with `safe` instead of `full`, again with `export FNX_PEER=0` first. You do not have to undo the kernel or the VBIOS for that. But this kernel still allows direct access for other programs.

What each switch does: [TUNING](TUNING.md).
