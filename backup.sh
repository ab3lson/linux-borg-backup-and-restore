#!/bin/sh
LOGFILE="/var/log/borg.log"

# --- CONFIGURATION (EDIT ME) ---
# This is the location your Borg program will store the backup data to
# !!! REPLACE WITH YOUR DESIRED LOCAL REPO PATH !!!
export BORG_REPO='/path/to/local/borg/repository' 

# This is the location you want Rclone to send the BORG_REPO to 
# !!! REPLACE WITH YOUR Rclone REMOTE NAME AND PATH (e.g., 'gdrive:backup') !!!
export CLOUDDEST='rclone_remote_name:path/to/cloud/folder'

# Main directory for Borg cache and base (adjust if needed)
export BORG_CACHE_DIR='/mnt/user/appdata/borg/cache/'
export BORG_BASE_DIR='/mnt/user/appdata/borg/'

# Setting this, so you won't be asked for your repository passphrase:
# WARNING: NEVER COMMIT PASSWORDS TO GITHUB. Use a secure method like 
# BORG_PASSCOMMAND or an environment variable set in a non-committed file.
# export BORG_PASSPHRASE='YOUR_REPO_KEY_HERE'

# Use 'yes' if the repo is unencrypted (not recommended) or if you are sure 
# you want to access an unencrypted repo.
export BORG_UNKNOWN_UNENCRYPTED_REPO_ACCESS_IS_OK=yes
# -------------------------------

# Close if rclone/borg running
if pgrep "borg" || pgrep "rclone" > /dev/null 
then
    echo "$(date "+%m-%d-%Y %T") : Backup already running, exiting" 2>&1 | tee -a $LOGFILE
    exit
fi

# Check if repo exists
borg info "$BORG_REPO" | tee -a $LOGFILE
if [ $? -ne 0 ]; then
    echo "$(date "+%m-%d-%Y %T") : Repo doesn't exist at the provided location." 2>&1 | tee -a $LOGFILE
    echo "$(date "+%m-%d-%Y %T") : Run \"borg init $BORG_REPO -e none\" to create one." 2>&1 | tee -a $LOGFILE
    exit 1
fi

#Backup directories into an archive
SECONDS=0

HOSTNAME=$(hostname)
NOW=$(date +%Y-%m-%d_%H:%M)

# Create list of installed packages
echo "$(date "+%m-%d-%Y %T") : Creating list of installed packages..." 2>&1 | tee -a $LOGFILE
dpkg --get-selections | awk '{print $1}' > ~/package_list.txt

echo "$(date "+%m-%d-%Y %T") : Borg backup has started" 2>&1 | tee -a $LOGFILE
borg create                         \
    --progress                      \
    --verbose                       \
    --info                          \
    --filter AMEx                   \
    --files-cache=mtime,size        \
    --stats                         \
    --show-rc                       \
    --compression lz4               \
    --exclude-caches                \
    --exclude 'home/*/borg/'       \
    --exclude 'home/*/.cache'       \
    --exclude 'home/*/.lldb'        \
    --exclude '*/.cache'            \
    --exclude '*/Cache*'             \
    --exclude '*/cache*'             \
    --exclude 'var/tmp'             \
    --exclude 'var/run'             \
    --exclude 'var/lock'            \
    --exclude 'var/spool'           \
    --exclude 'var/lib/docker/overlay2' \
    --numeric-ids                   \
                                    \
    $BORG_REPO::"${HOSTNAME}-${NOW}"\
    /etc                            \
    /home                           \
    /root                           \
    /opt                            \
    /var                            \
    /usr/local                      \
                                    \
    >> $LOGFILE 2>&1


backup_exit=$?
if [ ${backup_exit} -eq 1 ];
then
    echo "$(date "+%m-%d-%Y %T") : Borg create completed with a warning, but we are ignoring it..." 2>&1 | tee -a $LOGFILE
    backup_exit=0
fi
# Use the `prune` subcommand to maintain 7 daily, 4 weekly and 6 monthly
# archives of THIS machine. The '{hostname}-' prefix is very important to
# limit prune's operation to this machine's archives and not apply to
# other machines' archives also:
echo "$(date "+%m-%d-%Y %T") : Borg pruning has started" 2>&1 | tee -a $LOGFILE
borg prune                          \
    --list                          \
    --glob-archives "${HOSTNAME}-"  \
    --show-rc                       \
    --keep-daily    7               \
    --keep-weekly   4               \
    --keep-monthly  6               \
    >> $LOGFILE 2>&1

prune_exit=$?
echo "$(date "+%m-%d-%Y %T") : Borg pruning has completed" 2>&1 | tee -a $LOGFILE

# actually free repo disk space by compacting segments
borg compact $BORG_REPO

# use highest exit code as global exit code
global_exit=$(( backup_exit > prune_exit ? backup_exit : prune_exit ))

# Execute if no errors
if [ ${global_exit} -eq 0 ];
then
    borgstart=$SECONDS
    echo "$(date "+%m-%d-%Y %T") : Borg backup completed in  $(($borgstart/ 3600))h:$(($borgstart% 3600/60))m:$(($borgstart% 60))s" | tee -a >> $LOGFILE 2>&1

#Reset timer
    SECONDS=0
    echo "$(date "+%m-%d-%Y %T") : Rclone Borg sync has started" >> $LOGFILE
    rclone sync $BORG_REPO $CLOUDDEST -P --stats 1s -v 2>&1 | tee -a $LOGFILE
    rclonestart=$SECONDS   
    echo "$(date "+%m-%d-%Y %T") : Rclone Borg sync completed in  $(($rclonestart/ 3600))h:$(($rclonestart% 3600/60))m:$(($rclonestart% 60))s" 2>&1 | tee -a $LOGFILE
# All other errors
else
    echo "$(date "+%m-%d-%Y %T") : Borg has errors code:" $global_exit 2>&1 | tee -a $LOGFILE
fi
exit ${global_exit}
