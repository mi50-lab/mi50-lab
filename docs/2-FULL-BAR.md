# Part 2: all 32 GB visible over PCIe (VBIOS, BIOS, boot options)

> ## ⚠️ Read this before you do anything
>
> - **A failed or unsuitable flash can make a card unusable for good.**
> - **If a card no longer responds after a flash, we have no tested way to save it.** The only way left would be an external programmer clipped to the flash chip. We have never done that.
> - A wrong boot option can make your disks disappear until the next reboot.
> - The gain is small: together with [part 3](3-KERNEL-P2P.md), about **4 % more speed for writing and 8 to 9 % for reading** long prompts. This part alone does not turn anything on in our engine.
> - Have your way back ready **before** you flash: the original ROM of **each** card, on another machine, with its checksum.
>
> You do this at your own risk. If you are not sure, stay with mode `safe` from [part 1](1-SOFTWARE.md).

## What this is about

Over PCIe, our MI50s show only 16 of their 32 GB. Programs on the same card can use all 32 GB even so. But the driver allows one card to write into the other card's memory only if **all** of it is visible.

Our way there has three pieces, and their order matters:

1. **Other card firmware (VBIOS).** Version -111 shows 32 GB instead of 16. It has no display output.
2. **Above 4G Decoding off in the BIOS.** Our board hangs before the boot menu when this setting is **on** and a card has version -111.
3. **Two boot options.** With that setting off, the BIOS gives the cards no addresses, so Linux has to do it: `pci=nocrs,realloc iommu=pt`.

**The safe order is: first test 2 and 3 with the old firmware, then flash one card, check it, then flash the second.** If the test with the old firmware fails, you have lost nothing.

**Our board:** ASUS PRIME Z270-A, BIOS 1302, i7-7700, 64 GB RAM, classic BIOS boot (CSM on) with GRUB, Proxmox with kernel 7.0.14-31. Other boards may behave differently. Some may work with -111 and Above 4G Decoding on. We cannot tell you which.

Run all commands as root **on the host**, not in the container. Only the engine itself runs in the container, as in part 1. Our cards are at `0000:03:00.0` and `0000:06:00.0`. Replace these with your addresses.

## First check: is this for you?

**Why now:** part 3 needs a machine like ours, or probably one with an AMD Zen CPU (not tested, see [part 3](3-KERNEL-P2P.md#why-the-kernel-needs-a-change)). Without part 3, the flash brings you almost nothing.

```
lspci -Dnn -s 0000:00:00.0
for b in 0000:03:00.0 0000:06:00.0; do
  readlink -f /sys/bus/pci/devices/$b
  cat /sys/bus/pci/devices/$b/subsystem_vendor /sys/bus/pci/devices/$b/subsystem_device
done
```

Expected:

- `8086:591f` in the first line
- two paths that both begin with `/sys/devices/pci0000:00/`
- for each card `0x1002` and `0x0834`, as on both of ours

**Stop if** something is different. We have tested only this chipset, and part 3 changes the kernel for exactly this one. Some platforms allow the direct exchange without a kernel change, for example AMD Zen CPUs (see part 3), but we have not tried any, so we cannot tell you what the flash brings there. Stay with `safe`. With other card values, you have a card that we do not know.

## Step 1. Get ready

- Mode `safe` from part 1 runs without errors.
- You have a keyboard and a screen at the machine, and the screen is **not** connected to an MI50. Try it: open the BIOS setup once and the boot menu once.
- You have a second computer for this page and the backups, and a backup of the host's own data.
- The machine will not lose power. Do not flash during a storm or on a loose plug.
- All fans run at full speed, set in the BIOS.
- You have taken photos of your BIOS settings, and marked which card sits in which slot.

**Write down how everything looks now.** You will compare with it later:

```
mkdir -p /root/vbios && cd /root/vbios
{ cat /proc/cmdline; lsblk; lspci -Dtv; lspci -Dnnvv; } > before.txt
```

Copy the file to the second computer.

**First stop the engine and every container that can see the cards.** Check that all fans run at full speed.

**Then switch off everything that starts by itself and uses the cards:**

```
systemctl disable --now mi50-guard.timer mi50-powercap.timer mi50-powercap.service
systemctl disable --now mi50-fans.service mi50-sensors.service      # only if you use them
```

Also switch off the automatic start of the engine's container. Step 8 switches all of this on again. If you stop before flashing, or after you have finished the way back, do it yourself, but only when both cards work after a normal start. **If you have to stop in step 6d, with the first or the second card, leave everything switched off and the fans at full speed.**

**The idle check.** Nothing may read from or write to the cards while you save or flash a ROM, and nothing may switch the machine off. Do this now, and again whenever a step says "idle check":

1. Stop the engine, all containers that can see the cards, and other monitoring.
2. Close the temperature display on the host (`watch … mi50-guard.sh`) with Ctrl+C. It reads from the cards too.
3. Then:

```
systemctl stop mi50-guard.timer mi50-powercap.timer
systemctl stop mi50-guard.service mi50-powercap.service
systemctl list-units --all 'mi50*'
pgrep -af 'mi50-|watch'
find /proc/[0-9]*/fd \( -lname /dev/kfd -o -lname '/dev/dri/*' \) -printf '%p -> %l\n' 2>/dev/null
cat /proc/sys/kernel/panic
```

Expected: nothing is `active` or `activating`. `pgrep` shows none of our scripts and no `watch` (the kernel's own `watchdogd` is fine). `find` shows nothing, except perhaps the device of *another* graphics chip. In its output, the number after `/proc/` is the process, and `ps -p <number>` shows the name. The very last line, from `cat`, is `0`. **Stop if** a program still uses the cards.

If the last line is not `0`, the machine would restart by itself after a kernel crash, even during a flash. Type `sysctl -w kernel.panic=0` and check again. This lasts until the next restart, so check it at every idle check. If something else on your machine restarts it when it hangs, for example Proxmox HA or a hardware watchdog, switch that off too, until step 8. **Do not flash while anything can restart the machine by itself.**

**The test run.** Several steps below say "do the test run". It always means all of this:

1. On the host: `/usr/local/sbin/mi50-powercap.sh`. It must show both cards without an error. After one restart, one of our cards was back at 225 W, so never leave this out. The timer that normally repeats the limit stays off until step 8. Then type `systemctl start mi50-guard.timer`, and check that `systemctl is-active mi50-guard.timer` says `active`. Open the temperature display with `mi50-guard.sh` from part 1, step 12, because the sensor service is off until step 8. Go on only if all six temperatures are there and below 80 °C.
2. Start the container. In it, type `export FNX_PEER=0`, start mode `safe` and ask the test question as in part 1. Check the kernel log as well.
3. Stop the engine and the container, and do the idle check.

## Step 2. Get the flash tool

We used **amdvbflash 4.71 for Linux** from <https://github.com/stylesuxx/amdvbflash>. It is a ready-made program, not from an official AMD page. We compared it with a copy from a second source: the same file.

```
cd /root/vbios
git clone https://github.com/stylesuxx/amdvbflash.git flash-source
git -C flash-source checkout --detach dec0b4e4
cp flash-source/amdvbflash .
sha256sum amdvbflash
```

Expected: `2964c78b5b1cd2f24193184d0feec4927ffaf6db52d3d698929eff9e01b495e4`. **Stop if** it is different. Then look at your cards:

```
chmod +x amdvbflash
./amdvbflash -i
./amdvbflash -ai 0 | grep -i version
./amdvbflash -ai 1 | grep -i version
```

Expected from `-i`:

```
adapter seg  bn dn dID       asic           flash      romsize test    bios p/n
======= ==== == == ==== =============== ============== ======= ==== ================
   0    0000 03 00 66A1 Vega20          GD25Q80C        100000 pass 113-D1631711-100
   1    0000 06 00 66A1 Vega20          GD25Q80C        100000 pass 113-D1631711-100
```

and the version `016.004.000.064.016969` for both.

`adapter` is the number the tool uses, `bn` is the PCI bus. **Write down which number belongs to which bus and slot.** The number can change after a restart, so look again before every command that uses it. Our examples use `0` for bus 03 and `1` for bus 06.

**Stop if** a card is missing or **any** of these values is different from ours: chip, size, `pass`, `bios p/n` or version. We have only done this with exactly such cards.

## Step 3. Save the original ROM of each card

**Why:** this file is your only way back. Read it twice, so that you notice a reading error.

First make a small helper. `save_rom <adapter number> <new file>` reads a ROM, checks its size and shows its checksum. It never overwrites a file, so an old one cannot pass as a new one. **If it shows no checksum, it has failed.**

```
cat > /root/vbios/save_rom.sh <<'EOF'
save_rom() (
    set -eu
    idx=${1:?adapter index}
    dst=${2:?new output file}
    [[ ! -e $dst && ! -L $dst ]] || exit 1
    /root/vbios/amdvbflash -s "$idx" "$dst" || exit 1
    [[ -f $dst && $(stat -c %s -- "$dst") == 1048576 ]] || exit 1
    sha256sum -- "$dst"
)
EOF
```

Do the idle check. Then type `bash`. If a step fails, `exit 1` ends only this inner shell, and you are back in the old one:

```
source /root/vbios/save_rom.sh
mkdir /root/vbios/backup && cd /root/vbios/backup || exit 1
save_rom 0 orig-03-a.rom || exit 1
save_rom 0 orig-03-b.rom || exit 1
save_rom 1 orig-06-a.rom || exit 1
save_rom 1 orig-06-b.rom || exit 1
```

If `mkdir` says that the folder exists, rename the old folder first. Then compare:

```
cmp orig-03-a.rom orig-03-b.rom && echo card 03 ok
cmp orig-06-a.rom orig-06-b.rom && echo card 06 ok
sha256sum orig-*.rom | tee SHA256SUMS
```

Expected: both `ok` lines and four checksums. On our two cards, and on four cards of a friend, all files had the same content:

`ec9cb3e811f41da5754b20bc89708aa455d9e463a3b59adc43ba9325a9439760`

**Stop if** the two copies of a card differ, or if they have another checksum than ours. Then your card has a different ROM, and we do not know what happens when you flash it.

**Now copy the folder to another computer** and type `sha256sum -c SHA256SUMS` there. Never write into this folder again.

## Step 4. Download the new ROM

We do not include it. Get it from TechPowerUp's collection, entry **274474**: <https://www.techpowerup.com/vgabios/274474/274474>. The page has a download button that needs a browser. So download the file on the second computer and copy it to the host under this name:

```
scp <downloaded file> root@<host>:/root/vbios/113-D1631700-111.rom
```

Then, on the host:

```
cd /root/vbios
ls -l 113-D1631700-111.rom
sha256sum 113-D1631700-111.rom
md5sum 113-D1631700-111.rom
```

Expected: 524,288 bytes, and

- sha256 `68d98d779570f4032ed2b988fea0a35baf20ddb7235034569e165507ab7acd93`
- MD5 `06f5ba8a179b0295ecc043435096aceb`, the same as the file in [evilJazz's notes](https://gist.github.com/evilJazz/14a4c82a67f2c52a6bb5f9cea02f5e13)

**Stop if** the size or the checksum differs.

### What else differs between the two ROMs

We compared both files:

- -111 is the **older** version: 16 January 2020, the original -100 is from 7 May 2021.
- Clocks, power limits, temperature limits and memory timings are the same.
- The highest core voltage is 12.5 mV lower in -111 (1,125 instead of 1,137.5 mV), so there is a little less reserve. We have not measured whether this changes speed or power use.
- Neither has an EFI part, and overclocking is locked in both.

## Step 5. Turn off Above 4G Decoding and test the boot options

**This step uses the old firmware. Nothing is flashed yet.**

**5a. Prepare two entries in the boot menu.** This guide only covers GRUB. If your boot menu is another one (for example systemd-boot), stop here: the idea is the same, but we have not done it.

- A **test** entry with the new options. You choose it by hand, so if something goes wrong, the next start is a normal one again.
- A **rescue** entry without them. It stays in the menu for good, also after step 8.

Save the two files first:

```
cp /etc/default/grub /root/vbios/grub.before
cp /etc/grub.d/40_custom /root/vbios/40_custom.before
```

**Find the menu that GRUB really reads.** It is not always `/boot/grub/grub.cfg`. With `proxmox-boot-tool`, GRUB reads its menu and the kernels from a small partition of its own, and the file in `/boot` can be an old one. On our machine it is. This helper shows the right menu and the kernel files next to it. It changes nothing:

```
cat > /root/vbios/show_menu.sh <<'EOF'
#!/bin/bash
set -eu
dir=/boot
if [[ -s /etc/kernel/proxmox-boot-uuids ]]; then
    dir=$(mktemp -d)
    trap 'umount "$dir" 2>/dev/null; rmdir "$dir"' EXIT
    mount -o ro "/dev/disk/by-uuid/$(head -n1 /etc/kernel/proxmox-boot-uuids)" "$dir"
fi
grub-script-check "$dir/grub/grub.cfg" && echo "menu ok"
(cd "$dir" && ls vmlinuz-* initrd.img-*)
cat "$dir/grub/grub.cfg"
EOF
bash /root/vbios/show_menu.sh > /root/vbios/menu.before
less /root/vbios/menu.before
```

Your normal entry is the first `menuentry` in this file.

Then add both new entries at the end of `/etc/grub.d/40_custom`. Leave the lines that are already there. Each new entry is a copy of your normal entry. Only title, `--id` and the `linux` line of the test entry change. If your normal options contain `panic=…`, leave that out of the test entry: the machine must not restart by itself during a flash. This follows our entry, with everything specific to our machine replaced by `<…>`:

```
menuentry "TEST nocrs,realloc iommu=pt" --id nocrs-test {
	<copy these lines from your normal entry>
	linux	/vmlinuz-7.0.14-31-pve <options of your normal entry> pci=nocrs,realloc iommu=pt
	initrd	/initrd.img-7.0.14-31-pve
}
menuentry "RESCUE without nocrs and iommu=pt" --id rescue {
	<copy these lines from your normal entry>
	linux	/vmlinuz-7.0.14-31-pve <options of your normal entry>
	initrd	/initrd.img-7.0.14-31-pve
}
```

`7.0.14-31-pve` is our kernel. Write the names from your normal entry. Both entries name this kernel file directly, so they stop working if an update removes it. Keep its package. Use the file name from the `linux` lines you copied, not `uname -r`, which may already be a newer kernel:

```
dpkg -S /boot/vmlinuz-7.0.14-31-pve
apt-mark manual proxmox-kernel-7.0.14-31-pve-signed
```

The first line shows the name of the package, use it in the second. **Stop if** `dpkg` finds no package. The second line keeps `apt autoremove` from removing this kernel.

With `proxmox-boot-tool` you need one more line. The tool copies only some kernels to the small partition and removes old ones from it. This tells it to keep yours:

```
proxmox-boot-tool kernel add 7.0.14-31-pve
proxmox-boot-tool kernel list
```

Expected: your kernel is listed under "Manually selected kernels". This is the command from the tool's own help. On our machine the tool still selects this kernel by itself, so we have not needed it yet. After every kernel update, type `bash /root/vbios/show_menu.sh | head` and check that both files from your entries are still listed.

Now let GRUB rebuild its menu:

- Proxmox with `proxmox-boot-tool`, like ours (`proxmox-boot-tool status` shows it): `proxmox-boot-tool refresh`. It runs `update-grub` by itself.
- other Debian and Ubuntu systems: `update-grub` (not tested by us)

```
bash /root/vbios/show_menu.sh | grep -E 'menu ok|^vmlinuz|^initrd|^\s*(menuentry|linux)'
```

Expected: `menu ok`, the kernel files from your entries, and both new entries. Read the `linux` line under each: the test entry has both new options, the rescue entry has none of them. **Restart once with the rescue entry,** while everything else is still as before. It has to work.

*Instead of the test entry* (a standard GRUB function, not how we did it): highlight the normal entry in the boot menu, press `e`, remove `panic=…` if it is there, add the two options at the end of the line that begins with `linux`, and start with Ctrl+X. You have to do this again at **every** test start below. It does not replace the rescue entry. You still have to make that one.

**5b. Change the BIOS.** Restart and open the BIOS setup. Set *Boot → Above 4G Decoding* to **Disabled**. Save. In the boot menu choose the **test** entry. The BIOS setting stays until you change it back, only the boot options are for one start.

**5c. Check both cards.** This is the check for all later steps too:

```
cat /proc/cmdline
for b in 0000:03:00.0 0000:06:00.0; do
  lspci -Dnnk -vv -s $b | grep -E '^0000|Region 0|driver in use'
  cat /sys/bus/pci/devices/$b/mem_info_vis_vram_total /sys/bus/pci/devices/$b/mem_info_vram_total
done
dmesg | grep -iE 'amdgpu|no space'
lsblk
```

Expected:

- the options from the table appear in the first line
- for **each** card: `Region 0` with an address and the size from the table, `driver in use: amdgpu`, and two numbers. The first is the visible memory, the second all of it. With `32G` they are the same, with `16G` the first is smaller.
- no `no space` messages for your cards and no amdgpu errors
- all the disks from `before.txt` are there

| When | Start with | Options | Card on bus 03 (flashed first) | Card on bus 06 |
|---|---|---|---|---|
| 5c, nothing flashed | test entry | both | 16G | 16G |
| 6e, first card flashed | test entry | both | 32G | 16G |
| 7, both flashed | test entry | both | 32G | 32G |
| 8, options permanent | normal entry | both | 32G | 32G |
| Way back, not finished | as before | both | 16G if restored, else 32G | 16G if restored, else 32G |
| Way back, finished | normal entry | as in `before.txt` | 16G | 16G |

*Both* means `pci=nocrs,realloc iommu=pt`.

If all this is right, do the test run from step 1.

**Stop if any of this fails.** As long as **both** cards still have the old firmware, the way back is easy: restart, turn Above 4G Decoding **on** again and choose the normal entry. Then switch the services and everything else you switched off on again, as at the end of step 8. Do not make the options permanent.

**If the system does not find its disks:** this happened to us twice, without `iommu=pt`. The NVMe drive and USB were gone. A restart with the normal entry brought them back, and with `iommu=pt` it did not happen again. Do not try to repair or format anything while disks are missing. `iommu=pt` also means that devices are less strictly separated from system memory.

## Step 6. Flash the first card

**Only start this if step 5 was completely clean.** Stay in this system, do not restart before the flash.

**6a. Do the idle check** from step 1. The fans stay at full speed.

**6b. Keep the card awake, and check number and file once more.**

```
cd /root/vbios
source ./save_rom.sh
echo on > /sys/bus/pci/devices/0000:03:00.0/power/control
cat /sys/bus/pci/devices/0000:03:00.0/power/control
./amdvbflash -i
sha256sum 113-D1631700-111.rom
```

Expected: `on`, the line with your bus (`bn` = `03`) and the old `bios p/n`, and the checksum from step 4. In our case the adapter number is `0`. **Stop if** one of them is wrong.

**6c. Flash.** Do not touch the machine until the command has finished.

```
./amdvbflash -fp -fv -p 0 113-D1631700-111.rom
```

`-fp` allows a different part number, `-fv` allows an older version number. Both are needed here. **Never add `-f` or `-fs`**: they switch off checks that should pass. **If the tool asks for `-fm`, stop.** Then the memory setup does not match.

Expected:

```
Old SSID: 0834
New SSID: 0834
Old P/N: 113-D1631711-100
New P/N: 113-D1631700-111
The result of RSA signature verify is PASS.
Old DeviceID: 66A1
New DeviceID: 66A1
…
Old BIOS Version: 016.004.000.064.016969
New BIOS Version: 016.004.000.056.013522
Flash type: GD25Q80C
Burst size is 256
80000/80000h bytes programmed
80000/80000h bytes verified

Restart System To Complete VBIOS Update.
```

**6d. Read it back before you restart.**

```
save_rom 0 after-03.rom && ./amdvbflash -ai 0 | grep -i version
```

Expected: sha256 `f9601f7e100dc4a5a4ae58982182283dc1bf6fd87f48c8f88c6613d1324903de` and version `016.004.000.056.013522`.

The file is 1 MiB, twice as large as the one you flashed. So a direct comparison of the two reports a difference. That is normal.

> **STOP HERE if anything is unclear:** an error, a missing line in 6c, no checksum or another one, another version.
>
> - **Do not restart and do not switch off.** Leave the power and the fans on.
> - **Do not switch the services from step 1 on again.** The guard may switch the machine off when only one card works.
> - **Do not write again,** to neither card. Do not begin "Way back", it starts with a restart.
> - Save everything the tool has printed, the output of `./amdvbflash -i` and the files you read back. Copy them to the second computer.
> - Ask us: https://github.com/mi50-lab/mi50-lab
>
> We have never been in this situation, and we have no tested way out of it. If the ROM differs from your backup, that does not tell you how much was written.

**6e. Restart with the test entry and check.** Above 4G Decoding stays **off**. Run the whole check from 5c again, and this:

```
dmesg | grep 'Detected VRAM'
```

Expected: the row for 6e in the table, and two lines, one per card. The line with `0000:03:00.0` ends with `Detected VRAM RAM=32752M, BAR=32768M`. The line with `0000:06:00.0` still says `BAR=16384M`. Then do the test run from step 1.

**Stop if** the card is missing, `amdgpu` reports errors or a disk is gone. Do not flash the second card. Go to "Way back".

## Step 7. Flash the second card

The same as step 6, but with bus `06` and the adapter number that `./amdvbflash -i` shows for it **now**, for us `1`. Do the idle check first. Then:

```
cd /root/vbios
source ./save_rom.sh
echo on > /sys/bus/pci/devices/0000:06:00.0/power/control
cat /sys/bus/pci/devices/0000:06:00.0/power/control
./amdvbflash -i
sha256sum 113-D1631700-111.rom
```

Expected: `on`, the line with `bn` = `06` and the **old** `bios p/n` `113-D1631711-100`, and the checksum from step 4. The card on bus 03 now shows `113-D1631700-111`, so leave that one alone. **Stop if** one of them is wrong. Then flash:

```
./amdvbflash -fp -fv -p 1 113-D1631700-111.rom
```

Expected: the same output as in 6c, and the same rules. Then read it back before you restart:

```
save_rom 1 after-06.rom && ./amdvbflash -ai 1 | grep -i version
```

Expected: the same checksum and version as in 6d. On our two cards they were identical. **If anything is different, stop as in 6d:** do not write again, leave the power and the fans on, do not restart.

Now restart with the test entry and check as in 6e. Expected: the row for step 7 in the table, and `BAR=32768M` in both `Detected VRAM` lines. Then do the test run from step 1.

## Step 8. Make the boot options permanent

Until now, a normal start leaves the cards without addresses. When the test entry has worked several times, add the options to the normal start. In `/etc/default/grub`, add them to the line that is there:

```
GRUB_CMDLINE_LINUX_DEFAULT="quiet pci=nocrs,realloc iommu=pt"
```

Keep options that you already had. Then let GRUB rebuild its menu as in step 5a and look at the `linux` line of the normal entry. Restart normally and repeat the check from 5c, with the row for step 8.

The rescue entry from step 5a stays. If Linux ever fails to find its disks, start with it. The cards do not work in that entry.

**When the cards work after a normal start, switch everything on again for good:**

```
systemctl enable --now mi50-powercap.service mi50-powercap.timer mi50-guard.timer
systemctl enable --now mi50-sensors.service mi50-fans.service      # only if you used them
```

Also switch on again what you switched off yourself for the flash: the automatic start of the container, Proxmox HA or a hardware watchdog.

Remember this later: in the rescue entry, the emergency shutdown does nothing. But if only one card works, it switches the machine off after about five minutes. `systemctl stop mi50-guard.timer` prevents that.

You need this step for part 3. (We ourselves did it only after part 3, with one more menu entry.)

## Way back

> **Never turn Above 4G Decoding on while a card still has -111.** Our board then hangs before the boot menu. First put the original firmware on **both** cards, then change the BIOS.

**If the board already hangs:** turn Above 4G Decoding **off** again in the BIOS setup. Our board then started normally. If you cannot get into the setup, switch off, unplug the machine, take the cards out and change the setting without them.

**What we have really tested:** one flash back, on one card, on 1 December 2026. The card still responded to the tool. Afterwards it worked normally again with 16 GB visible. For a card that no longer responds, we have tested nothing.

### The normal way

**Only if the last flash passed every check in 6c and 6d.** Otherwise stay at the stop in 6d.

**1. Start the right system.** If you have installed the kernel from part 3, go back to the normal kernel first, as described there. Above 4G Decoding stays **off**. Start with the test entry, or normally after step 8. With these options the cards have addresses.

**2. Switch the services off** as in step 1, and do the idle check.

**3. See which cards need it.**

```
cd /root/vbios
source ./save_rom.sh
./amdvbflash -i
( cd backup && sha256sum -c SHA256SUMS )
```

Expected: four times `OK`. **Stop unless all four backup files say `OK`,** and do not write anything. Only cards with `113-D1631700-111` need the original back. **Do not touch a card that shows `113-D1631711-100`.** Stop if a card is missing or shows anything else.

**4. Write the original back. Only one card per start.** Take a card that shows -111, and the number that `-i` has just shown for it. Go on to step 5 only if everything in this step was as expected.

> **If anything is different, or if the line `card … restored` is missing:** do not write again, to neither card. Leave the power and the fans on. Do not restart. Go on with the stop in 6d.

For the card on bus 03 (here number `0`), first keep it awake:

```
echo on > /sys/bus/pci/devices/0000:03:00.0/power/control
cat /sys/bus/pci/devices/0000:03:00.0/power/control
```

Expected: `on`, and no error. Only then:

```
./amdvbflash -fp -fv -p 0 backup/orig-03-a.rom
```

Expected: `Old P/N: 113-D1631700-111`, `New P/N: 113-D1631711-100`, `PASS`, `100000/100000h bytes programmed` and `100000/100000h bytes verified`. Then:

```
save_rom 0 back-03.rom && cmp back-03.rom backup/orig-03-a.rom && echo card 03 restored
```

Expected: the checksum from step 3 and `card 03 restored`. Now do step 5, before you touch the second card.

For the card on bus 06 (here number `1`), the same in the same order:

```
echo on > /sys/bus/pci/devices/0000:06:00.0/power/control
cat /sys/bus/pci/devices/0000:06:00.0/power/control
```

Expected: `on`, and no error. Only then:

```
./amdvbflash -fp -fv -p 1 backup/orig-06-a.rom
```

```
save_rom 1 back-06.rom && cmp back-06.rom backup/orig-06-a.rom && echo card 06 restored
```

Expected: the same messages as for the first card, and `card 06 restored`.

**5. After each card,** switch the machine off completely and on again, with the same boot options. Run the check from 5c with the row "not finished". Then repeat 2 and 3. The card must now show `113-D1631711-100`. If the other one still shows -111, do 4 for it.

**6. When both cards show -100,** put the old boot menu back:

```
cd /root/vbios
cp grub.before /etc/default/grub
cp 40_custom.before /etc/grub.d/40_custom
```

If you do not want to keep the old kernel any longer, also undo the two lines from 5a: `apt-mark auto proxmox-kernel-7.0.14-31-pve-signed` and `proxmox-boot-tool kernel remove 7.0.14-31-pve`. Then let GRUB rebuild its menu and look at it, as in 5a. Both added entries must be gone. Restart, go straight into the BIOS setup, turn Above 4G Decoding **on** and start normally. Run the check from 5c with the last row.

**7. Switch the services on again** with the two commands at the end of step 8. Check the power limit with `/usr/local/sbin/mi50-powercap.sh --status`, check that `systemctl is-active mi50-guard.timer` says `active`, and open the temperature display. If you switched off anything else for the flash (automatic start of the container, Proxmox HA, a hardware watchdog), switch it on again too. Start the container and mode `safe` only if both power limits are right, the guard timer is active and all six temperatures are fresh and below 80 °C.

We have written the **new** firmware in exactly this state, but not the original. Our one flash back was done with a card that had no addresses.

**If the tool does not find a card,** or the card has no addresses even with the test entry: leave Above 4G Decoding off, stop here and ask us. The machine works without the cards in the meantime. What we did in that situation is at the very end of this page.

**If a card does not respond at all:** not tested. The firmware is in a GD25Q80C chip (marked U3 on the board, 3.3 V). People rewrite such chips with an external programmer. We have not, so we give no steps.

## What this step brought us

On its own, probably little with our engine: `safe` does not use the larger window. A friend measured +7.4 % with other software after the flash and does not know the cause. We have not measured this step separately.

**If the flash tool cannot open a card:** this happened to us once, because we had flashed before turning Above 4G Decoding off. How we got the card back is in [WHAT-DID-NOT-WORK](WHAT-DID-NOT-WORK.md#how-we-got-our-first-card-back). It is a record of our machine, not a recipe.

Next: [part 3, the kernel](3-KERNEL-P2P.md).
