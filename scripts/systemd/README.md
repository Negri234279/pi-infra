# systemd units on the Pi

Host-level timers that live outside the compose stack. Install each by hand (they are
**not** deployed automatically). See the sections below.

> **Deploys are not done from here.** Prod is deployed push-based by
> [`.github/workflows/deploy.yml`](../../.github/workflows/deploy.yml): on every push to
> `main` it connects through the wg-easy VPN and runs [`../deploy.sh`](../deploy.sh) over
> SSH. The old polling `pi-infra-deploy.timer` was removed on 2026-12-23. Its units ran as
> a user that no longer exists, so it had been failing every 5 minutes without ever
> deploying.

## Pi throttle/undervoltage exporter

`rpi-throttled.timer` runs [`../rpi-throttled.sh`](../rpi-throttled.sh) every minute
to publish `vcgencmd get_throttled` as node-exporter textfile metrics
(`node_rpi_under_voltage_now`, `node_rpi_throttled_now`, plus the since-boot
"occurred" flags) — node-exporter doesn't expose these itself. It writes to
`/var/lib/node_exporter/textfile/`, which node-exporter reads via its
`--collector.textfile.directory` mount.

```bash
# adjust the ExecStart path in rpi-throttled.service to your clone, then:
sudo cp scripts/systemd/rpi-throttled.service /etc/systemd/system/
sudo cp scripts/systemd/rpi-throttled.timer   /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now rpi-throttled.timer
```

Alerts `HostUnderVoltage` / `HostThrottled` fire on the live bits. Runs as root
(needs `vcgencmd` and write access under `/var/lib/node_exporter`).

## Backup-container guard

`backup-guard.timer` runs [`../backup-guard.sh`](../backup-guard.sh) every 5 minutes
to make sure the `backup` container is running, and publishes
`pi_backup_container_running` as a node-exporter textfile metric.

Why it exists: the `backup` container mounts the NAS restic repo as a docker `local`
NFS volume, mounted at container-**create** time with `hard`. If the NAS is
unreachable right then (it reboots or powers off for a while), the mount fails, the
container exits 255, and docker's restart policy does **not** retry a create-time
mount failure — so it stays dead until someone runs `docker start`. On 2026-09-18 the
rpi5 rebooted while the NAS was off and three nightly backups were silently missed.
This guard brings the container back automatically the moment the NAS is reachable
again (see [`docs/backups.md`](../../docs/backups.md)).

```bash
# adjust the ExecStart path in backup-guard.service to your clone, then:
sudo cp scripts/systemd/backup-guard.service /etc/systemd/system/
sudo cp scripts/systemd/backup-guard.timer   /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now backup-guard.timer
```

Runs as root (needs the Docker socket and write access under `/var/lib/node_exporter`).
Alert `BackupContainerDown` fires if the container stays down for >6h.
