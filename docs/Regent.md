# Regent 0.8.2

Open Gameplay Admin → Economy → Landsraad Bot on the local DST desktop. The Windows VM connection must already work. Setup uses the selected VM, its configured PostgreSQL port and the existing DST SSH helper. No separate dashboard or credentials are required.

Regent 0.8.2 requires a positive goal on every one of the 25 tasks. A zero, negative or missing goal blocks the entire turn in both preview and live scoring. On 0.8.0 or 0.8.1, pause scoring and choose **Upgrade Regent** to update the installed database routines.

## Before installation

- Take a normal battlegroup backup before modifying an existing installation.
- Use a standard dedicated VM with Bash, OpenRC crond, root crontab, k3s, psql in the database pod and the standard game schema. The VM must have a single ready database pod. Multiple candidates, unknown runners and conflicting cron entries block setup.
- Check the battlegroup shown in the confirmation. A refresh only reads status. The preview never applies points.

## Setup

- **Install Regent** creates the schema and one scheduled job. Defaults are Both, Normal at 8% per faction, Players only, 15 minutes and victory protected. Scoring stays paused.
- **Migrate to Regent** recognizes the original v0.7 Edrilia release. Close older management windows, pause scoring and verify both switches are off. Migration preserves settings, history and the last applied turn. It replaces the old job and runner, keeps an inactive copy under /var/backups, and renames the database schema. Older dashboards and rollback scripts are incompatible after migration.
- **Upgrade Regent** appears for a supported earlier managed release when a newer bundle is available. **Repair installation** refreshes a verified runner, routines and scheduler. Both require paused scoring.
- **Uninstall Regent** removes the active runner, release receipt, scheduled task, preview view and scoring function. The inactive regent_archive schema keeps saved settings and history. Reinstall restores this data. Game scores and backups are preserved.

With both scoring switches off, you can save settings between terms or while the game map is unavailable. The database must be reachable. Saving leaves scoring paused. Activation and each turn still require a ready server and a valid board.

If scoring is enabled when a term ends, the scheduler waits for a valid board and resumes automatically when the scoring conditions are met. If scoring is paused, it stays paused across terms. Once a new board is available, select **Refresh status**, then **Enable live scoring**.

Review the saved faction, rates, activity, interval and victory permission before selecting **Enable live scoring**. Persistent mode with victory allowed can end a term with no players online. Saving settings pauses scoring. A turn already running can finish.

## Diagnostics and recovery

Refresh after an interruption. Confirm the displayed battlegroup, both switches and scheduler before enabling. Setup stages VM files and cron while paused, then runs transactional schema changes. An ordinary SQL failure triggers a best-effort restore of the previous files and crontab. A lost connection during commit or an abrupt VM shutdown can require manual recovery. If the installation cannot be verified, keep scoring off and check the VM and database against the backup. Never install a second scheduler alongside a partial installation.

The runtime is /usr/local/sbin/regent-bot. Its release receipt pins the installed runner to the discovered battlegroup and port. Cron checks once per minute. PostgreSQL enforces the configured interval and prevents replay. Scoring requires both /etc/regent-live and the database switch. The standard VM connection, installed runtime and in-game scoring are separate checks.
