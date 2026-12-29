# RootRunner server package. Sent to `sh -s` as root by the desktop client,
# which appends one call as the last line. A script cut short by a lost
# connection therefore does nothing, and a started one finishes or undoes its
# work without the client.
set -u
PATH=/usr/sbin:/usr/bin:/sbin:/bin
LC_ALL=C
export PATH LC_ALL
umask 022

PROGRAM=/opt/rootrunner
AGENT=$PROGRAM/rootrunner-agent
DATA=/var/lib/rootrunner
ACCOUNT=rootrunner-agent
SERVICE=rootrunner-agent.service
UNIT=/etc/systemd/system/$SERVICE
DROPIN=/etc/ssh/sshd_config.d/60-rootrunner.conf
SUBSYSTEM="rootrunner-v1 $AGENT bridge /run/rootrunner"
OWNER='# Managed by RootRunner'

connection=${1:-}
stage= upload=
sshd_touched= sshd_reloaded= service_touched= member_added= account_created=
had_dropin= had_unit= had_program= world= was_active= was_enabled=

say() { printf '\nrr-%s\n' "$*" >&3 || :; }

fail() {
    trap '' INT TERM
    undo
    say "error $1"
    exit 1
}

begin() {
    exec 3>&1 >/dev/null 2>&1 </dev/null
    trap '' HUP PIPE
    trap 'fail interrupted' INT TERM
    say ready
    [ "$(id -u)" = 0 ] || fail needs_root
    [ -d /opt ] && [ ! -L "$PROGRAM" ] && [ ! -L "$DATA" ] && [ ! -L "$DROPIN" ] && [ ! -L "$UNIT" ] || fail occupied
    exec 9</opt
    flock -n 9 || fail busy
    rm -rf /opt/.rootrunner-??????
}

supported() {
    [ "$(uname -m)" = x86_64 ] && [ -d /run/systemd/system ] || return 1
    case $(. /etc/os-release && echo "${ID:-} ${VERSION_ID:-}") in
        'ubuntu 22.04' | 'ubuntu 24.04' | 'ubuntu 26.04') ;;
        *) return 1 ;;
    esac
    # The running sshd must be the packaged one, or a reload would miss it.
    systemctl is-active --quiet ssh.service || systemctl is-active --quiet ssh.socket
}

free_kib() { df -Pk -- "$1" | awk 'NR==2 {print $4}'; }

# --- sshd -------------------------------------------------------------------

sshd_valid() {
    [ -d /run/sshd ] || mkdir -m 0755 /run/sshd
    sshd -t
}

sshd_has_subsystem() {
    sshd -T -C user=root,host=localhost,addr=127.0.0.1,laddr=127.0.0.1,lport=22 |
        sed 's/ *$//' | grep -qxF "subsystem $SUBSYSTEM"
}

# Does a new connection to the address this user came through get an answer?
# Several tries: sshd drops some connections on purpose while under attack.
sshd_answers() {
    set -- $connection
    for try in 1 2 3 4 5; do
        ssh-keyscan -T 3 -p "$4" "$3" | grep -q . && return 0
        sleep 1
    done
    return 1
}

# Only a reload: open sessions keep running. With socket activation and no
# running service the next connection reads the new settings by itself.
sshd_reload() {
    if systemctl is-active --quiet ssh.service; then
        systemctl reload ssh.service || return 1
        sleep 1
        systemctl is-active --quiet ssh.service || return 1
    else
        systemctl is-active --quiet ssh.socket || return 1
    fi
    [ -z "$probe" ] || sshd_answers
}

probe=
remember_sshd() {
    sshd_valid || fail sshd_config
    set -- $connection
    if [ $# = 4 ] && command -v ssh-keyscan && sshd_answers; then
        probe=1
    fi
}

# --- undo -------------------------------------------------------------------

undo() {
    if [ -n "$sshd_touched" ]; then
        if [ -n "$had_dropin" ]; then
            cp -p "$stage/dropin" "$DROPIN"
        else
            rm -f "$DROPIN"
        fi
        if [ -n "$sshd_reloaded" ] && sshd_valid; then
            sshd_reload || systemctl start ssh.service
        fi
    fi
    [ -z "$service_touched" ] || undo_service
    [ -z "$stage" ] || rm -rf "$stage"
    [ -z "$upload" ] || rm -rf "$upload"
}

undo_service() {
    systemctl stop "$SERVICE"
    [ -n "$was_enabled" ] || systemctl disable "$SERVICE"
    if [ -n "$had_unit" ]; then cp -p "$stage/unit.old" "$UNIT"; else rm -f "$UNIT"; fi
    systemctl daemon-reload
    if [ -z "$had_program" ]; then
        rm -rf "$PROGRAM"
    elif [ -f "$stage/agent.old" ]; then
        mv -f "$stage/agent.old" "$AGENT"
    else
        rm -f "$AGENT"
    fi
    # Without a finished copy the world has not been touched yet.
    case $world in
        copied)
            rm -f "$DATA/world.db" "$DATA/world.db-journal" "$DATA/world.db-wal" \
                "$DATA/world.db-shm" "$DATA/access.json" "$DATA/access.new"
            cp -a "$stage/data/." "$DATA/"
            ;;
        new) rm -rf "$DATA" ;;
    esac
    [ -z "$member_added" ] || gpasswd -d "$member_added" "$ACCOUNT"
    if [ -n "$account_created" ]; then
        delete_account
    fi
    [ -z "$was_active" ] || systemctl start "$SERVICE"
    systemctl reset-failed "$SERVICE"
}

# --- parts ------------------------------------------------------------------

account_is_ours() {
    case $(getent passwd "$ACCOUNT") in
        *:"$DATA":/usr/sbin/nologin) ;;
        *) return 1 ;;
    esac
}

# The home directory is the world. userdel must never be asked to remove it.
delete_account() {
    userdel "$ACCOUNT"
    ! getent group "$ACCOUNT" || groupdel "$ACCOUNT"
    # The next account with this number must not inherit the files.
    [ ! -d "$DATA" ] || chown -hR root:root "$DATA"
}

as_agent() {
    (umask 077 && setpriv --reuid="$ACCOUNT" --regid="$ACCOUNT" --clear-groups "$@")
}

as_member() {
    setpriv --reuid="$uid" --regid="$gid" --init-groups "$@"
}

fetch() { # url file
    if command -v curl; then
        timeout 300 curl --fail --silent --location --proto =https --proto-redir =https \
            --connect-timeout 20 --max-filesize 67108864 --output "$2" -- "$1"
    elif command -v wget; then
        # wget may follow a redirect to plain HTTP. The checksum decides anyway.
        timeout 300 wget --quiet --tries=2 --timeout=20 --output-document="$2" -- "$1"
    else
        return 1
    fi
}

write_unit() {
    cat >"$1" <<'UNIT'
# Managed by RootRunner. Put your changes into a drop-in: systemctl edit rootrunner-agent
[Unit]
Description=RootRunner agent, the shared world of this server
Documentation=https://github.com/Rmgs123/RootRunner
After=local-fs.target

[Service]
ExecStart=/opt/rootrunner/rootrunner-agent serve /var/lib/rootrunner /run/rootrunner
ExecReload=/bin/kill -HUP $MAINPID
User=rootrunner-agent
Group=rootrunner-agent
Restart=on-failure
RestartSec=2
TimeoutStopSec=10
UMask=0077
StateDirectory=rootrunner
StateDirectoryMode=0700
RuntimeDirectory=rootrunner
RuntimeDirectoryMode=0750

MemoryMax=256M
TasksMax=64
# No PrivateUsers: the agent needs the real user IDs of the socket's callers.
CapabilityBoundingSet=
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
ProtectClock=yes
ProtectControlGroups=yes
ProtectKernelLogs=yes
ProtectKernelModules=yes
ProtectKernelTunables=yes
RestrictAddressFamilies=AF_UNIX
RestrictNamespaces=yes
RestrictRealtime=yes
RestrictSUIDSGID=yes
LockPersonality=yes
MemoryDenyWriteExecute=yes
SystemCallArchitectures=native
SystemCallFilter=@system-service

[Install]
WantedBy=multi-user.target
UNIT
}

# --- people -----------------------------------------------------------------

# Everything below needs a working service: it applies the new list at once.
people_ready() {
    [ -e "$DATA/access.json" ] && account_is_ours && systemctl is-active --quiet "$SERVICE" || fail service
}

# Somebody who can log in: root and ordinary accounts with a real shell.
can_log_in() { # UID shell
    case $2 in
        */nologin | */false | '') return 1 ;;
    esac
    [ "$1" = 0 ] || { [ "$1" -ge 1000 ] && [ "$1" -lt 65534 ]; }
}

in_group() { # name
    id -nG -- "$1" | tr ' ' '\n' | grep -qxF "$ACCOUNT"
}

member_of() { # UID, sets member
    member=$(getent passwd "$1" | cut -d: -f1)
    case $member in
        '' | -* | *[!A-Za-z0-9_.-]*) return 1 ;;
    esac
}

apply_access() {
    systemctl reload "$SERVICE" && sleep 1 && systemctl is-active --quiet "$SERVICE"
}

# --- commands ---------------------------------------------------------------

rr_install() { # release|local, URL or upload directory, SHA-256, version, previous version
    begin
    [ "$1" = release ] || upload=$2
    say step check
    supported || fail unsupported_system
    if getent passwd "$ACCOUNT"; then
        account_is_ours || fail occupied
    fi
    [ ! -e "$DROPIN" ] || grep -qF "$OWNER" "$DROPIN" || fail occupied
    needed=65536
    if [ -d "$DATA" ]; then
        needed=$((needed + $(du -sk -- "$DATA" | cut -f1)))
    fi
    for place in /opt /var/lib; do
        [ "$(free_kib $place)" -ge "$needed" ] || fail no_space
    done
    remember_sshd
    uid=${SUDO_UID:-0}
    member=$(getent passwd "$uid" | cut -d: -f1)
    gid=$(getent passwd "$uid" | cut -d: -f4)
    [ -n "$member" ] && [ -n "$gid" ] || fail failed

    # Another installer may have finished between the SSH probe and flock.
    # Read as the original login, never execute a pre-existing file as sudo.
    [ ! -L "$AGENT" ] || fail occupied
    installed=
    if [ -f "$AGENT" ] && [ -x "$AGENT" ]; then
        installed=$(as_member timeout 5 "$AGENT" version) || installed=
    fi
    [ "$installed" = "$5" ] || fail busy

    # On the same file system as the program, for an atomic replacement.
    stage=$(mktemp -d /opt/.rootrunner-XXXXXX) || fail failed
    if [ "$1" = release ]; then
        say step download
        fetch "$2" "$stage/agent" || fail download
    else
        [ -f "$2/agent" ] && [ ! -L "$2/agent" ] && cp -- "$2/agent" "$stage/agent" || fail upload
        rm -rf "$upload"
        upload=
    fi
    [ "$(sha256sum <"$stage/agent" | cut -d' ' -f1)" = "$3" ] || fail checksum
    chown root:root "$stage/agent" && chmod 0755 "$stage/agent" || fail failed
    [ "$(timeout 10 "$stage/agent" version)" = "$4" ] || fail wrong_version

    say step install
    if [ -e "$DROPIN" ]; then
        had_dropin=1
        cp -p "$DROPIN" "$stage/dropin" || fail failed
    fi
    sshd_touched=1
    printf '%s. Removing the package from RootRunner removes this file.\nSubsystem %s\n' \
        "$OWNER" "$SUBSYSTEM" >"$DROPIN" || fail sshd_config
    chmod 0644 "$DROPIN"
    sshd_valid && sshd_has_subsystem || fail sshd_config

    ! systemctl is-active --quiet "$SERVICE" || was_active=1
    ! systemctl is-enabled --quiet "$SERVICE" || was_enabled=1
    if [ -e "$UNIT" ]; then
        had_unit=1
        cp -p "$UNIT" "$stage/unit.old" || fail failed
    fi
    if [ -e "$PROGRAM" ]; then
        had_program=1
        [ ! -e "$AGENT" ] || cp -p "$AGENT" "$stage/agent.old" || fail failed
    fi
    service_touched=1
    # Stop first: a new release may convert the world to a format that the old
    # one cannot read, so undoing an upgrade needs a consistent copy.
    [ -z "$was_active" ] || systemctl stop "$SERVICE" || fail service
    if [ -e "$DATA" ]; then
        mkdir -m 0700 "$stage/data" || fail failed
        chown --reference="$DATA" "$stage/data" || fail failed
        chmod --reference="$DATA" "$stage/data" || fail failed
        for name in world.db world.db-journal world.db-wal world.db-shm access.json; do
            [ ! -e "$DATA/$name" ] || cp -a "$DATA/$name" "$stage/data/" || fail failed
        done
        world=copied
    else
        world=new
    fi

    if ! getent passwd "$ACCOUNT"; then
        account_created=1
        getent group "$ACCOUNT" || groupadd --system "$ACCOUNT" || fail failed
        useradd --system --gid "$ACCOUNT" --home-dir "$DATA" --no-create-home \
            --shell /usr/sbin/nologin "$ACCOUNT" || fail failed
    fi
    # Root opens the socket anyway. Everybody else needs the group.
    if [ "$uid" != 0 ] && ! id -nG "$member" | tr ' ' '\n' | grep -qxF "$ACCOUNT"; then
        usermod -aG "$ACCOUNT" "$member" || fail failed
        member_added=$member
    fi
    install -d -o "$ACCOUNT" -g "$ACCOUNT" -m 0700 "$DATA" || fail failed
    chown -hR "$ACCOUNT:$ACCOUNT" "$DATA" || fail failed
    install -d -o root -g root -m 0755 "$PROGRAM" || fail failed
    mv -f "$stage/agent" "$AGENT" || fail failed
    [ -e "$DATA/world.db" ] || as_agent "$AGENT" init "$DATA" || fail service
    as_agent "$AGENT" grant "$DATA" "$uid" || fail service
    # Reinstalling after removal recreates the group; restore members listed in access.json.
    if [ -n "$account_created" ] && [ "$world" = copied ] && [ -f "$DATA/access.json" ]; then
        as_agent "$AGENT" access "$DATA" >"$stage/access" || fail service
        while read -r a_uid a_role; do
            [ "$a_uid" != 0 ] || continue
            if member_of "$a_uid" && can_log_in "$a_uid" "$(getent passwd "$a_uid" | cut -d: -f7)"; then
                in_group "$member" || usermod -aG "$ACCOUNT" "$member" || fail failed
            fi
        done <"$stage/access"
    fi
    write_unit "$UNIT" && chmod 0644 "$UNIT" && systemctl daemon-reload || fail service

    say step start
    systemctl enable "$SERVICE" && systemctl restart "$SERVICE" || fail service
    started=
    for try in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        if as_member "$AGENT" status; then
            started=1
            break
        fi
        sleep 0.5
    done
    [ -n "$started" ] || fail service

    say step verify
    sshd_reloaded=1
    sshd_reload || fail sshd_config
    systemctl is-active --quiet "$SERVICE" || fail service

    trap '' INT TERM
    rm -rf "$stage"
    [ -z "$upload" ] || rm -rf "$upload"
    say 'done'
    exit 0
}

rr_remove() {
    begin
    say step remove
    if [ -e "$DROPIN" ]; then
        grep -qF "$OWNER" "$DROPIN" || fail occupied
        remember_sshd
        stage=$(mktemp -d /opt/.rootrunner-XXXXXX) || fail failed
        cp -p "$DROPIN" "$stage/dropin" || fail failed
        had_dropin=1
        sshd_touched=1
        rm -f "$DROPIN" && sshd_valid || fail sshd_config
        sshd_reloaded=1
        sshd_reload || fail sshd_config
        sshd_touched=
    fi
    # From here every part is safe to repeat, so a failure is not undone.
    if [ -e "$UNIT" ]; then
        systemctl disable --now "$SERVICE" || fail service
        rm -f "$UNIT"
        systemctl daemon-reload
        systemctl reset-failed "$SERVICE"
    fi
    if account_is_ours; then
        delete_account
        ! getent passwd "$ACCOUNT" || fail failed
    fi
    # The client takes this directory for an installed agent: it goes last.
    rm -rf "$PROGRAM" || fail failed
    [ -z "$stage" ] || rm -rf "$stage"
    say 'done'
    exit 0
}

# One line per account: UID, editor, viewer or none, name.
rr_people() {
    begin
    people_ready
    say "you ${SUDO_UID:-0}"
    stage=$(mktemp -d /opt/.rootrunner-XXXXXX) || fail failed
    as_agent "$AGENT" access "$DATA" >"$stage/access" || fail service
    getent passwd >"$stage/accounts"
    while IFS=: read -r member password uid gid about home shell; do
        role=$(awk -v uid="$uid" '$1 == uid {print $2}' "$stage/access")
        [ -n "$role" ] || can_log_in "$uid" "$shell" || continue
        member_of "$uid" || continue
        # Listed but not in the group, or the reverse, does not open the world.
        [ "$uid" = 0 ] || in_group "$member" || role=
        say "person $uid ${role:-none} $member"
    done <"$stage/accounts"
    # Deleted accounts keep their line until somebody takes it away.
    while read -r uid role; do
        cut -d: -f3 "$stage/accounts" | grep -qxF "$uid" || say "person $uid $role"
    done <"$stage/access"
    rm -rf "$stage"
    say 'done'
    exit 0
}

rr_invite() { # UID, editor or viewer
    begin
    people_ready
    uid=$1
    member_of "$uid" && can_log_in "$uid" "$(getent passwd "$uid" | cut -d: -f7)" || fail no_account
    [ "$uid" != "${SUDO_UID:-0}" ] || fail yourself
    trap '' INT TERM
    added=
    if [ "$uid" != 0 ] && ! in_group "$member"; then
        usermod -aG "$ACCOUNT" "$member" || fail failed
        added=1
    fi
    set -- "$uid" $([ "$2" = viewer ] && echo viewer)
    if ! as_agent "$AGENT" grant "$DATA" "$@"; then
        [ -z "$added" ] || gpasswd -d "$member" "$ACCOUNT"
        fail service
    fi
    apply_access || fail service
    say 'done'
    exit 0
}

rr_dismiss() { # UID
    begin
    people_ready
    uid=$1
    [ "$uid" != "${SUDO_UID:-0}" ] || fail yourself
    trap '' INT TERM
    # The list first: it closes the world for open connections at once.
    as_agent "$AGENT" revoke "$DATA" "$uid" && apply_access || fail service
    if [ "$uid" != 0 ] && member_of "$uid" && in_group "$member"; then
        gpasswd -d "$member" "$ACCOUNT" || fail failed
    fi
    say 'done'
    exit 0
}
