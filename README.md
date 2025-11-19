## 💾 BorgBackup Scripts README

This repository contains two primary scripts for managing backups using [BorgBackup](https://www.borgbackup.org/) and `rclone`. These scripts are designed for a server or desktop environment running Linux (e.g., Debian/Ubuntu).

---

### ⚠️ IMPORTANT: Configuration

**Before running either script, you MUST edit the `--- CONFIGURATION (EDIT ME) ---` section at the top of the file and replace the placeholder values with your specific paths and usernames.**

### 1. `backup.sh`

This script creates a Borg backup archive and synchronizes the repository to a cloud destination using `rclone`.

#### ⚙️ Configuration Variables

| Variable | Description |
| :--- | :--- |
| `BORG_REPO` | **Local** path where your Borg repository lives (e.g., `/mnt/backup/borg`). |
| `CLOUDDEST` | **Rclone** remote path for the cloud sync (e.g., `gdrive:my_server_backups`). |
| `BORG_PASSPHRASE` | **Strongly recommended to use environment variables or BORG_PASSCOMMAND** instead of storing the passphrase directly in the script. |

#### 🚀 Key Features

* **Selective Backup:** Backs up critical system directories and user data: `/etc`, `/home`, `/root`, `/opt`, `/var`, and `/usr/local`.
* **Package List Creation:** Generates a list of all installed packages (`dpkg --get-selections`) to assist with system restoration.
* **Retention Policy (`prune`):** Maintains 7 daily, 4 weekly, and 6 monthly archives.
* **Cloud Sync:** Uses `rclone sync` to push the local Borg repository to the configured `CLOUDDEST`.
* **Logging:** All output is logged to `/var/log/borg.log`.

#### ▶️ Usage

1.  **Configure:** Edit the `BORG_REPO` and `CLOUDDEST` variables in `backup.sh`.
2.  **Permissions:** Ensure the script is executable: `chmod +x backup.sh`
3.  **Run:** Execute manually or set up a scheduled job (e.g., using `cron` or `systemd` timers): `./backup.sh`

### ⏰ Automating with Cron

To schedule the backup script to run automatically, you can use cron.

1.  **Open the crontab for the desired user (likely root):**
    ```bash
    crontab -e
    ```

2.  **Add the following line** to run the backup every day at 1:00 AM. Adjust the path (`/path/to/your/backup.sh`) as necessary.

    ```cron
    # Run Borg backup and Rclone sync daily at 1:00 AM
    0 1 * * * /path/to/your/backup.sh
    ```

---

### 2. `restore.sh`

This script provides a **selective, interactive, and guided** approach to restoring a Borg archive onto a fresh Linux installation.

#### ⚠️ **CRITICAL WARNING**

This script must be run as `root` from a separate recovery environment (e.g., a Live CD). It performs destructive actions. Use the `--dry-run` flag first and **review all interactive prompts carefully.**

#### ⚙️ Configuration Variables

| Variable | Description |
| :--- | :--- |
| `BORG_REPO` | Path to the Borg repository. This repo must be pulled from the cloud or locally mounted **before** running the script. |
| `ARCHIVE_NAME` | The full name of the specific archive to restore (e.g., `::myhostname-2025-11-18_10:00`). |
| `MAIN_USER` | The primary username for the system you are restoring. This is essential for correctly setting file ownership in `/home`. |

#### 🚀 Key Features

* **Target Mounting:** Attempts to find and mount the target OS root partition to `/mnt/target`.
* **Safe Restores:** Automatically restores user data (`/home`, `/root`) and application data (`/opt`, `/usr/local`).
* **Interactive Config Restore:** Prompts the user to review and approve overwriting critical configuration files in `/etc/` (e.g., `/etc/fstab`, `/etc/netplan`). **This step is critical for system stability.**
* **Audit Check:** Scans the remaining files in `/etc` and `/var` from the backup that were not explicitly handled, ensuring no custom configurations are missed.
* **Dry-Run Mode:** Supports `sudo ./restore.sh --dry-run` to test the copy logic before execution.

#### ▶️ Usage

1.  **Preparation:** Boot into a rescue environment (Live CD).
2.  **Access Repo:** Ensure your `BORG_REPO` is accessible (either locally or pulled via `rclone sync`).
3.  **Configure:** **Crucially**, update `BORG_REPO`, `ARCHIVE_NAME`, and `MAIN_USER` in `restore.sh`.
4.  **Dry-Run (Mandatory):** `sudo ./restore.sh --dry-run`
5.  **Run:** `sudo ./restore.sh`
6.  **Post-Restore:** Follow the **NEXT STEPS** section in the script's final output for rebooting and reinstalling packages.