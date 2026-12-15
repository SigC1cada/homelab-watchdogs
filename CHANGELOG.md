# Changelog

All notable changes to this project are documented here. Earlier history is in the git log.

## 1.1.0 - 2026-12-15

### Added

- Heartbeat: every script writes one `OK: heartbeat` line per `HEARTBEAT_HOURS` (default 24). A stale log now means something is wrong. Heartbeat lines are never alerts.
- `storage-watchdog.sh`: ZFS scrub checks. Warns when the last completed scrub is older than `SCRUB_MAX_AGE_DAYS` (35), when a pool has no completed scrub and is older than that, and when a scrub has been running or paused for `SCRUB_STUCK_DAYS` (3) or more. `SCRUB_IGNORE_POOLS` skips pools.
- `STATE_DIR` (default `/tmp`) controls where lock, state, and heartbeat files go.
- `vpn-watchdog.sh`: `IP_CHECK_URLS` sets the public IP lookup services.
- `thermal-watchdog.sh`: logs an error and exits 1 when no temperature sensor can be read, instead of reporting a false all-clear.

### Changed

- `--dry-run` no longer writes the thermal and VPN state files, so a test run cannot advance strikes, cooldown, or the heal counter.
- `vpn-watchdog.sh` heartbeat reports when the leak check was skipped because the host IP could not be fetched.
- Replaced em dashes in script messages and comments with plain hyphens.
- README documents the new variables, the heartbeat, and scheduler scrub thresholds that can skip scrubs.

### Fixed

- `storage-watchdog.sh`: a `smartctl` exit bit 2 was always treated as "standby", which hid disks that could not be opened. It is now standby only when `smartctl` says so, and a warning otherwise.
- Redline thresholds (CPU 90, HDD 55, NVMe 75 degrees C) and the VPN heal budget (3 heals in 6 hours) are unchanged.
