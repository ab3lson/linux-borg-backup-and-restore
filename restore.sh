#!/bin/bash
# restore.sh - Selective Borg Restore Script

# --- CONFIGURATION (EDIT ME) ---
# Path to your Borg Repository (where your backup data is stored)
# You may need to mount the drive containing the repo first.
# If the repo is on cloud, pull it first: rclone sync gdrive:backup "${BORG_REPO}" -P -v
# !!! REPLACE WITH THE PATH WHERE YOUR REPO IS LOCALLY ACCESSIBLE !!!
BORG_REPO="/path/to/local/or/mounted/borg_repo" 

# Name of the archive you want to restore (e.g., '::hostname-2025-11-18_10:00')
# !!! REPLACE THIS WITH THE ACTUAL ARCHIVE NAME YOU WANT TO RESTORE !!!
ARCHIVE_NAME="::hostname-YYYY-MM-DD_HH:MM" 

# Directory to temporarily extract the archive to. Must be on a drive with free space.
STAGING_DIR="/tmp/restore_temp"

# Main user of the system (used to fix /home permissions)
# !!! REPLACE WITH THE USERNAME WHOSE HOME DIRECTORY YOU ARE RESTORING !!!
MAIN_USER="YOUR_MAIN_USERNAME" 
# -------------------------------

# Parse command-line options
DRY_RUN=""
if [ "$1" = "--dry-run" ]; then
    DRY_RUN="--dry-run"
    echo "Running in dry-run mode: No changes will be made to the target."
fi

# --- PREREQUISITES AND VALIDATION ---

# Ensure we are running as root
if [ "$(id -u)" -ne 0 ]; then
   echo "ERROR: This script must be run as root (using sudo or run from a root shell)."
   exit 1
fi

# Check if Borg is installed
if ! command -v borg &> /dev/null; then
    echo "ERROR: BorgBackup is not installed. Please install Borg before proceeding."
    exit 1
fi

# Mount root directory
ROOT_PARTITION=$(df | grep -G '% /$' | cut -f1 -d ' ')
if [ -z "$ROOT_PARTITION" ]; then
    echo "Root partition not found... Please provide (e.g. /dev/sda1): $ROOT_PARTITION"
    read ROOT_PARTITION
else
    echo "Using $ROOT_PARTITION as the root directory!"
fi
TARGET_ROOT="/mnt/target"
if [ -d "$TARGET_ROOT" ]; then
    echo "Creating mount point: $TARGET_ROOT"
else
    echo "Cleaning mount point: $TARGET_ROOT"
    umount "$TARGET_ROOT"
    if [ "$(ls $TARGET_ROOT | wc -l)" -ne 0 ]; then
        echo "There is still data in $TARGET_ROOT. Empty it and try again..."
    fi
    mkdir "$TARGET_ROOT"
fi
echo "Mounting root partition to: $TARGET_ROOT"
mount "$ROOT_PARTITION" "$TARGET_ROOT"

# Ensure target is mounted
if [ ! -d "${TARGET_ROOT}/etc" ]; then
    echo "ERROR: Target root directory (${TARGET_ROOT}) does not look correctly mounted."
    echo "Please mount your fresh Ubuntu installation's root partition to ${TARGET_ROOT}."
    exit 1
fi

# Verify mount details
echo "Verifying target mount:"
mount | grep "${TARGET_ROOT}"

# Ensure Borg passphrase is set (or Borg will prompt interactively)
if [ -z "$BORG_PASSPHRASE" ] && [ -z "$BORG_PASSCOMMAND" ]; then
    echo "WARNING: BORG_PASSPHRASE is not set. You will be prompted for your passphrase."
fi

# Check repo integrity
echo "Checking Borg repository integrity..."
borg check "${BORG_REPO}"
if [ $? -ne 0 ]; then
    echo "ERROR: Borg repository check failed. Repair or verify your repo before proceeding."
    exit 1
fi

# Check free space for staging
echo "Checking free space for staging directory:"
df -h "$(dirname "${STAGING_DIR}")"

# Cleanup old staging area if it exists
if [ -d "$STAGING_DIR" ]; then
    echo "Cleaning up old staging area..."
    if [ -z "$DRY_RUN" ]; then
        rm -rf "$STAGING_DIR"
    else
        echo "(dry-run) Would remove $STAGING_DIR"
    fi
fi

echo "Creating staging directory: ${STAGING_DIR}"
if [ -z "$DRY_RUN" ]; then
    mkdir -p "$STAGING_DIR"
else
    echo "(dry-run) Would create $STAGING_DIR"
fi

# --- CORE EXTRACTION ---

echo "Starting Borg extraction of archive ${ARCHIVE_NAME}..."
# The --numeric-ids flag is CRITICAL to preserve user/group IDs correctly
# Removed --strip-components 1 to preserve directory structure from backup
# In dry-run, add --dry-run to borg extract
BORG_DRY_RUN=""
if [ -n "$DRY_RUN" ]; then
    BORG_DRY_RUN="--dry-run"
fi

# Move to staging dir for extraction
cd "${STAGING_DIR}"

sudo borg extract \
    --progress \
    --numeric-ids \
    $BORG_DRY_RUN \
    --exclude 'snap' \
    --exclude 'boot' \
    --exclude 'dev' \
    --exclude 'proc' \
    --exclude 'sys' \
    --exclude 'tmp' \
    --exclude 'mnt' \
    --exclude 'media' \
    --exclude 'run' \
    --exclude 'lost+found' \
    --exclude 'var/lib/docker' \
    "${BORG_REPO}${ARCHIVE_NAME}"
    

if [ $? -ne 0 ]; then
    echo "ERROR: Borg extraction failed. Check the repository path, archive name, and passphrase."
    if [ -z "$DRY_RUN" ]; then
        rm -rf "$STAGING_DIR"
    else
        echo "(dry-run) Would remove $STAGING_DIR on failure"
    fi
    exit 1
fi

echo "Extraction successful. Starting selective restore..."

# --- SAFE RESTORES (No Prompt Needed) ---
# This data belongs to the user or is safely separated (opt, usr/local).

echo "--- 1. Restoring User Data (/home and /root) ---"
# We restore into the target root, so the path is ${TARGET_ROOT}/home
rsync -avh --progress $DRY_RUN "${STAGING_DIR}/home/" "${TARGET_ROOT}/home/" || { echo "ERROR: Rsync failed for /home"; exit 1; }
rsync -avh --progress $DRY_RUN "${STAGING_DIR}/root/" "${TARGET_ROOT}/root/" || { echo "ERROR: Rsync failed for /root"; exit 1; }

# Fix main user permissions
echo "Setting correct ownership for /home/${MAIN_USER}..."
if [ -z "$DRY_RUN" ]; then
    chown -R ${MAIN_USER}:${MAIN_USER} "${TARGET_ROOT}/home/${MAIN_USER}"
else
    echo "(dry-run) Would run: chown -R ${MAIN_USER}:${MAIN_USER} ${TARGET_ROOT}/home/${MAIN_USER}"
fi


echo "--- 2. Restoring Self-Contained Applications (/opt and /usr/local) ---"
rsync -avh --progress $DRY_RUN "${STAGING_DIR}/opt/" "${TARGET_ROOT}/opt/" || { echo "ERROR: Rsync failed for /opt"; exit 1; }
rsync -avh --progress $DRY_RUN "${STAGING_DIR}/usr/local/" "${TARGET_ROOT}/usr/local/" || { echo "ERROR: Rsync failed for /usr/local"; exit 1; }

# Global array to track which configs have been explicitly handled by the script
declare -a HANDLED_CONFIGS=()

echo "--- 3. Restoring User-Facing Variable Data (/var/www, /var/mail, /var/local) ---"
# We only copy specific data folders inside /var to avoid package manager state
if [ -d "${STAGING_DIR}/var/www" ]; then
    rsync -avh --progress $DRY_RUN "${STAGING_DIR}/var/www/" "${TARGET_ROOT}/var/www/" || { echo "ERROR: Rsync failed for /var/www"; exit 1; }
    HANDLED_CONFIGS+=("/var/www") # Tracked for audit exclusion
fi
if [ -d "${STAGING_DIR}/var/mail" ]; then
    rsync -avh --progress $DRY_RUN "${STAGING_DIR}/var/mail/" "${TARGET_ROOT}/var/mail/" || { echo "ERROR: Rsync failed for /var/mail"; exit 1; }
    HANDLED_CONFIGS+=("/var/mail") # Tracked for audit exclusion
fi
if [ -d "${STAGING_DIR}/var/local" ]; then
    rsync -avh --progress $DRY_RUN "${STAGING_DIR}/var/local/" "${TARGET_ROOT}/var/local/" || { echo "ERROR: Rsync failed for /var/local"; exit 1; }
    HANDLED_CONFIGS+=("/var/local") # Tracked for audit exclusion
fi


# --- INTERACTIVE CONFIGURATION RESTORE (Prompt Required) ---

# Function to handle interactive copy
interactive_copy() {
    local source_path="$1"
    local target_path="${TARGET_ROOT}${source_path}"
    local source_staging="${STAGING_DIR}${source_path}"
    
    # Track the file/directory name regardless of whether it's copied or skipped
    HANDLED_CONFIGS+=("$source_path") 

    if [ -e "${source_staging}" ]; then
        echo -e "\n--- Found Custom Config: ${source_path} ---"
        echo "The original config is in ${source_staging}."
        
        # Check if the target file/dir exists for comparison
        if [ -e "${target_path}" ]; then
            echo "Displaying differences (old backup vs. fresh install):"
            diff -r "${source_staging}" "${target_path}"
            if [ $? -eq 0 ]; then
                echo -e "No differences found (or files are too new on target). Skipping copy."
                return
            fi
        else
            echo "New file/directory. No conflicts on fresh install."
        fi

        read -r -p "Do you want to copy the backup's version of ${source_path} over the new installation? (y/N) " response
        case "$response" in
            [yY][eE][sS]|[yY]) 
                echo "Copying ${source_path}..."
                local src="$source_staging"
                local tgt="$target_path"
                if [ -d "$source_staging" ]; then
                    src+="/"
                    tgt+="/"
                fi
                rsync -avh $DRY_RUN "$src" "$tgt" || { echo "ERROR: Rsync failed for ${source_path}"; exit 1; }
                ;;
            *)
                echo "Skipping copy. Please review manually later."
                ;;
        esac
    fi
}

echo -e "\n--- 4. INTERACTIVE CONFIGURATION RESTORE (Manual Review Required) ---"

# CRITICAL SYSTEM FILES (MUST be reviewed)
echo "!!! DANGER ZONE FILES: DO NOT BLINDLY OVERWRITE !!!"
interactive_copy "/etc/fstab"          # *** CRITICAL: Contains partition UUIDs. Almost always SKIP. ***
interactive_copy "/etc/default/grub"   # Grub configuration
interactive_copy "/etc/sudoers"        # Sudo configuration file
interactive_copy "/etc/ssh/sshd_config" # SSH Daemon config
interactive_copy "/etc/hosts"          # Hostname/IP mappings
interactive_copy "/etc/alternatives"   # Alternatives (e.g., Java)
interactive_copy "/etc/environment"    # Environment variables

# Application Configurations
interactive_copy "/etc/apache2"
interactive_copy "/etc/nginx"
interactive_copy "/etc/mysql"
interactive_copy "/etc/postgresql"
interactive_copy "/etc/docker"
interactive_copy "/etc/crontab"
interactive_copy "/etc/cron.d"
interactive_copy "/etc/systemd/system" # Custom systemd unit files

# Networking (Review carefully, new install might use different interface names)
interactive_copy "/etc/netplan"
interactive_copy "/etc/network/interfaces"
interactive_copy "/etc/NetworkManager/system-connections"


# --- 5. AUDIT UNHANDLED SYSTEM FILES (The Completeness Check) ---

echo -e "\n--- 5. AUDIT UNHANDLED SYSTEM FILES (The Completeness Check) ---"

UNHANDLED_COUNT=0
echo "Checking for system files in /etc and /var from the backup that were NOT manually reviewed:"

# Known safe/system files in /etc that should be ignored by audit
declare -a ETC_SAFE_SKIP=(
    "/etc/mtab" "/etc/os-release" "/etc/localtime" "/etc/issue" "/etc/issue.net" 
    "/etc/debian_version" "/etc/printcap" "/etc/shadow-" "/etc/passwd-" "/etc/group-"
)

# Known critical/system files in /var that should be ignored by audit
# These are essential for the OS and should NOT be restored from backup.
declare -a VAR_CRITICAL_SKIP=(
    "/var/log" "/var/cache" "/var/tmp" "/var/run" "/var/lock" "/var/spool"
    "/var/lib" "/var/backups" "/var/opt" "/var/metrics" "/var/crash"
    "/var/lib/docker"
)

# Function to check if a path is in a skip list
is_in_list() {
    local search_path="$1"
    shift
    local list_array=("$@")
    for item in "${list_array[@]}"; do
        if [[ "${search_path}" == "${item}"* ]]; then
            return 0 # Path found in list
        fi
    done
    return 1 # Path not found
}

# Directories to audit at the top level in STAGING_DIR
for parent_dir in "etc" "var"; do
    find "${STAGING_DIR}/${parent_dir}" -mindepth 1 -maxdepth 1 | while read -r item; do
        relative_path="${item#${STAGING_DIR}}"
        
        # 1. Check if item was explicitly handled in Steps 3 or 4
        if is_in_list "$relative_path" "${HANDLED_CONFIGS[@]}"; then
            continue
        fi

        # 2. Check if item is a known safe/critical system file/dir
        is_safe_system_skip=0
        if [[ "$parent_dir" == "etc" ]]; then
            if is_in_list "$relative_path" "${ETC_SAFE_SKIP[@]}"; then
                is_safe_system_skip=1
            fi
        elif [[ "$parent_dir" == "var" ]]; then
            if is_in_list "$relative_path" "${VAR_CRITICAL_SKIP[@]}"; then
                is_safe_system_skip=1
            fi
        fi

        if [ "$is_safe_system_skip" -eq 0 ]; then
            # If the item was not handled and is not a known safe/system skip, prompt for review
            echo -e "\n>>> WARNING: Found UNHANDLED config/directory: ${relative_path} <<<"
            
            target_path="${TARGET_ROOT}${relative_path}"
            if [ -e "${target_path}" ]; then
                echo "Displaying differences (old backup vs. fresh install):"
                diff -r "${STAGING_DIR}${relative_path}" "${target_path}"
            else
                echo "This file/directory does not exist on the fresh install."
            fi

            read -r -p "Review and copy this UNHANDLED item? (y/N/S to Skip permanently) " audit_response
            case "$audit_response" in
                [yY][eE][sS]|[yY]) 
                    echo "Copying ${relative_path}..."
                    local src="${STAGING_DIR}${relative_path}"
                    local tgt="${target_path}"
                    if [ -d "$src" ]; then
                        src+="/"
                        tgt+="/"
                    fi
                    rsync -avh $DRY_RUN "$src" "$tgt" || { echo "ERROR: Rsync failed for ${relative_path}"; exit 1; }
                    ;;
                [sS])
                    echo "Skipping ${relative_path}."
                    ;;
                *)
                    echo "Skipping ${relative_path}. Please review manually later."
                    ;;
            esac
            UNHANDLED_COUNT=$((UNHANDLED_COUNT + 1))
        fi
    done
done


echo -e "\n--- Audit Complete ---"
if [ "$UNHANDLED_COUNT" -eq 0 ]; then
    echo "All system configuration files in /etc and /var seem to have been explicitly handled or reviewed."
else
    echo "Found $UNHANDLED_COUNT unhandled configuration items. Scroll up for review prompts."
fi


# --- FINAL CLEANUP AND INSTRUCTIONS ---

echo -e "\n--- 6. Cleanup ---"
echo "Removing staging directory ${STAGING_DIR}..."
if [ -z "$DRY_RUN" ]; then
    rm -rf "$STAGING_DIR"
else
    echo "(dry-run) Would remove $STAGING_DIR"
fi

echo -e "\n\n======================================================="
echo "               RESTORE COMPLETE"
echo "======================================================="
echo "NEXT STEPS (Execute these on the newly rebooted system):"
echo "1. Reboot into your freshly restored system. Fingers crossed! "
echo "   -> sudo reboot"
echo ""
echo "2. Reinstall all your packages (Note: If migrating from Unraid, adapt package list for Ubuntu equivalents):"
echo "   a. Ensure your package_list.txt is in your home directory (generated via 'dpkg --get-selections > package_list.txt' on old Ubuntu system)."
echo "   b. Run the following command:"
echo "      sudo apt update"
echo "      cat /home/${MAIN_USER}/package_list.txt | xargs sudo apt install -y"
echo "      sudo apt autoremove"
echo ""
echo "3. Review critical system files manually:"
echo "   - /etc/fstab (Ensure UUIDs are correct for your new partitions)"
echo "   - /etc/netplan/ or /etc/network/interfaces (Verify networking)"
echo "   - Run 'update-grub' if modified grub config"
echo "   - Run 'netplan apply' for networking changes"
echo "   - Reinstall and configure Docker if needed: systemctl enable --now docker"
echo "   - Check boot logs: journalctl -b"
echo "======================================================="

exit 0
