# Run the same read-only probes for every login. No profile or resource names
# are interpolated. Only the local system bus and the local Docker socket.
exec /usr/bin/env -i PATH=/usr/bin:/bin LC_ALL=C HOME=/nonexistent /bin/bash -s <<'RACKS'
set -o pipefail
exec 2>/dev/null
echo rr-ready
# Keep failures at the front when the list is larger than the display budget.
limited() {
    sort -k1,1n -k2,2 | awk -v n="$1" -v prefix="$2" -v budget="$3" '
        { line="rr-" prefix " " substr($0,3); bytes += length(line)+1
          if (NR <= n && bytes <= budget) print line; else cut=1 }
        END { if (cut) print "rr-cut " prefix }'
}
# Timestamp the service sample before the slower Docker query.
awk '{printf "rr-ms %.0f\n", $1 * 1000}' /proc/uptime
if ! command -v systemctl >/dev/null || ! test -d /run/systemd/system; then
    echo rr-services absent
elif timeout -k 1 4 systemctl --no-pager --all show '*.service' \
    -p Id -p ActiveState -p SubState -p Result -p MemoryCurrent -p CPUUsageNSec -p NRestarts |
    awk 'BEGIN { RS=""; FS="\n" }
        {
            delete p
            for (i=1; i<=NF; i++) {
                split($i, a, "=")
                p[a[1]]=a[2]
            }
            s=p["ActiveState"]
            if (!p["Id"] || !s) { bad=1; next }
            rank=(s=="failed" || p["SubState"]~/^auto-restart/) ? 0 : (s=="active" && p["SubState"]!="exited" ? 1 : 2)
            print rank " " p["Id"] "|" s "|" p["SubState"] "|" p["Result"] "|" p["MemoryCurrent"] "|" p["CPUUsageNSec"] "|" p["NRestarts"]
        }
        END { if (bad) exit 1 }' | limited 192 unit 36000; then
    echo rr-services ok
else
    echo rr-services unavailable
fi
docker_local() {
    timeout -k 1 4 docker --host unix:///var/run/docker.sock "$@"
}
# The same check as in sources.sh: a stop on purpose is not a failure.
starved() {
    local dead
    dead=$(docker_local ps -aq --no-trunc --filter exited=137) || return
    [[ -z $dead ]] || mapfile -t dead < <(head -n 64 <<<"$dead")
    [[ -z ${dead[0]} ]] || oom=$(docker_local container inspect \
        --format '{{if .State.OOMKilled}}{{.Id}}{{end}}' -- "${dead[@]}" | tr -d '\n')
    return 0
}
if ! command -v docker >/dev/null; then
    echo rr-docker absent
elif ! test -S /var/run/docker.sock; then
    echo rr-docker unavailable
elif ! test -w /var/run/docker.sock; then
    echo rr-docker denied
elif starved && docker_local ps -a --no-trunc --format '{{.ID}}|{{.Names}}|{{.State}}|{{.Status}}' |
    awk -F'|' -v OFS='|' -v oom="$oom" 'length($1)==64 && index(oom,$1) { sub(/^Exited \(137\)/,"OOM (137)",$4) }
        {print (($3=="dead" || $3=="restarting" || $4~/unhealthy|^OOM/ || ($4~/^Exited \([1-9]/ && $4!~/^Exited \((137|143)\)/)) ? "0 " : ($3=="running" ? "1 " : "2 ")) $0}' | limited 64 box 18000; then
    echo rr-docker ok
    if docker_local stats --no-stream --no-trunc --format '{{.ID}}|{{.CPUPerc}}|{{.MemUsage}}' |
        awk 'NR<=64 && length($0)<=150 {print "rr-usage " $0}'; then
        echo rr-metrics ok
    fi
else
    echo rr-docker unavailable
fi
echo rr-done
RACKS
