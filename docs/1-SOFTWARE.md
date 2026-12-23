# Part 1: cooling, power limit, engine (mode `safe`)

At the end of this page the model answers on your two MI50s. You do not flash anything and you do not change the kernel. In the BIOS you only set the fans to full speed. If this is fast enough for you, stop here: `safe` reaches about 96 % of the speed of the full setup for writing, and 92 to 93 % for reading long prompts.

**What we have tested, and what not**

- Building in an empty Ubuntu 24.04 with only the scripts of this repository: works. The compiled GPU code is byte for byte the same as in the engine we use every day.
- Starting that build on our cards in mode `safe`: works. One start on 23 December, 109.7 t/s for short and 117.8 t/s for long answers. All 28 text answers in our check were the same as from our daily version.
- **`safe` on unmodified cards: never tested.** That start ran on our modified machine, with the new VBIOS and our own kernel, only without direct access between the cards. We expect it to work with the original VBIOS and a stock kernel, because `safe` sends everything through system RAM. **If you try it there, please tell us how it went,** also if it failed: https://github.com/mi50-lab/mi50-lab

Words used here: the *host* is the machine with the cards. `t/s` means tokens per second. *Reading* is processing your prompt, *writing* is generating the answer.

## 1. What you need

| | We have | Notes |
|---|---|---|
| Cards | 2× AMD Instinct MI50 32 GB | This setup fills them: in mode `safe`, 2,106 and 1,757 MiB stay free. We have not tried it with 16 GB cards. |
| Slots | PCIe 3.0 x8 each, directly on the CPU | other layouts not tested |
| System RAM | 64 GB, of which the engine's container may use 44 GiB | a large lookup table of the model stays in RAM |
| Disk | at least **150 GB** free | 84.5 GB for the model files and about 20 GB for the build (with ROCm, the draft layer and the picture reader), together about 105 GB. Ubuntu and temporary files come on top. |
| Power supply | 1200 W, two 8-pin GPU plugs **per card** | with only one plug connected, our card beeped and did not start |
| System | Proxmox, engine in a container with Ubuntu 24.04 | we have not tried it without a container |

**Check the power cables before you plug them in:**

- Use **GPU cables** (marked PCIe or VGA, plugs with 6+2 pins).
- Use **two separate cables per card**, each straight from the power supply. One cable with two plugs is only fine if the maker of your power supply allows it for a 300 W card. (On our machine, each card hangs on one such cable.)
- **Never use a CPU cable** (marked CPU or EPS). It also has 8 pins, but it is wired differently and can destroy the card.
- Use only cables that belong to your power supply. Cables of another model can look the same and be wired differently.

**Stop if** you are not sure which cable you have.

**If the machine does not see the cards:** with the original VBIOS, the BIOS setting *Above 4G Decoding* (on our ASUS board in the menu *Boot*) was **on**. Look there first.

## 2. Cooling, before the first power-on

**Why:** the MI50 has no fan. Without airflow ours climbed from 51 to 77 °C in 13 minutes, doing nothing, and was still climbing.

- **Air:** you need a strong fan that blows through the cards lengthwise, from one end to the other. We use two 120 mm fans (Arctic P12 Pro PST), one behind the other in the same air stream, on a 3D-printed duct. The covers stay on the cards. Our cards are 60.96 mm apart, centre to centre: three slot spaces, so one slot stays empty between them. PETG or ASA will do, PLA gets soft.
- **Our duct:** designed by [Oki92](https://github.com/Oki92) a.k.a. BullnToast. One 120 mm fan plate feeds both cards through a divided funnel. Flange shape, hole pattern and duct outline come from apalazzi's [Thingiverse design 7169745](https://www.thingiverse.com/thing:7169745), which is a remix of priornextgen's [design 6636428](https://www.thingiverse.com/thing:6636428). Because of the licences of these two designs, our duct is not in this repository.
- **To print one yourself,** start from those two designs. Both are for the MI50. 7169745 is a shroud for one card and one 120 mm fan. A 120 mm fan is wider than the 60.96 mm between our cards, so check the space first if you need two. We have not tried these shrouds as they are.
- **Fan connector:** our two fans hang on one connector of the board. Together they need 0.66 A according to the maker, and possibly more for a moment when they start. Look up in your board's manual how much one fan connector may deliver.
- **Fan speed:** set the fan connector to full speed in the BIOS. Then the cards stay cool even if no software runs.

**Check:** **every** fan turns at full speed, and you can feel air coming out at the other end of **both** cards. The board may show the speed of only one of two fans on the same connector, so look at both.

## 3. Prepare the host and find your cards

Steps 3 to 6 happen on the host. We write `sudo` in front of commands that need root. In Proxmox you are usually root already. Then leave it out.

Install a few tools and get this repository:

```
sudo apt update
sudo apt install pciutils git ca-certificates python3 procps util-linux initramfs-tools
git clone https://github.com/mi50-lab/mi50-lab mi50-lab
cd mi50-lab
```

Now look for the cards. You need their PCI addresses in almost every later step:

```
lspci -Dnnk -d 1002:66a1
ls -l /dev/kfd /dev/dri/renderD*
```

Expected:

- two cards. On our machine they begin with `0000:03:00.0` and `0000:06:00.0`. **Everywhere below, replace these two with yours.**
- under **each** card the line `Kernel driver in use: amdgpu`. We use the driver that comes with the kernel.
- `/dev/kfd` exists, and there is one `renderD…` for each card (more if the machine has other graphics chips)

**Stop if** something is missing. Look at `sudo dmesg | grep -i amdgpu` first.

## 4. Keep the cards awake

**Why:** Linux puts idle cards to sleep. After 83 such sleep cycles, our cards gave only some of their sensor values. Since we switched the sleep off, this has not come back.

First see if you already have settings for this driver:

```
grep -r amdgpu /etc/modprobe.d/
```

Then create the file `/etc/modprobe.d/amdgpu-runpm.conf` with this line. If there already is a line `options amdgpu …`, add `runpm=0` at its end instead.

```
options amdgpu runpm=0
```

The driver may be loaded from the start-up image (initramfs), so update these images. `-k all` does it for all installed kernels, not only the newest:

```
sudo update-initramfs -u -k all
```

Reboot, then check:

```
cat /sys/module/amdgpu/parameters/runpm
```

Expected: `0`.

To undo this, remove the line, run the `update-initramfs` command again and reboot.

## 5. Power limit: 150 W

**Why:** our cards start with 225 W. We measured everything at 150 W and recommend it. For the first test of your cooling, begin with 125 W, as we did. Step 13 raises it.

First write down your two addresses for the scripts, with one space between them. Then they never change another card:

```
sudo tee /etc/default/mi50-powercap <<'EOF'
CAP_W=125
CARDS=2
EXPECTED_BDFS="0000:03:00.0 0000:06:00.0"
EOF
sudo tee /etc/default/mi50-guard <<'EOF'
CARDS=2
EXPECTED_BDFS="0000:03:00.0 0000:06:00.0"
EOF
```

With only one card, write `CARDS=1` and one address in both files. The second file is for step 6.

Then, in the folder `mi50-lab`:

```
sudo install -m 755 host/mi50-powercap.sh /usr/local/sbin/
sudo install -m 644 host/mi50-powercap.service host/mi50-powercap.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now mi50-powercap.service mi50-powercap.timer
sudo /usr/local/sbin/mi50-powercap.sh
```

The service sets the limit at boot. The timer sets it again every five minutes, because one of our cards once went back to 225 W after a restart.

Expected from the last command, one line per card and no error:

```
0000:03:00.0: cap 125 W (max … W)
0000:06:00.0: cap 125 W (max … W)
```

**Stop if** it reports an error. If number or addresses of the cards do not fit, it changes nothing. If only one card refuses the value, the other one may already have it.

**After every restart, check the limit before you put load on the cards.** `--status` only reads it and sets nothing. It waits until no other script is using the cards, and wakes a sleeping card for a moment, as setting does:

```
sudo /usr/local/sbin/mi50-powercap.sh --status
```

Expected: both addresses with `cap 125 W`, then `all cards at 125 W`. After step 13, all three lines say 150 W. If not, leave the cards without load and look at `systemctl status mi50-powercap.service mi50-powercap.timer`.

> The files in `host/` are cleaned-up versions of what we use. We ran them once on our own machine, on 18 December 2026: the power limit (150 W set, 400 W and a typing error refused), the emergency shutdown with `DRY_RUN=1`, the sensor service for half a minute instead of ours, and the fan control with `--dry-run`. Before that, we tested them against a copy of the Linux sensor files. Our machine runs the emergency shutdown in a version that also sends a message to the phone. Watch your first runs anyway.

## 6. Emergency shutdown

**Why:** a fan can fail while you are away. This script looks every 5 seconds and **switches the whole machine off**, with everything that runs on it, in two cases:

- a sensor reaches 85 °C
- for 5 minutes, no check is complete. Each of the two cards has to give all three temperatures. After a firmware crash they no longer do. It also counts if both cards disappear while the machine is running. Time counts here, not the number of checks: a check that hangs on a crashed card can take 45 seconds instead of 5, and it counts from its start.

The first check runs one minute after boot. The time comes from the clock since boot, so setting the system clock changes nothing. If the guard itself did not run for more than 2 minutes, for example because you stopped its timer, it starts counting again. If no card had a driver since the machine was started, for example in a rescue system, the script does nothing.

First see what it would do. Use `DRY_RUN=1` only like this, in the command. **Never put `DRY_RUN` into `/etc/default/mi50-guard`:** it would switch the real protection off.

```
sudo install -m 755 host/mi50-guard.sh /usr/local/sbin/
sudo env DRY_RUN=1 /usr/local/sbin/mi50-guard.sh
```

Expected: one line with `cards=2 readings=6`, the highest temperature, `limit=85`, all six values and, at the end, `from the cards`.

**Go on only if** both addresses appear with all six temperatures below 80 °C and `limit=85`. **Stop if** there is a warning, a missing value, `incomplete check`, `Invalid guard setting`, `nothing to check` or `would power off`. Write all settings as whole numbers without units. Otherwise switch it on:

```
sudo install -m 644 host/mi50-guard.service host/mi50-guard.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now mi50-guard.timer
```

**This does not replace watching the first runs.** With makeshift fans, one of our cards went from 71 to 84 °C in about 25 seconds at only 100 W. That is why the check runs every 5 seconds and not once a minute, as in our first version. Five seconds is enough to notice such a rise, not to stop it in every case.

Quieter fans come later, see [Optional, after the first run](#optional-after-the-first-run). Until then, leave them at full speed.

## 7. Give the engine access to the cards

We run the engine in a Proxmox container, on Proxmox VE 9.2. **No Proxmox?** Skip to *Without a container* at the end of this step. The numbers below are those of our container. We made ours earlier, so the names in the dialog come from the Proxmox documentation.

**7a. Create the container.** In the Proxmox web page:

1. Click your storage, then *CT Templates*, then *Templates*. Download the standard template of Ubuntu 24.04.
2. Click *Create CT*. Leave *Unprivileged container* and *Nesting* switched on.
3. Choose the template, a disk of at least 150 GB, 8 cores, 45056 MiB of memory and 0 swap.
4. Choose a network with internet access. Do not let the container start automatically yet.

**7b. Create a user in it.** Start the container, open its console and log in as root:

```
apt update
apt install sudo
getent group render || groupadd --system render
adduser mi50
usermod -aG render,sudo mi50
getent group render
```

The last line shows something like `render:x:993:mi50`. **Write down the number.** Ours is `993`. Step 7c needs this number from inside the container. On the host, `render` can have another one. Then shut the container down.

**7c. Pass the cards on.** On the host, find out which render device belongs to which card:

```
ls /sys/bus/pci/devices/0000:03:00.0/drm/
ls /sys/bus/pci/devices/0000:06:00.0/drm/
```

Expected: each list contains one `renderD…`. Ours are `renderD129` and `renderD130`.

Open the container's configuration file on the host, `/etc/pve/lxc/<container number>.conf`, and add the first three lines, with **your** numbers. The other three should already be there:

```
dev0: /dev/kfd,gid=993
dev1: /dev/dri/renderD129,gid=993
dev2: /dev/dri/renderD130,gid=993
features: nesting=1
memory: 45056
unprivileged: 1
```

Pass on the two MI50s and no other AMD card: the engine expects exactly two.

**7d. Check.** Start the container, log in as `mi50`, and use your device names:

```
for d in /dev/kfd /dev/dri/renderD129 /dev/dri/renderD130; do
  test -r $d && test -w $d && echo "$d ok"
done
```

Expected: three lines with `ok`. **Stop if** one is missing. Compare the group number in `ls -l /dev/kfd /dev/dri/` with the output of `id`.

The `renderD` numbers can change when you add or remove hardware. Then repeat 7c.

**Without a container** (not tested by us): your user must be in the group that owns these devices, usually `render`. Log out and in again after you have added it.

## 8. Build the engine

**Steps 8 to 13 happen in the container, as user `mi50`,** except where a command says *on the host*. Our test build used Ubuntu 24.04. Building does not touch the cards.

**Install the packages.** This is the list from our test build, plus `curl` for step 13:

```
sudo apt update
sudo apt install git cmake ninja-build build-essential pkg-config python3 python3-venv \
  wget curl ca-certificates libnuma1 libdrm2 libelf1 patch
```

ROCm is missing on purpose: the build script downloads its own copy.

Get this repository here as well. Then set three paths. All later commands use them, so set them again in every new terminal:

```
git clone https://github.com/mi50-lab/mi50-lab "$HOME/mi50-lab"
export REPO=$HOME/mi50-lab      # this repository
export WORK=$HOME/mi50-work     # build folder, about 20 GB. Use it for nothing else.
export MODELS=$HOME/mi50-models # model files, 84.5 GB
mkdir -p "$WORK" "$MODELS"
df -h "$WORK" "$MODELS"
```

Build:

```
bash "$REPO/scripts/build.sh" "$WORK"
```

The script downloads a ROCm build from AMD that still supports the MI50, checks its checksum, fetches Strata 0.2.32, applies our patch and compiles. With 6 CPU cores this took us 11 minutes, including the download. By default it uses 4 cores. For more, put `JOBS=8` in front of `bash`.

Expected at the end: `BUILD-OK`. Without this line, `start.sh` will refuse to start. It also refuses after you have moved the folder `mi50-lab`: then run `build.sh` again (and `build-vision.sh` from part 3, if you use it). The script stops if our patch does not fit, because an engine without it can run the start-up test that hangs the cards.

**If it stops in the middle,** run it again. It continues an interrupted download. If it stops at the same place again:

- at the checksum: delete `$WORK/therock-dist-linux-gfx906-10.2.0a20261022.tar.gz`
- while unpacking ROCm: delete the folder `$WORK/rocm`
- with `strata/ is not Strata 0.2.32 with our patch`: move `$WORK/strata` and `$WORK/build` to another place. This also happens after an update of this repository with a new patch.

## 9. Download the model

Three files, all into `$MODELS`. The third one is only for pictures, see [part 3](3-KERNEL-P2P.md#picture-support-optional). Mode `safe` does not need it. **Do not rename them**, the configuration looks for these names.

| File | Bytes | From |
|---|---:|---|
| `Swift-Qwen3.8-Flash-Next-GSQ-RCO-abliterated-IQ3_S-00001-of-00002.gguf` | 44,849,330,016 | [SC117](https://huggingface.co/SC117/Swift-1.5-Qwen3.8-Flash-Next-GSQ-RCO-abliterated-GGUF) |
| `Swift-Qwen3.8-Flash-Next-GSQ-RCO-abliterated-IQ3_S-00002-of-00002.gguf` | 38,699,929,024 | [SC117](https://huggingface.co/SC117/Swift-1.5-Qwen3.8-Flash-Next-GSQ-RCO-abliterated-GGUF) |
| `mmproj-Swift-Qwen3.8-Flash-Next-BF16.gguf` (only for pictures) | 907,543,520 | [**UkisAI**](https://huggingface.co/ukisai/Swift-1.5-Qwen3.8-Flash-Next-GSQ-RCO-GGUF) |

You do not need an account. These commands load exactly our versions, even if the pages change later. `-c` continues after an interruption:

```
cd "$MODELS"
SC117=https://huggingface.co/SC117/Swift-1.5-Qwen3.8-Flash-Next-GSQ-RCO-abliterated-GGUF/resolve/753cf5dc1fcadf97934d870a6b6bec63619c5f99
UKISAI=https://huggingface.co/ukisai/Swift-1.5-Qwen3.8-Flash-Next-GSQ-RCO-GGUF/resolve/8bfdd064e2e6ef207e4dea58a56a57a9f9f7e2ff
wget -c "$SC117/Swift-Qwen3.8-Flash-Next-GSQ-RCO-abliterated-IQ3_S-00001-of-00002.gguf"
wget -c "$SC117/Swift-Qwen3.8-Flash-Next-GSQ-RCO-abliterated-IQ3_S-00002-of-00002.gguf"
wget -c "$UKISAI/mmproj-Swift-Qwen3.8-Flash-Next-BF16.gguf"      # only for pictures, see part 3
```

- **Know what you download.** The model is an *abliterated* version: its weights were edited so that it refuses less. Both pages give the licence as "other". Read it, it is not MIT.
- **Take the picture file from UkisAI.** SC117 has one with a similar name that is 576 bytes smaller. It is not the one we use.

Check the files. This reads 84 GB, so it takes a while:

```
cd "$MODELS"
grep -F -- '-of-00002.gguf' "$REPO/models.sha256" | sha256sum -c -    # the two model files
sha256sum -c "$REPO/models.sha256"                                   # instead, if you have all three
```

Expected: **two** lines with `OK` from the first command, or **three** from the second. **Do not go on** with a file that says `FAILED`. Delete it and download it again, this time without `-c`.

## 10. Prepare the draft model

**Why:** the engine guesses two tokens ahead with a small extra layer and then checks them. This makes writing faster. The model files do not contain this layer, so a script fetches it from the original model (about 5.2 GB) and converts it.

```
bash "$REPO/scripts/prepare-drafter.sh" "$WORK"
```

Expected at the end: five lines with `OK` and then `DRAFTER-OK`. The script compares the results with our checksums by itself. If it stops in the middle, run it again.

The layer guesses only words from a list for German and English. For other languages, see [Your own word list](#your-own-word-list).

## 11. Export the tokenizer

**Why:** the server needs the model's word table as separate files. Do this after step 10, because it uses the Python environment created there.

```
bash "$REPO/scripts/export-tokenizer.sh" "$WORK" "$MODELS"
```

Expected: a list of files, among them `tokenizer.json`, and then `TOKENIZER-OK`.

## 12. First start

> **Always set `FNX_PEER=0` before you start a split engine.** A common start-up test lets one card **read** from the other. On our machine this hangs the card, and we had to switch the machine off with the power button. We removed this test from our build, and `start.sh` sets the switch too. Set it anyway: the next engine you try may still contain the test.

Close everything else that uses the cards. Check the power limit (step 5).

**First open a second terminal on the host and watch the temperatures,** from before the start until at least ten minutes after it:

```
sudo watch -n 2 env DRY_RUN=1 /usr/local/sbin/mi50-guard.sh
```

This only shows the values. The real emergency shutdown keeps running: both wait for each other through a lock, so they never read the cards at the same moment. (If you have set up the [sensor service](#one-sensor-service-and-quieter-fans), use its line instead.)

Then start the server in the container:

```
export FNX_PEER=0
HOST=127.0.0.1 PORT=8080 bash "$REPO/scripts/start.sh" "$WORK" "$MODELS" safe
```

It keeps running in this terminal. With `127.0.0.1`, only programs **in the same container** can reach it. For others, set another `HOST` and ask for a key: put `STRATA_API_KEY=<your key>` in front of `bash`. The connection is not encrypted, so do not open it to a network you do not trust.

**Stop the server with Ctrl+C if** a card reaches 80 °C, readings go missing or a fan stops. With the 125 W of step 5, ours levelled off at 68 °C in our first load test. At 150 W, which comes in step 13, they stayed at 71 °C or below.

**Loading took us 47 seconds,** until the word `loaded` appeared. Your first start can take longer.

The engine writes its log to `$WORK/engine.log`. It tests its own GPU code at start. Look for these lines:

| Line contains | Meaning |
|---|---|
| `fnx: MI50 host-only build, no peer or RCCL init` | no switch for direct exchange between the cards is on, as it should be in `safe` |
| `PF_LOCAL=1 (host exchange)` | the cards exchange data through system RAM, as they should in `safe` |
| `Astra PF bit comparison` | the new kernels are being compared with the originals |
| `HC paired 1024+1024 vs full 2048: … match` | the calculation split between the cards gives the same result |

The dangerous start-up test, in which one card reads from the other, cannot run in either mode. Our patch switches it off, and the engine refuses to start (`MI50 build requires FNX_PEER=0 and FNX_PEER_PROBE_FAIL=1`) if one of these two settings is missing. `start.sh` sets both.

After a failed comparison the engine stops or switches that part off. So read the log if it is slower than expected.

**Stop if** `safe` writes a line with `P2P_…=1`, `push exchange` or `push self-test`. They belong to mode `full` only.

## 13. First question

Open another terminal **in the container**. First check the server alone. This does not need the model:

```
curl -sS http://127.0.0.1:8080/tokenize -H 'Content-Type: application/json' -d '{"content": "Hello"}'
```

Expected: `{"tokens": […]}` with at least one number. If you have set a key, every request also needs `-H 'x-api-key: <your key>'`.

Then a question to the model. The first answer can take much longer, because the server may still have to load the model:

```
curl -sS http://127.0.0.1:8080/v1/messages -H 'Content-Type: application/json' -d '{
  "model": "swift-1.5-iq3_s",
  "max_tokens": 1024,
  "temperature": 0,
  "messages": [{"role": "user", "content": "What is 17 times 23? Answer with the number only."}]
}'
```

Expected: JSON with first a block of type `thinking`, then a text with the answer `391`. Once the model was loaded, this took us less than a second.

Finally check **on the host** that the driver reported no errors since the last start of the machine:

```
sudo journalctl -k -b | grep -iE 'GPU reset|ring .* timeout|uncorrectable|Failed to send message'
```

Expected: nothing. **Stop if** a line appears.

**Before you raise the power limit, put real load on the cards at 125 W.** In the container, send the bicycle question from step 14 again and again, for at least five minutes. Leave out the part from `| grep` on, so that you see the text, and check that each request really brings a long answer. Watch all six temperatures on the host until they stop rising. **Stop the server if** one of them reaches 80 °C, if a reading is missing, if the display stops updating, or if a fan stops or blows weakly. Then check the kernel log once more, as above.

**Raise the limit to 150 W only if all of that was fine.** Stop the server. On the host:

```
sudo sed -i 's/^CAP_W=.*/CAP_W=150/' /etc/default/mi50-powercap
sudo /usr/local/sbin/mi50-powercap.sh
```

Expected: `0000:03:00.0: cap 150 W (max … W)`, and the same for `0000:06:00.0`.

Keep the temperature display on the host open. Back **in the container**, start the server again as in step 12, and ask the longer question from step 14 a few times in a second container terminal.

## 14. What speed to expect

All values at 150 W per card, in t/s:

| | `safe`, built with these scripts | `full`, built with these scripts | `full`, our daily version |
|---|---:|---:|---:|
| Writing, short answers | 109.7 | 113.9 | 114.0 |
| Writing, long answers | 117.8 | 122.3 | 122.2 |
| Reading 7,570 tokens | 793.5 | 853.8 | 853.1 |
| Reading 26,406 tokens | 846.9 | 922.0 | 919.7 |
| Number of starts | 1 | 1 | 3, for 26,406 tokens 4 |

`full` writes about 4 % faster than `safe` and reads long prompts 8 to 9 % faster.

**Measure your own speed.** This request asks for a longer answer and shows only the two speeds:

```
curl -sS http://127.0.0.1:8080/v1/chat/completions -H 'Content-Type: application/json' -d '{
  "model": "swift-1.5-iq3_s",
  "max_tokens": 512,
  "temperature": 0,
  "messages": [{"role": "user", "content": "Explain in detail how a bicycle stays upright."}]
}' | grep -oE '"(prompt|predicted)_per_second": *[0-9.]+'
```

`predicted_per_second` is writing, `prompt_per_second` is reading. If nothing appears, leave out the part from `| grep` on. Then you see the error message. **Writing only counts from about 256 tokens on.** To measure reading, send a text of several thousand tokens.

Your numbers will differ with your text. [MEASUREMENTS](MEASUREMENTS.md) says what we measured and how.

## 15. If something goes wrong

| What you see | What to do |
|---|---|
| `is not a finished build of this repository` | run `build.sh` until it says `BUILD-OK` (step 8) |
| `Unverified picture reader` | only in mode `full`: the picture reader is half-built, see [part 3](3-KERNEL-P2P.md#picture-support-optional) |
| `missing, empty or not readable:` and a list | a step was skipped, or a file has another name. The list says which. |
| `MI50 build requires FNX_PEER=0 and FNX_PEER_PROBE_FAIL=1` | the engine was started without our configuration. Use `start.sh`. |
| the engine finds no card, only one, or says `expected exactly two HSA GPUs` | repeat the checks in step 7. Both MI50s must be visible, and no other AMD card. |
| out of memory at start | something else uses the cards |
| `astra: fatal exchange timeout (450 ms), stopping engine` | one card waited too long for the other. Check the kernel log as in step 13 before you start again. If it comes back, stop and look for the cause. |
| the whole machine switches itself off | probably the emergency shutdown from step 6. After the restart, look at `journalctl -b -1 -t mi50-guard`. This only works if your system keeps its journal over a restart (folder `/var/log/journal`), as ours does. |
| a sensor cannot be read, or a card no longer answers | stop the load and reboot the machine. Then check step 4. |
| one card is much slower or hotter | check its power limit (step 5) and its airflow. |
| `venv` or `pip` fails in step 10 | install Python's `venv` package, delete `$WORK/venv` and run the script again. |

## Optional, after the first run

You do not need any of this to use the model.

### One sensor service and quieter fans

Full fan speed is loud, but safe. So do this only when everything else works. All commands run on the host, in the folder `mi50-lab`.

**The sensor service.** [`host/mi50-sensors.py`](../host/mi50-sensors.py) reads all sensors every 5 seconds and writes them to a file. Use it if more than one program wants to know the temperatures: with several readers at once, our cards reported errors.

```
sudo install -m 755 host/mi50-sensors.py /usr/local/sbin/
sudo install -m 644 host/mi50-sensors.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now mi50-sensors.service
sleep 10
sudo env DRY_RUN=1 /usr/local/sbin/mi50-guard.sh
```

Expected: `cards=2 readings=6` and, at the end, `from /run/mi50-sensors/current.json`. While this service runs, the emergency shutdown uses only its file. If the values in it are older than 20 seconds, the check counts as incomplete. If you stop the service, the script asks the cards itself again.

**Stop if** the line does not end like this, or if anything else from step 6 fails (all six temperatures below 80 °C, no warning). Look at `journalctl -u mi50-sensors.service -b`.

To watch the temperatures with this service, use the line below. `"time"` in the file must keep up with the clock above it. If it stands still, the temperatures are old:

```
watch -n 2 'date -Is; cat /run/mi50-sensors/current.json'
```

**The fans.** [`host/mi50-fans.py`](../host/mi50-fans.py) sets the fan speed by temperature. It needs the sensor service. **It is an example for our board only** (fan chip NCT6793D). Which number drives which fan is different on every board, and a wrong number can slow down the fan of your CPU. Its header says how to prepare it.

Each fan also needs a `min_rpm`. If it turns slower than that, it counts as faulty, and all fans in the list go to full speed. Ours are 900, 700 and 700: in a week of use, our fans never turned slower than 1231, 958 and 988. The script sees only **one** of two fans on the same cable, so keep looking at both.

Then try it without changing anything:

```
sudo python3 host/mi50-fans.py --dry-run
```

Stop it with Ctrl+C. Only if your list `CHANNELS` is right, set `CHANNELS_CHECKED = True` in the file and install it:

```
sudo install -m 755 host/mi50-fans.py /usr/local/sbin/
sudo install -m 644 host/mi50-fans.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now mi50-fans.service
```

When the service stops or finds an error, it sets these fans to full speed. Listen for it once: `sudo systemctl stop mi50-fans.service`.

### Your own word list

The drafter from step 10 may only guess tokens from a list. Ours, `data/draft_vocab_de_en.bin`, suits **German and English**. It contains only token numbers: 43,303 of them, one fewer than the list we measured with. A list that does not fit your language costs speed.

For another language, collect answers of the model in that language as plain text files and put them into `$WORK`. Then, in the container, with the three paths from step 8 set:

```
cd "$WORK"
venv/bin/python strata/terminal/tools/draft_vocab.py \
  --gguf "$MODELS/Swift-Qwen3.8-Flash-Next-GSQ-RCO-abliterated-IQ3_S-00001-of-00002.gguf" \
  --base strata/terminal/data/draft_vocab_en.bin \
  --corpus my-text-1.txt my-text-2.txt --coverage 0.99 --out my-vocab.bin
```

This takes Strata's English list (40,525 entries) and adds the tokens that cover 99 % of your texts. For ours we used 784 German answers of the model. Then enter `@WORK@/my-vocab.bin` after `--draft-vocab` in `config/safe.json` or `config/full.json`. `start.sh` replaces `@WORK@` with your folder.

---

Want the rest of the speed, about 4 % for writing and 8 to 9 % for reading? [Part 2](2-FULL-BAR.md) and [part 3](3-KERNEL-P2P.md) describe it. They can cost you a card. Read the warning first.
