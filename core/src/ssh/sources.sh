# Fixed probes. Do not inherit Docker contexts, systemd overrides or a pager.
exec /usr/bin/env -i PATH=/usr/bin:/bin LC_ALL=C HOME=/nonexistent /bin/bash -s <<'CATALOG'
exec 2>/dev/null
set -o pipefail
cd / || exit 1
echo rr-ready
date '+rr-time %s'

# Independent budgets below the channel's 64 KiB, including prefixes and LF.
limited() {
    awk -v tag="$1" -v limit="$2" -v budget="$3" '
        { line="rr-" tag " " $0
          if (!length($0) || n >= limit || length(line)+1 > budget) { cut=1; next }
          print line; budget-=length(line)+1; n++ }
        END { if (cut) print "rr-cut " tag }'
}
docker_local() {
    timeout -k 1 4 docker --host unix:///var/run/docker.sock "$@"
}
# A container that ignores SIGTERM also ends with 137 when it is stopped on
# purpose. Only Docker knows which ones ran out of memory.
starved() {
    local dead
    dead=$(docker_local ps -aq --no-trunc --filter exited=137) || return
    [[ -z $dead ]] || mapfile -t dead < <(head -n 64 <<<"$dead")
    [[ -z ${dead[0]} ]] || oom=$(docker_local container inspect \
        --format '{{if .State.OOMKilled}}{{.Id}}{{end}}' -- "${dead[@]}" | tr -d '\n')
    return 0
}
# Only these fields. JSON quoting prevents labels containing newlines or
# separators from creating records or terminating the whole SSH exchange.
if ! command -v docker >/dev/null; then
    echo rr-docker absent
elif ! test -S /var/run/docker.sock; then
    echo rr-docker unavailable
elif ! test -w /var/run/docker.sock; then
    echo rr-docker denied
elif starved && docker_local ps -a --no-trunc \
    --format '[{{json .ID}},{{json .Names}},{{json .State}},{{json .Status}},{{json (.Label "com.docker.compose.project")}},{{json (.Label "com.docker.compose.service")}},{{json (.Label "com.docker.compose.project.working_dir")}}]' |
    awk -v oom="$oom" 'length($0)>66 && index(oom,substr($0,3,64)) { sub(/"Exited \(137\)/,"\"OOM (137)") } 1' |
    limited box 64 20000; then
    echo rr-docker ok
else
    echo rr-docker unavailable
fi

if ! command -v systemctl >/dev/null || ! test -d /run/systemd/system; then
    echo rr-units absent
elif ! test -x /run/systemd/system ||
     { test -S /run/dbus/system_bus_socket && ! test -w /run/dbus/system_bus_socket; }; then
    echo rr-units denied
# Named units come first: a stopped one that nothing wants is not loaded and
# the pattern alone would lose it. Names are checked by the client.
elif timeout -k 1 4 systemctl --system --no-pager --all show @UNITS@ '*.service' \
    -p Id -p LoadState -p ActiveState -p SubState -p Result -p User -p WorkingDirectory -p MainPID -p FragmentPath |
    awk 'BEGIN { RS=""; FS="\n"; OFS="\t" }
        {
            delete p
            for (i=1; i<=NF; i++) {
                k=index($i,"=")
                if (!k || $i ~ /[[:cntrl:]]/) { print ""; next }
                p[substr($i,1,k-1)]=substr($i,k+1)
            }
            if (p["LoadState"]=="not-found" || seen[p["Id"]]++) next
            # Set up here by hand, unlike the units of packages and snaps.
            own=p["FragmentPath"] ~ /^\/(etc|usr\/local\/lib)\/systemd\/system\// && p["FragmentPath"] !~ /\/snap[.-]/
            print p["Id"],p["ActiveState"],p["SubState"],p["Result"],p["User"],p["WorkingDirectory"],p["MainPID"],own
        }' | limited unit 192 23000; then
    echo rr-units ok
else
    echo rr-units unavailable
fi

if ! test -d /proc/self; then
    echo rr-processes absent
elif ! test -r /proc || ! test -x /proc; then
    echo rr-processes denied
elif timeout -k 1 4 /bin/bash -s <<'PROCESSES' | limited proc 256 18000
# One find for all PIDs. -lname only matches links the login can resolve.
# The cwd link owner is the process user. Never print raw cgroup paths.
test -L /proc/self/cwd && command -v find >/dev/null || exit 1
# An interpreter says little about the program. Take the file name of its
# script and nothing else: arguments may hold secrets.
script_of() {
    local arg args
    script=-
    mapfile -d '' -t -n 24 args < "$1/cmdline"
    case ${args[0]##*/} in python*|node|nodejs|ruby*|perl*|php*|java|bun|deno) ;; *) return;; esac
    for arg in "${args[@]:1}"; do
        case $arg in -c|-e|-r|--eval) return;; -*) continue;; esac
        arg=${arg##*/}
        if [[ $arg =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,59}\.(py|js|mjs|cjs|ts|rb|pl|php|jar)$ ]]; then
            script=$arg
            return
        fi
    done
}
# Races with exiting PIDs and unreadable links are expected. Require find
# to reach our own final link even when there are no visible applications.
while IFS= read -r -d '' dir; do
    [[ $dir != done ]] || exit 0
    IFS= read -r -d '' user && IFS= read -r -d '' cwd || exit 1
    # comm has a single kernel-supplied LF after the possibly hostile name.
    test -r "$dir/comm" || continue
    IFS= read -r -d '' comm < "$dir/comm"
    comm=${comm%$'\n'}
    [[ -n $comm && -n $cwd && $cwd != *' (deleted)' ]] || continue
    # These supervise containers, but live outside their cgroups.
    case $comm in containerd-shim*|docker-proxy|rootrunner-agen) continue;; esac
    if [[ $comm$user$cwd == *[[:cntrl:]]* ]]; then echo; continue; fi
    unit=-
    while IFS= read -r group; do
        if [[ $group =~ /(docker/|docker-|cri-containerd-)[0-9a-f]{64}([./]|$) ]]; then
            continue 2
        fi
        if [[ $group =~ /([^/]+\.service)(/|$) ]]; then unit=${BASH_REMATCH[1]}; fi
    done < "$dir/cgroup"
    [[ $unit != *[[:cntrl:]]* ]] || continue
    script_of "$dir"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$comm" "$user" "$cwd" "$unit" "${dir##*/}" "$script"
done < <(find /proc/[0-9]*/cwd /proc/self/cwd -maxdepth 0 \
    -path /proc/self/cwd -printf 'done\0' -o -lname '/*' ! -lname / -printf '%h\0%u\0%l\0')
exit 1
PROCESSES
then
    echo rr-processes ok
else
    echo rr-processes unavailable
fi
echo rr-done
CATALOG
