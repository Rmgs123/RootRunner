exec 2>/dev/null
cd / || exit 1
if ! test -x /usr/bin/python3; then
    printf 'rr-usage-v1\n{"measured_at":%s,"monotonic_ns":%s,"rows":[' \
        "$(date +%s)" "$(LC_ALL=C awk '{printf "%.0f", $1*1000000000}' /proc/uptime)"
    n=@COUNT@
    while test "$n" -gt 0; do
        printf '{"status":"unavailable"}'
        n=$((n-1))
        if test "$n" -gt 0; then printf ','; fi
    done
    printf ']}\nrr-end\n'
    exit
fi
exec /usr/bin/env -i PATH=/usr/bin:/bin LC_ALL=C.UTF-8 HOME=/nonexistent \
    /usr/bin/timeout -k 1 5 /usr/bin/python3 -IS - <<'USAGE'
import hashlib, json, os, pwd, re, subprocess, time

targets = json.loads(bytes.fromhex('@REQUEST@'))
keys = [(t['source']['name'],t['user'],t['source']['path']) for t in targets]
wanted = {k[:2] for k in keys}
names = {k[0] for k in keys}
samples = {k: [] for k in keys}
denied = set()

def read(path):
    with open(path,'rb') as f:
        return f.read()

def emit(rows):
    print('rr-usage-v1', json.dumps(dict(measured_at=int(time.time()),
          monotonic_ns=time.monotonic_ns(),rows=rows),separators=(',',':')), 'rr-end', sep='\n')
    raise SystemExit

def fail(status):
    emit([dict(status=status)]*len(keys))

def main():
    if not os.path.isdir('/proc/self'):
        fail('absent')
    # With invisible PIDs a missing name is not proof of an empty set.
    if os.geteuid() and any(line.split()[1]==b'/proc' and re.search(
            rb'hidepid=(?!0|off)',line.split()[3]) for line in read('/proc/mounts').splitlines()):
        fail('denied')
    mains, services = set(), set()
    if os.path.isdir('/run/systemd/system') and os.path.exists('/usr/bin/systemctl'):
        info = subprocess.check_output(['systemctl','--system','--no-pager','--all','show',
                                        '*.service','-p','Id','-p','MainPID','-p','LoadState'])
        for record in info.split(b'\n\n'):
            props = dict(line.split(b'=',1) for line in record.splitlines() if b'=' in line)
            if props.get(b'LoadState') != b'not-found':
                mains.add(props.get(b'MainPID'))
                services.add(props.get(b'Id'))
    boot = read('/proc/sys/kernel/random/boot_id')
    hz, page = os.sysconf('SC_CLK_TCK'), os.sysconf('SC_PAGE_SIZE')
    users = {}
    # Exactly one enumeration. Never open cmdline, environ, exe or smaps.
    for pid in os.listdir('/proc'):
        if not pid.isdecimal() or pid.encode() in mains:
            continue
        base = '/proc/'+pid+'/'
        try:
            comm = read(base+'comm').removesuffix(b'\n').decode('utf-8','replace')
            if comm not in names or comm.startswith('containerd-shim') or comm in (
                    'docker-proxy','rootrunner-agen') or comm.lstrip('-') in (
                    'sh','bash','dash','zsh','fish','ksh','tcsh','csh','sshd','sshd-session','login'):
                continue
            group = read(base+'cgroup')
            if re.search(rb'/(docker/|docker-|cri-containerd-)[0-9a-f]{64}([./]|$)',group,re.M):
                continue
            units = re.findall(rb'/([^/\n]+\.service)(?:/|$)',group,re.M)
            # Cron keeps the programs it started in its own group.
            if units and units[-1] in services and units[-1] not in (
                    b'cron.service',b'crond.service',b'cronie.service',b'atd.service'):
                continue
            uid = os.lstat(base+'cwd').st_uid
            if uid not in users:
                try:
                    users[uid] = pwd.getpwuid(uid).pw_name
                except KeyError:
                    users[uid] = str(uid)
            pair = (comm,users[uid])
            if pair not in wanted:
                continue
            try:
                cwd = os.readlink(base+'cwd')
            except PermissionError:
                denied.add(pair)
                continue
            key = pair+(cwd,)
            if key not in samples or cwd=='/' or cwd.endswith(' (deleted)'):
                continue
            # stat fields 14,15,22,24. comm may contain a closing parenthesis.
            stat = read(base+'stat').rsplit(b') ',1)[1].split()
            samples[key].append((int(pid),int(stat[19]),int(stat[11])+int(stat[12]),int(stat[21])))
        except (FileNotFoundError, ProcessLookupError):
            continue
    rows = []
    for key in keys:
        if key[:2] in denied:
            rows.append(dict(status='denied'))
            continue
        group = sorted(samples[key])
        generation = hashlib.sha256(boot+repr([s[:2] for s in group]).encode()).hexdigest()
        rows.append(dict(status='ok',count=len(group),generation=generation,
                         rss_bytes=sum(s[3] for s in group)*page if group else None,
                         cpu_ns=sum(s[2] for s in group)*10**9//hz if group else None))
    emit(rows)

try:
    main()
except PermissionError:
    fail('denied')
except Exception:
    fail('unavailable')
USAGE
