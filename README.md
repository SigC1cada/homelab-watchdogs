# homelab-watchdogs

Three small Bash watchdogs for a TrueNAS SCALE or other Linux Docker home server. A healthy run writes nothing to its log except one `OK: heartbeat` line per day (see [Heartbeat](#heartbeat)).

> **Tested setup.** I built these for my own TrueNAS SCALE Jellyfin/Docker home server, and that is the only machine I have explicitly tested: an Intel i3-14100 with 4 SATA HDDs and 1 NVMe. Run each script with `--dry-run` on your host before you schedule it.

## Scripts

| Script | Schedule | What it watches |
| --- | --- | --- |
| `scripts/thermal-watchdog.sh` | Every 5 minutes | CPU, HDD, and NVMe temperature. Stops containers, then powers the host off if the heat stays. |
| `scripts/vpn-watchdog.sh` | Every 5 minutes | Gluetun kill-switch. Stops the app on a confirmed WAN leak, and restarts a stuck stack only within a heal budget. |
| `scripts/storage-watchdog.sh` | Once a day | ZFS pool health, capacity, and I/O errors, plus SMART media errors on SATA, SAS, and NVMe. |

## Measured Overhead

Timed on that TrueNAS SCALE server (Intel i3-14100, 4 SATA HDDs + 1 NVMe). Healthy runs append nothing to the log apart from the daily heartbeat line. The timings below were taken on v1.0 and have not been re-measured for v1.1.

| Script | Schedule | Wall clock | CPU time |
| --- | --- | --- | --- |
| `thermal-watchdog.sh` | Every 5 minutes | ~0.36s | ~0.19s |
| `vpn-watchdog.sh` | Every 5 minutes | ~0.76s | ~0.31s |
| `storage-watchdog.sh` | Daily | ~0.82s | ~0.30s |

## Requirements

Run all three as **root**. They need root for SMART data, Docker, and power-off.

- Bash 4 or newer
- `smartctl` from [smartmontools](https://www.smartmontools.org/) for the thermal and storage scripts
- `zpool` for pool checks (already on TrueNAS; the storage script skips ZFS when it is absent)
- `sensors` from [lm-sensors](https://github.com/lm-sensors/lm-sensors), optional. Without it, the thermal script reads `/sys/class/thermal`
- Docker, required for the VPN script and optional for the thermal script
- `curl` or `wget` on the host and inside the VPN and app containers

TrueNAS SCALE already includes `smartctl` and `zpool`. It does not ship `lm-sensors`, and `apt` is disabled there, so leave the CPU thermal-zone fallback in place. On Debian, Ubuntu, or Proxmox:

```bash
sudo apt update && sudo apt install -y smartmontools lm-sensors
```

## Install

```bash
git clone https://github.com/SigC1cada/homelab-watchdogs.git
cd homelab-watchdogs
```

### TrueNAS SCALE

Keep the scripts on pool storage so an OS upgrade does not remove them. Replace `<pool>` with your pool name (`tank`, `media`, and so on):

```bash
sudo mkdir -p /mnt/<pool>/scripts
sudo cp scripts/thermal-watchdog.sh scripts/vpn-watchdog.sh scripts/storage-watchdog.sh /mnt/<pool>/scripts/
sudo chmod 755 /mnt/<pool>/scripts/thermal-watchdog.sh /mnt/<pool>/scripts/vpn-watchdog.sh /mnt/<pool>/scripts/storage-watchdog.sh
```

Logs default to `/var/log`. To keep them across reboots, set `LOG_FILE` to a path on the pool (see each script below).

Add one cron job per script under **System → Advanced Settings → Cron Jobs → Add**. The screen is documented in [Managing Cron Jobs](https://www.truenas.com/docs/scale/25.10/scaletutorials/systemsettings/advanced/managecronjobsscale/) (TrueNAS 25.10, the current stable docs). On newer releases, open the same **System → Advanced Settings** page. For every job:

| Field | Value |
| --- | --- |
| Run As User | `root` |
| Hide Standard Output | Checked. Healthy runs are silent on stdout. |
| Hide Standard Error | Unchecked. Alerts go to stderr only when something is wrong. See [Notifications & Alerting](#notifications--alerting). |
| Enabled | Checked |

`smartctl -n standby` errors are discarded inside the thermal and storage scripts, so a sleeping disk does not send mail on every run.

#### thermal-watchdog.sh

```bash
sudo /mnt/<pool>/scripts/thermal-watchdog.sh --dry-run
```

A healthy read looks like this:

```text
DRY-RUN OK (stage=normal): CPU=39C sda=35C sdb=39C nvme0n1=42C
```

| Field | Value |
| --- | --- |
| Description | `Thermal watchdog` |
| Command | `/mnt/<pool>/scripts/thermal-watchdog.sh` |
| Schedule | Custom `*/5 * * * *` |

This script can power the server off. Threshold overrides go in the Command field:

```bash
CPU_MAX=85 HDD_MAX=50 /mnt/<pool>/scripts/thermal-watchdog.sh
```

#### vpn-watchdog.sh

```bash
sudo /mnt/<pool>/scripts/vpn-watchdog.sh --dry-run
```

A healthy read names the VPN IP, the app IP, and the host WAN IP, and says `no leak`.

| Field | Value |
| --- | --- |
| Description | `VPN watchdog` |
| Command | `/mnt/<pool>/scripts/vpn-watchdog.sh` |
| Schedule | Custom `*/5 * * * *` |

The defaults are the containers `gluetun` and `qbittorrent`. Set both when your names differ:

```bash
VPN_CONTAINER=gluetun APP_CONTAINER=qbittorrent /mnt/<pool>/scripts/vpn-watchdog.sh
```

#### storage-watchdog.sh

```bash
sudo /mnt/<pool>/scripts/storage-watchdog.sh --dry-run
```

`--dry-run` and `--verbose` print the summary. A normal daily run stays quiet unless something is wrong.

| Field | Value |
| --- | --- |
| Description | `Storage watchdog` |
| Command | `/mnt/<pool>/scripts/storage-watchdog.sh` |
| Schedule | Custom `15 4 * * *` (04:15 every day; pick any quiet hour) |

```bash
POOL_CAP_WARN=80 NVME_WEAR_WARN=85 /mnt/<pool>/scripts/storage-watchdog.sh
```

### Other Linux hosts

```bash
sudo install -m 755 scripts/thermal-watchdog.sh /usr/local/sbin/thermal-watchdog.sh
sudo install -m 755 scripts/vpn-watchdog.sh /usr/local/sbin/vpn-watchdog.sh
sudo install -m 755 scripts/storage-watchdog.sh /usr/local/sbin/storage-watchdog.sh

sudo /usr/local/sbin/thermal-watchdog.sh --dry-run
sudo /usr/local/sbin/vpn-watchdog.sh --dry-run
sudo /usr/local/sbin/storage-watchdog.sh --dry-run
sudo crontab -e
```

```cron
*/5 * * * * /usr/local/sbin/thermal-watchdog.sh
*/5 * * * * /usr/local/sbin/vpn-watchdog.sh
15 4 * * * /usr/local/sbin/storage-watchdog.sh
```

Environment variables can sit above the jobs:

```cron
CPU_MAX=85
VPN_CONTAINER=gluetun
APP_CONTAINER=qbittorrent
*/5 * * * * /usr/local/sbin/thermal-watchdog.sh
*/5 * * * * /usr/local/sbin/vpn-watchdog.sh
15 4 * * * /usr/local/sbin/storage-watchdog.sh
```

Jellyfin installed as a systemd service is not a container. The thermal script will not stop it. Add `systemctl stop jellyfin` next to the `docker stop` calls in `stop_running_containers` and `graceful_poweroff`, and `systemctl start jellyfin` next to the `docker start` loop in the cooldown recovery branch.

## What each script does

### thermal-watchdog.sh

State is kept in `$STATE_DIR/thermal-watchdog.state` (`/tmp` by default). A reboot starts over at normal. Cron every 5 minutes:

1. **Strike 1.** Log a warning and wait. A short transcode or scrub can clear on its own.
2. **Strike 2.** Save the names of containers that are running, stop them with `docker stop -t 30`, and enter cooldown. Containers that were already stopped are left alone.
3. **Cooldown.** Healthy again: start only the containers this script stopped, then enter a 2-hour probation. Still at redline, or still above the safe thresholds after two cooldown checks: `sync`, then power off.
4. **Probation.** Another redline in this window powers off immediately. If the window ends without a new redline, the watchdog returns to normal.

| Sensor | Redline | Healthy |
| --- | --- | --- |
| CPU (`Package id 0`, `Tctl` / `Tdie`, or the hottest thermal zone under 150°C) | `>= 90°C` | `<= 75°C` |
| HDDs (`/dev/sd*`, SATA and SAS; sleeping drives are not woken) | `>= 55°C` | `<= 48°C` |
| NVMe (`/dev/nvme*n*`; partitions are skipped) | `>= 75°C` | `<= 65°C` |

A sensor is healthy at the safe value. It counts as warm only above that value.

| Variable | Default | Meaning |
| --- | --- | --- |
| `CPU_MAX` / `CPU_SAFE` | `90` / `75` | CPU redline and healthy temperature (°C) |
| `HDD_MAX` / `HDD_SAFE` | `55` / `48` | HDD redline and healthy temperature (°C) |
| `NVME_MAX` / `NVME_SAFE` | `75` / `65` | NVMe redline and healthy temperature (°C) |
| `PROBATION_SECS` | `7200` | Probation length after a recovery |
| `LOG_FILE` | `/var/log/thermal-watchdog.log` | Log path. Copied to `LOG_FILE.old` past 512 KB |
| `STATE_DIR` | `/tmp` | Where the lock, state, stopped-container list, and heartbeat files live |
| `HEARTBEAT_HOURS` | `24` | Hours between `OK: heartbeat` lines. `0` turns it off |

`--dry-run` prints the line it would have logged. It does not stop containers, power off, or change the saved state.

If no temperature can be read at all (no `sensors`, no thermal zones, no `smartctl` data), the script logs `ERROR: no temperature sensor could be read` and exits 1 on every run instead of reporting a false all-clear. Fix the sensor source or the permissions.

### vpn-watchdog.sh

Defaults to the containers `gluetun` and `qbittorrent`. If the app container is not running, the script leaves it stopped. That includes the run after a leak: the app is not started again for you.

1. **Confirmed leak.** The app's IPv4 address matches the host WAN address. The script stops the app immediately (`docker stop -t 15`). It does not wait for a second sample.
2. **Other trouble** (VPN down or unhealthy, app attached to a stale container network, missing egress address, or app IP different from the VPN IP). Strike 1 waits one cycle. Strike 2 heals: `docker compose restart` of the VPN service, then `up -d --force-recreate` of the app. Without a compose project, it restarts the two containers, with 10 seconds between them.
3. **Heal budget.** At most 3 heals in 6 hours. The next failure stops the app instead of restarting it again.

| Variable | Default | Meaning |
| --- | --- | --- |
| `VPN_CONTAINER` | `gluetun` | VPN container name |
| `APP_CONTAINER` | `qbittorrent` | App that must egress through the VPN |
| `MAX_HEALS_PER_WINDOW` | `3` | Restarts allowed before the app is stopped |
| `HEAL_WINDOW_SECS` | `21600` | Length of that window (6 hours) |
| `LOG_FILE` | `/var/log/vpn-watchdog.log` | Log path. Copied to `LOG_FILE.old` past 512 KB |
| `IP_CHECK_URLS` | `https://api.ipify.org https://ifconfig.me/ip` | Space separated services that return the caller's public IPv4 address as plain text, tried in order. Point it at your own service if you prefer |
| `STATE_DIR` | `/tmp` | Where the lock, state, and heartbeat files live |
| `HEARTBEAT_HOURS` | `24` | Hours between `OK: heartbeat` lines. `0` turns it off |

`--dry-run` prints the check and does not stop, restart, or change the saved strike and heal counters.

The leak comparison needs the host's public address. When it cannot be fetched, the leak check is skipped and the heartbeat line says `leak check SKIPPED`. The app-versus-VPN address comparison still runs.

### storage-watchdog.sh

Once a day is enough. On a problem it appends one warning line to the log, repeats that line on stderr, and exits 1. It does not print the warning on stdout. It warns when any of these are true:

- A ZFS pool is not `ONLINE`, is at or above 80% full, or has non-zero read, write, or checksum errors
- A SATA or SAS disk fails its SMART health check, or has reallocated, pending, or uncorrectable sectors
- An NVMe drive fails SMART, has a non-zero critical warning, has media errors, or its percentage used is at or above 85%
- A pool's last completed scrub is 35 or more days old, or it has no completed scrub on record and the pool itself is 35 or more days old (a canceled scrub does not count as completed)
- A scrub has been running or paused for 3 or more days, which usually means it is stuck
- `smartctl` could not read a disk at all (distinct from a sleeping disk)

Sleeping SATA and SAS disks are left asleep (`smartctl -n standby`). When `smartctl` reports exit bit 2 and says the disk is in standby, that is recorded as standby and is not a warning. Exit bit 2 without a standby message means the device could not be opened, and that is a warning. NVMe partitions (`nvme0n1p1` and so on) are skipped.

| Variable | Default | Meaning |
| --- | --- | --- |
| `POOL_CAP_WARN` | `80` | Warn when a pool is at or above this percent full |
| `NVME_WEAR_WARN` | `85` | Warn when NVMe percentage used is at or above this |
| `SCRUB_MAX_AGE_DAYS` | `35` | Warn when the last completed scrub is at least this old. `0` turns the scrub checks off |
| `SCRUB_STUCK_DAYS` | `3` | Warn when a scrub has been running or paused this long |
| `SCRUB_IGNORE_POOLS` | empty | Space separated pool names to skip in the scrub checks |
| `LOG_FILE` | `/var/log/storage-watchdog.log` | Log path. Copied to `LOG_FILE.old` past 512 KB |
| `STATE_DIR` | `/tmp` | Where the lock and heartbeat files live |
| `HEARTBEAT_HOURS` | `24` | Hours between `OK: heartbeat` lines. `0` turns it off |

`--dry-run` and `--verbose` print the summary. A scheduled run with nothing to report writes no log line apart from the daily heartbeat.

**Scrub schedules can silently skip.** Some schedulers (TrueNAS scrub tasks, for example) have a threshold in days and skip a run when the pool's last scrub is newer than that threshold, counting from pool creation when there is no scrub on record. A weekly schedule with a 35 day threshold therefore scrubs about every 35 days, and a brand new pool shows no scrub for over a month. The scrub check above is independent of the scheduler, so it catches a scrub that never runs or never finishes. Start one by hand with `zpool scrub <pool>` when it reports overdue.

## Notifications & Alerting

A healthy run writes nothing to the log and prints nothing on stdout or stderr. TrueNAS SCALE cron (Hide Standard Error unchecked) and Linux cron (`MAILTO`) mail you only when a script reports a real event.

`ALERT_STDERR` defaults to `true`. Warning, action, recovery, cooldown, leak, error, and critical lines are copied to stderr with the same timestamp written to the log. Lines that start with `OK` or `DRY-RUN` are not alerts. `--dry-run` never alerts: it only prints on stdout.

Set `ALERT_STDERR=false` to keep those lines in the log file only.

`WEBHOOK_URL` is unset by default. Leave it unset and a healthy run does not call `curl`. When it is set, an alert (not a dry run) sends one best-effort POST. A webhook failure cannot stop a thermal power-off or a VPN kill switch: the request times out after 10 seconds and is ignored if it fails.

The body is chosen from the URL:

| URL | Body |
| --- | --- |
| `discord.com/api/webhooks/` or `discordapp.com/api/webhooks/` | JSON `{"content":"..."}` |
| `hooks.slack.com/` | JSON `{"text":"..."}` |
| Anything else, including `ntfy.sh` | Plain text |

The message starts with the hostname and the script name.

TrueNAS Command field, or the environment of a crontab:

```bash
# ntfy.sh
WEBHOOK_URL=https://ntfy.sh/my-homelab-alerts /mnt/<pool>/scripts/thermal-watchdog.sh

# Discord
WEBHOOK_URL='https://discord.com/api/webhooks/123/token' /mnt/<pool>/scripts/vpn-watchdog.sh

# Slack
WEBHOOK_URL='https://hooks.slack.com/services/T00/B00/xxx' /mnt/<pool>/scripts/storage-watchdog.sh

# Log file only (no stderr mail, no webhook)
ALERT_STDERR=false /mnt/<pool>/scripts/thermal-watchdog.sh
```

## Heartbeat

Each script writes one line such as `OK: heartbeat (stage=normal CPU=41C sda=36C)` every `HEARTBEAT_HOURS` (default 24, with a 10 minute grace for cron jitter). It is never sent as an alert. Because a healthy run is otherwise silent, a log with no recent heartbeat means cron stopped, the script is failing before it logs, or the host was down. Check the newest heartbeat age from your own monitoring, for example:

```bash
find /var/log -name '*-watchdog.log' -mmin +1500   # no write in about 25 hours
```

The heartbeat timestamp is kept in `$STATE_DIR/<script>.heartbeat`, so a reboot (which clears `/tmp`) writes a fresh heartbeat on the next run. `--dry-run` only reports that a heartbeat is due and never writes one.

## Logs

| File | Script |
| --- | --- |
| `/var/log/thermal-watchdog.log` | `thermal-watchdog.sh` |
| `/var/log/vpn-watchdog.log` | `vpn-watchdog.sh` |
| `/var/log/storage-watchdog.log` | `storage-watchdog.sh` |

Runtime state for the thermal and VPN scripts, and the heartbeat timestamps, are under `STATE_DIR` (default `/tmp`) and are cleared on reboot. Set `STATE_DIR` to persistent storage to keep them. Each script also takes a non-blocking lock in `STATE_DIR` so a slow run does not overlap the next cron tick.

## License

[MIT](LICENSE) © 2026 Bryan Kelly
