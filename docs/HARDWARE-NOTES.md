# Hardware notes

Details of our machine that do not belong to a single step. The steps themselves are in [part 1](1-SOFTWARE.md) (cooling, power, engine), [part 2](2-FULL-BAR.md) (VBIOS, BIOS, boot) and [part 3](3-KERNEL-P2P.md) (kernel).

## Our machine

- ASUS PRIME Z270-A (BIOS 1302), i7-7700, 64 GB DDR4-2400, 1200 W power supply
- 2× MI50 32 GB (gfx906), each at PCIe 3.0 x8 directly on the CPU
- Proxmox VE 9.2, engine in an unprivileged container (Ubuntu 24.04, 8 CPU cores, 45,056 MiB of RAM, no swap), ROCm/TheRock 10.2.0

## Temperatures we have seen

| Situation | Highest values |
|---|---|
| No airflow, idle | 51 → 77 °C in 13 minutes, still climbing |
| Makeshift fans, 100 W | 71 → 84 °C in about 25 seconds |
| Final cooling, 125 W, first load test | levelled off at 68 °C junction after about 4 minutes |
| Final cooling, 150 W, benchmarks | 73 °C junction, 62 °C memory |
| Final cooling, 150 W, one hour of requests | 75 °C junction, 61 °C memory |

*Junction* is the hottest spot on the chip. The cards report 100 °C junction and 94 °C memory as critical. Do not plan to get near that.

## Fans

| Connector on our board | Fans | `pwm` number in Linux |
|---|---|---:|
| CHA_FAN2 | duct for the MI50s, 2× Arctic P12 Pro PST, one behind the other (together 0.66 A according to the maker) | 3 |
| CHA_FAN1 | front of the case | 1 |
| H_AMP_FAN | exhaust, top and rear | 6 |

These numbers are valid for our board only (fan chip NCT6793D). The header of [`host/mi50-fans.py`](../host/mi50-fans.py) says how to find yours.

- Our own machine runs with the boot option `acpi_enforce_resources=lax`, because Linux does not see the fan chip otherwise. **We do not recommend it:** with it, Linux and the BIOS can use the same chip at the same time. If Linux does not see your fan chip, let the fans run at full speed and do without the fan script.
- If you use Prometheus, both Python scripts also write into `/var/lib/prometheus/node-exporter/`, as long as this folder exists.
- Make full speed the BIOS default. After one reboot our fan script did not start, and this default kept the cards cool. The cause was the order of two services. The files in `host/` avoid it: the fan service hangs on the sensor service, not on the general system start.

## How the emergency shutdown reads the cards

- It stops reading at the first temperature of 85 °C or more. Then its line shows fewer than six values.
- The sensor service writes a value of 80 °C or more into its file at once, before it reads the rest.
- 0 °C counts as a missing value.
- `EXPECTED_BDFS` must contain as many addresses as `CARDS` says.
- If a setting in `/etc/default/mi50-guard` is invalid (also `80C` instead of `80`), the script uses its default instead (85 °C, 5 minutes, 2 cards), says `Invalid guard setting` and ends with status 2.
- A temperature of 85 °C or more powers off at once. The script then does not look at anything else first.
- Times are seconds since boot (`/proc/uptime`). The sensor service writes them as `boot_s` too, so the age of its file does not depend on the system clock either.
- The counter lives in `/run`, which is empty after every boot.

## Checking the PCIe link

Cards at idle may report a slower link, so check while the engine is working:

```
sudo lspci -vv -s 03:00.0 | grep LnkSta
```

On a board like ours it should say `8GT/s` and `x8`.

## Checking the memory type for direct writes

Mode `full` sets `HSA_FORCE_FINE_GRAIN_PCIE=1`. With this variable set, `rocminfo` must list a pool called `FINE GRAINED` **under each GPU**. One under the CPU does not count.

Speeds and test conditions are in [MEASUREMENTS](MEASUREMENTS.md).
