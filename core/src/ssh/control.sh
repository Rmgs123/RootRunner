# sh -s receives only fixed code, enums, hex strings and an optional digest.
# A truncated upload cannot reach the final invocation. Buffer the reply
# locally so a closed SSH pipe cannot interrupt the action or its checks.
control() {
trap '' HUP PIPE
exec 2>/dev/null
reply=$(/usr/bin/env -i PATH=/usr/bin:/bin LC_ALL=C HOME=/nonexistent \
    /usr/bin/setsid -w /usr/bin/timeout -k 2 18 /bin/bash -s <<'CONTROL'
set -fo pipefail
cd / || exit 1
kind='@KIND@'
action='@ACTION@'
expected='@STAMP@'

finish() { printf '%s\n' "$1"; exit 0; }
missing() {
    [[ -z $expected ]] && finish missing
    [[ -z $sent ]] && finish changed
    finish unknown
}
# A silent engine says nothing about its containers.
unreachable() {
    [[ -z $sent ]] && finish unavailable
    finish unknown
}
decode() {
    local decoded
    [[ $2 =~ ^([0-9a-f]{2})*$ ]] || finish denied
    printf -v decoded '%b' "$(printf %s "$2" | sed 's/../\\x&/g')"
    [[ ${#2} -eq 2*${#decoded} ]] || finish denied
    printf -v "$1" '%s' "$decoded"
}
decode name '@NAME@'
decode path '@PATH@'
login=$(id -un) || finish denied
user=$login route=direct
as=()
if (( EUID == 0 )); then user=root route=root; fi
elevate() {
    as=(sudo -n -- /usr/bin/env -i PATH=/usr/bin:/bin LC_ALL=C HOME=/nonexistent)
    "${as[@]}" /usr/bin/true </dev/null >/dev/null || finish needs_root
    user=root route=root
}

# One writer across logins, including aliases and overlapping groups. Use
# the existing runtime directory, never a lock file in a writable location.
if [[ -n $expected ]]; then
    exec 9</run/rootrunner || finish denied
    flock -n 9 || finish changed
fi

# Losing the agent, SSH (including socket activation), system manager,
# bus, authorization or network strands the user. Losing the engine or
# runtime also takes other rooms' containers with it. Match canonical Id,
# all Names and triggering sockets, including instantiated services.
protect() {
    local unit base
    for unit in "$@"; do
        base=${unit%.*}
        case ${base%%@*} in
            rootrunner-agent|ssh|sshd|systemd|systemd-*|dbus|dbus-broker|networking|\
            NetworkManager|network-manager|polkit|docker|containerd) finish protected ;;
        esac
    done
}

# Same directory identity as the room catalog, without stat or traversal.
directory() {
    local dir=$1 part
    local -a parts
    normalized=
    [[ -z $dir || $dir == '~' ]] && return
    [[ $dir == /* && $dir != *[[:cntrl:]]* ]] || return 1
    IFS=/ read -ra parts <<<"$dir"
    for part in "${parts[@]}"; do
        [[ -z $part || $part == . ]] && continue
        [[ $part != .. ]] || return 1
        normalized+="/$part"
    done
}

system=(systemctl --system --no-pager --no-ask-password)
# Only properties needed for the plan. No status, journal, ExecStart or Environment.
show() {
    local raw key value
    meta=()
    raw=$("${system[@]}" show --all -p "$2" -- "$1")
    [[ -n $raw ]] || finish denied
    while IFS='=' read -r key value; do
        [[ $key =~ ^[A-Za-z]+$ && ! -v meta[$key] ]] || finish unknown
        meta[$key]=$value
    done <<<"$raw"
    [[ ${meta[LoadState]} != not-found ]] || missing
    [[ ${meta[LoadState]} == loaded && -n ${meta[Id]} ]] || finish denied
}
declare -A meta
relations=Id,Names,LoadState,TriggeredBy,RequiredBy,RequisiteOf,BoundBy,ConsistsOf,PropagatesStopTo
properties=$relations,ActiveState,WorkingDirectory,FragmentPath,InvocationID,ActiveEnterTimestampMonotonic,Restart,UnitFileState,NeedDaemonReload,ExecMainStatus,Conflicts,ConflictedBy

# Follow reverse stop propagation, including indirect consumers. Wants=
# alone does not stop another unit. A stale dependency view is not a plan.
dependents() {
    local next
    local -A seen=(["$id"]=1)
    local -a queue=()
    while :; do
        for next in ${meta[RequiredBy]} ${meta[RequisiteOf]} ${meta[BoundBy]} \
                    ${meta[ConsistsOf]} ${meta[PropagatesStopTo]}; do
            [[ -z ${seen[$next]} ]] || continue
            seen[$next]=1
            queue+=("$next")
        done
        (( ${#queue[@]} )) || break
        (( ${#seen[@]} <= 128 )) || finish denied
        next=${queue[0]}
        queue=("${queue[@]:1}")
        show "$next" "$relations"
        protect "${meta[Id]}" ${meta[Names]} ${meta[TriggeredBy]}
        deps+=("${meta[Id]}")
    done
}

read_unit() {
    show "$name" "$properties"
    id=${meta[Id]}
    if [[ $action != start ]]; then
        protect "$id" ${meta[Names]} ${meta[TriggeredBy]}
    fi
    [[ $id == *.service && $name == *.service ]] || finish denied
    directory "${meta[WorkingDirectory]#[\!-]}" && [[ $normalized == "$path" ]] || missing
    [[ ${meta[NeedDaemonReload]} != yes ]] || finish changed
    if [[ $action != stop ]]; then
        protect ${meta[Conflicts]} ${meta[ConflictedBy]}
    fi
    state=${meta[ActiveState]}
    restart=${meta[Restart]:-no}
    boot=no
    [[ ${meta[UnitFileState]} == enabled ]] && boot=yes
    generation="${meta[InvocationID]}:${meta[ActiveEnterTimestampMonotonic]}"
    identity="$id:$state:$generation:${meta[FragmentPath]}:$restart:$boot"
    rows=("state $id $state - $restart")
    triggers=(${meta[TriggeredBy]})
    [[ $action == start ]] || dependents
    if (( EUID != 0 )); then
        # pkcheck without --allow-user-interaction is a read-only probe.
        read -ra stat < /proc/$$/stat || finish denied
        pkcheck --action-id org.freedesktop.systemd1.manage-units \
            --process "$$,${stat[21]},$UID" --detail unit "$id" --detail verb "$action" \
            </dev/null >/dev/null || elevate
    fi
}

check_unit() {
    show "$id" "$properties"
    [[ ${meta[Id]} == "$id" ]] || finish unknown
    local actual=${meta[ActiveState]} code=${meta[ExecMainStatus]}
    [[ $code =~ ^[0-9]+$ && $code -gt 0 && $code -lt 256 ]] || code=1
    if [[ $action == stop ]]; then
        [[ $actual == inactive ]] || finish "failed $code"
    else
        [[ $actual == active ]] || finish "failed $code"
        local current="${meta[InvocationID]}:${meta[ActiveEnterTimestampMonotonic]}"
        if [[ $action == restart && $generation == "$current" ]]; then
            finish 'failed 1'
        fi
        [[ -z $observed || $observed == "$current" ]] || finish 'failed 1'
        observed=$current
    fi
    rows=("state $id $actual - ${meta[Restart]:-no}")
}

docker=(docker --host unix:///var/run/docker.sock)
# Hex fields cannot inject lines or confuse missing labels with delimiters.
format='{{.Id}}|{{.Name}}|{{.State.Status}}|{{with index .State "Health"}}{{.Status}}{{else}}-{{end}}|{{.HostConfig.RestartPolicy.Name}}|{{.State.StartedAt}}|{{.RestartCount}}|{{.State.ExitCode}}'
for label in project service project.working_dir; do
    format+='|{{with index .Config "Labels"}}{{with index . "com.docker.compose.'"$label"'"}}{{printf "%x" .}}{{end}}{{end}}'
done

read_boxes() {
    local list id box state health restart started count code project service dir
    local -a candidates
    command -v docker >/dev/null || missing
    [[ -S /var/run/docker.sock ]] || unreachable
    [[ -w /var/run/docker.sock ]] || elevate
    if [[ $kind == compose ]]; then
        filters=(--filter "label=com.docker.compose.project=${name%/*}"
                 --filter "label=com.docker.compose.service=${name#*/}")
    else
        filters=(--filter "name=^/${name//./\\.}$")
    fi
    list=$("${as[@]}" "${docker[@]}" ps -aq --no-trunc "${filters[@]}" | sort) || unreachable
    [[ -n $list ]] || missing
    mapfile -t candidates <<<"$list"
    (( ${#candidates[@]} <= 256 )) || finish denied
    for id in "${candidates[@]}"; do
        [[ $id =~ ^[0-9a-f]{64}$ ]] || finish unknown
    done
    list=$("${as[@]}" "${docker[@]}" container inspect --format "$format" -- "${candidates[@]}") || finish changed
    local index=0
    while IFS='|' read -r id box state health restart started count code project service dir; do
        [[ $id == "${candidates[index++]}" ]] || finish unknown
        decode project "$project"
        decode service "$service"
        decode dir "$dir"
        if [[ $kind == compose ]]; then
            [[ $project == "${name%/*}" && $service == "${name#*/}" ]] || finish changed
            directory "$dir" && [[ $normalized == "$path" ]] || continue
        else
            [[ $box == "/$name" && ( -z $project || -z $service ) ]] || missing
        fi
        ids+=("$id")
        rows+=("state $id $state $health ${restart:-no}")
        identity+="$id:$state:$started:$count:$restart;"
        before[$id]=$started
    done <<<"$list"
    (( index == ${#candidates[@]} )) || finish unknown
    (( ${#ids[@]} )) || missing
}

check_boxes() {
    local list id box state health restart started count code rest
    list=$("${as[@]}" "${docker[@]}" container inspect --format "$format" -- "${ids[@]}") || finish unknown
    rows=()
    while IFS='|' read -r id box state health restart started count code rest; do
        [[ $id == "${ids[${#rows[@]}]}" ]] || finish unknown
        if [[ $action == stop ]]; then
            [[ $state == exited || $state == created ]] || finish 'failed 1'
        else
            [[ $code =~ ^[0-9]+$ && $code -gt 0 && $code -lt 256 ]] || code=1
            [[ $state == running ]] || finish "failed $code"
            if [[ $action == restart && $started == "${before[$id]}" ]]; then
                finish 'failed 1'
            fi
            [[ -z ${observations[$id]} || ${observations[$id]} == "$started:$count" ]] || finish 'failed 1'
            observations[$id]="$started:$count"
        fi
        rows+=("state $id $state $health ${restart:-no}")
    done <<<"$list"
    (( ${#rows[@]} == ${#ids[@]} )) || finish unknown
}

declare -A before observations
deps=() triggers=() rows=() ids=()
boot=- identity=
if [[ $kind == unit ]]; then read_unit; else read_boxes; fi
# Include generation and the scope of warnings so a stale second restart
# cannot follow a successful first one. Health alone may change freely.
deps_text=$(printf '%s\n' "${deps[@]}" | sort -u | paste -sd ' ')
trigger_text=$(printf '%s\n' "${triggers[@]}" | sort -u | paste -sd ' ')
stamp=$(printf '%s\0' "$kind" "$name" "$path" "$action" "$login" "$user" "$route" \
    "$identity" "$deps_text" "$trigger_text" | sha256sum) || finish unknown
stamp=${stamp%% *}
if [[ -z $expected ]]; then
    printf 'plan %s %s %s %s %s\ndependents%s\ntriggers%s\n' "$login" "$user" \
        "$route" "$boot" "$stamp" "${deps_text:+ $deps_text}" "${trigger_text:+ $trigger_text}"
else
    [[ $stamp == "$expected" ]] || finish changed
    if [[ $kind == unit ]]; then
        command=("${system[@]}" --job-mode=fail "$action" -- "$id")
    else
        command=("${docker[@]}" container "$action" -- "${ids[@]}")
    fi
    sent=1
    "${as[@]}" "${command[@]}" </dev/null >/dev/null || finish "failed $?"
    # Check twice. An automatic restart must not hide an immediate crash.
    if [[ $action != stop ]]; then
        if [[ $kind == unit ]]; then check_unit; else check_boxes; fi
    fi
    sleep 1 || finish unknown
    if [[ $kind == unit ]]; then check_unit; else check_boxes; fi
    printf 'done\n'
fi
printf '%s\n' "${rows[@]}"
CONTROL
)
case $? in
    0) ;;
    124|137) reply=timeout ;;
    *) reply=unknown ;;
esac
printf 'rr-control-v1\n%s\nrr-end\n' "$reply"
}
control
