# Input is hex JSON in a quoted here-document, never shell arguments.
exec 2>/dev/null
cd / || exit 1
if ! test -x /usr/bin/python3; then
    printf 'rr-journal-v1\n{"status":"unavailable","measured_at":%s,"skipped":false,"changed":false,"more":false,"cursor":null,"edge":null,"lines":[]}\nrr-end\n' "$(date +%s)"
    exit
fi
exec /usr/bin/env -i PATH=/usr/bin:/bin LC_ALL=C.UTF-8 HOME=/nonexistent \
    /usr/bin/timeout -k 1 9 /usr/bin/python3 -IS - <<'JOURNAL'
import collections, datetime, json, os, re, stat, subprocess, threading, time

source, limit, cursor, edge = json.loads(bytes.fromhex('@REQUEST@'))
kind, name = source['kind'], source['name']
previous = json.loads(cursor) if cursor else {}
# The oldest line already shown. Only lines before it are wanted then.
edge = json.loads(edge) if edge else None
marks = {}
rows = []
skipped = changed = more = False
# Docker finds old lines only by walking back from the newest one.
DEEPEST = 25600

def encode(value):
    return json.dumps(value, ensure_ascii=False, separators=(',', ':'))

def finish(status):
    ok = status == 'ok'
    body = dict(status=status, measured_at=int(time.time()), skipped=ok and skipped,
                changed=ok and changed, more=ok and more,
                cursor=encode(marks) if ok and edge is None else None, edge=None, lines=[])
    # Reserve space for the envelope and the edge, keep the newest complete records.
    budget = 128*1024 - len(encode(body).encode()) - 2048
    if ok:
        for _, line, _ in reversed(rows):
            budget -= len(encode(line).encode()) + 1
            if budget < 0:
                body['more'] = True
                body['skipped'] = skipped or edge is None
                break
            body['lines'].append(line)
        if body['lines']:
            body['edge'] = encode(border(rows[-len(body['lines']):]))
        body['lines'].reverse()
    print('rr-journal-v1', encode(body), 'rr-end', sep='\n')
    raise SystemExit

def border(shown):
    if kind in ('unit','process'):
        return shown[0][2]
    # Lines of one nanosecond may be split between two answers: count them.
    at = shown[0][2][1]
    count = collections.Counter(edge['n'] if edge and edge['at'] == at else {})
    count.update(place[0] for _, _, place in shown if place[1] == at)
    return dict(at=at, n=count)

def append(ns, stream, replica, text, place):
    # Bound even invalid UTF-8 before JSON escaping. Rust also enforces
    # the final 2 KiB bound after decoding and sanitizing.
    raw = text.encode() if isinstance(text, str) else bytes(text)
    text = raw[:2048].decode('utf-8', 'replace')
    rows.append((ns, dict(time_us=ns//1000, stream=stream, replica=replica,
                          text=text, truncated=len(raw)>2048), place))

def run(*args):
    return subprocess.run(args, stdin=subprocess.DEVNULL, capture_output=True)

def unit():
    global skipped
    if not os.path.exists('/usr/bin/journalctl') or not os.path.exists('/run/systemd/journal/socket'):
        finish('absent')
    state = run('systemctl','--system','--no-pager','show','-p','LoadState','--value','--',name)
    if state.stdout.strip() == b'not-found':
        finish('missing')
    if state.returncode or not state.stdout.strip():
        finish('denied')
    # Never use -q. journalctl can return success with partial results
    # and only a warning on stderr. Discard the whole snapshot in that case.
    p = run('journalctl','--system','--no-pager','--all','-o','json',
            '--output-fields=MESSAGE,PRIORITY','--unit='+name,
            *(['-n',str(limit+2),'--reverse','--cursor='+edge] if edge else ['-n',str(limit+1)]))
    if p.stderr or p.returncode:
        if b'Permission denied' in p.stderr or b'not seeing' in p.stderr or b'insufficient' in p.stderr:
            finish('denied')
        finish('unavailable')
    entries = [json.loads(line) for line in p.stdout.splitlines()]
    if edge:
        # The edge itself comes first. Without it the older part is gone too.
        if entries and entries[0]['__CURSOR'] == edge:
            entries = entries[:0:-1]
        else:
            entries, skipped = [], True
    old = previous.get('unit')
    marks['unit'] = entries[-1]['__CURSOR'] if entries else ''
    if old:
        # Seek by exact identity, not time. A missing boundary (vacuum,
        # reboot, or a busy source) explicitly invalidates continuity.
        for i, entry in enumerate(entries):
            if entry['__CURSOR'] == old:
                entries = entries[i+1:]
                break
        else:
            skipped = True
    for entry in entries:
        msg = entry.get('MESSAGE','')
        append(int(entry['__REALTIME_TIMESTAMP'])*1000, entry.get('PRIORITY','6'), None, msg, entry['__CURSOR'])

def docker(*args):
    p = run('docker','--host','unix:///var/run/docker.sock',*args)
    if p.returncode:
        if b'permission denied' in p.stderr.lower() or b'forbidden' in p.stderr.lower():
            finish('denied')
        if b'no such container' in p.stderr.lower():
            finish('missing')
        finish('unavailable')
    return p

def split(raw):
    stamp, sep, msg = raw.partition(b' ')
    if not sep or not re.fullmatch(rb'\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{9}Z',stamp):
        finish('unavailable')
    return stamp.decode(), msg

def look(ident, tail, keep):
    # Only the wanted end of each stream stays in memory, whatever Docker sends.
    # --until would hide where the log begins, so newer lines are dropped here.
    until = edge['at'].encode()
    p = subprocess.Popen(['docker','--host','unix:///var/run/docker.sock','logs','--timestamps',
                          '--tail',str(tail),ident],
                         stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    heads, ends = {}, {}
    def drain(stream, pipe):
        last = ends[stream] = collections.deque(maxlen=keep)
        whole = True
        for raw in iter(lambda: pipe.readline(4096), b''):
            if whole and raw != b'\n':
                heads.setdefault(stream, raw)
                if raw[:30] <= until:
                    last.append(raw.rstrip(b'\n'))
            whole = raw.endswith(b'\n')
    other = threading.Thread(target=drain, args=('stderr',p.stderr), daemon=True)
    other.start()
    drain('stdout', p.stdout)
    other.join()
    if p.wait():
        finish('unavailable')
    entries = [(stamp, stream, msg) for stream in ('stdout','stderr')
               for stamp, msg in map(split, ends[stream])]
    entries.sort(key=lambda e: e[0])
    return min((split(raw)[0] for raw in heads.values()), default=None), entries

def earlier(ident):
    global more, skipped
    at, seen = edge['at'], edge['n'].get(ident,0)
    if docker('inspect','--format','{{.Created}}',ident).stdout.decode()[:19] > at[:19]:
        return []
    # The same oldest line in a longer tail is the beginning of the log.
    tail, first = 2*limit, None
    while True:
        head, entries = look(ident, tail, limit+1+seen)
        reached = head is None or head == first
        if seen and reached and (head is None or head > at):
            skipped = True
            return []
        same = [e for e in entries if e[0] == at]
        entries = [e for e in entries if e[0] < at] + same[:max(len(same)-seen,0)]
        if len(entries) > limit or reached:
            return entries
        if tail >= DEEPEST:
            if entries:
                more = True
            else:
                skipped = True
            return entries
        tail, first = tail*4, head

def boxes():
    global changed, skipped
    sock = '/var/run/docker.sock'
    if not os.path.exists('/usr/bin/docker') or not os.path.exists(sock):
        finish('absent')
    if not os.access(sock,os.W_OK):
        finish('denied')
    fmt = '[{{json .ID}},{{json .Names}},{{json (.Label "com.docker.compose.project")}},{{json (.Label "com.docker.compose.service")}},{{json (.Label "com.docker.compose.project.working_dir")}}]'
    filters = ['--filter','name=^/'+re.escape(name)+'$'] if kind == 'container' else [
        '--filter','label=com.docker.compose.project='+name.split('/')[0],
        '--filter','label=com.docker.compose.service='+name.split('/')[1]]
    found = {}
    for raw in docker('ps','-a','--no-trunc','--format',fmt,*filters).stdout.splitlines():
        ident, replica, project, service, path = json.loads(raw)
        if kind == 'container':
            if replica != name:
                continue
        else:
            if not path.startswith('/') or '..' in path.split('/'):
                continue
            directory = '/'+'/'.join(p for p in path.split('/') if p not in ('','.'))
            if [project,service] != name.split('/') or directory != source['path']:
                continue
        if not re.fullmatch('[a-f0-9]{64}',ident):
            finish('unavailable')
        found[ident] = replica
    if not found:
        finish('missing')
    changed = bool(cursor and previous.keys() != found.keys())
    # One boundary per replica, including idle replicas. Keep equal timestamps
    # distinct by counting their occurrences in the timestamped tail.
    for ident, replica in found.items():
        if edge:
            for entry in earlier(ident):
                record(entry, ident, replica)
            trim()
            continue
        p = docker('logs','--timestamps','--tail',str(limit+1),ident)
        entries = []
        for stream, data in [('stdout',p.stdout),('stderr',p.stderr)]:
            for raw in data.split(b'\n'):
                if not raw:
                    continue
                stamp, msg = split(raw)
                entries.append((stamp,stream,msg))
        entries.sort(key=lambda e:e[0])
        last = entries[-1][0] if entries else ''
        marks[ident] = [last, sum(e[0]==last for e in entries)]
        old, count = previous.get(ident, ['',0])
        if old:
            for i, entry in enumerate(entries):
                if entry[0] == old:
                    count -= 1
                    if not count:
                        entries = entries[i+1:]
                        break
            else:
                skipped = True
        for entry in entries:
            record(entry, ident, replica)
        trim()

# An ordinary program has no journal of its own. Its log is the file behind its
# output, a .log file it keeps open, or else the freshest .log in its folder.
WINDOW = 512*1024

def opened(path, uid=None):
    # A path in the folder of another user must not lead to somebody else's file.
    fd = os.open(path, os.O_RDONLY|os.O_NONBLOCK|os.O_CLOEXEC|(os.O_NOFOLLOW if uid is not None else 0))
    info = os.fstat(fd)
    if stat.S_ISREG(info.st_mode) and uid in (None,info.st_uid):
        return fd, info
    os.close(fd)

def written(base, uid):
    for fd in sorted(os.listdir(base+'fd'),key=int)[:256]:
        link = os.readlink(base+'fd/'+fd)
        # Cron collects the output of its jobs in a file nobody can open.
        if link.endswith(' (deleted)'):
            continue
        if fd in ('1','2') and link.startswith('/') and not link.startswith('/dev/') or link.endswith('.log'):
            yield base+'fd/'+fd, None

def beside(uid):
    for folder in ('','/log','/logs'):
        try:
            with os.scandir(source['path']+folder) as entries:
                for _, entry in zip(range(2000),entries):
                    if entry.name.endswith('.log'):
                        yield entry.path, uid
        except OSError:
            continue

def program():
    global more, skipped, changed
    found = denied = False
    files = {}
    for pid in filter(str.isdecimal, os.listdir('/proc')):
        base = '/proc/'+pid+'/'
        try:
            with open(base+'comm','rb') as f:
                if f.read().removesuffix(b'\n').decode('utf-8','replace') != name:
                    continue
            with open(base+'cgroup','rb') as f:
                if re.search(rb'/(docker/|docker-|cri-containerd-)[0-9a-f]{64}([./]|$)',f.read(),re.M):
                    continue
            uid = os.lstat(base+'cwd').st_uid
            if os.readlink(base+'cwd') != source['path']:
                continue
            found = True
            for search in (lambda: written(base,uid), lambda: beside(uid)):
                for path, owner in search():
                    try:
                        one = opened(path, owner)
                    except PermissionError:
                        denied = True
                        continue
                    except OSError:
                        continue
                    if one:
                        ident = '%d:%d' % (one[1].st_dev,one[1].st_ino)
                        if ident in files:
                            os.close(one[0])
                        else:
                            files[ident] = one
                # An empty output file says nothing while a log lies next to it.
                if any(info.st_size for _, info in files.values()):
                    break
        except PermissionError:
            denied = True
        except (FileNotFoundError, ProcessLookupError):
            continue
    if not files:
        finish('denied' if denied else 'absent' if found else 'missing')
    # Stay with the file that is already shown while the program still has it.
    known = edge or previous
    ident = known.get('file')
    if ident not in files:
        if edge:
            skipped = True
            return
        ident = max(files, key=lambda i: (files[i][1].st_size>0,files[i][1].st_mtime_ns))
        changed = bool(previous)
        known = {}
    fd, info = files[ident]
    end = edge['at'] if edge else info.st_size
    start = 0 if edge else known.get('at',0)
    if end > info.st_size or start > end:
        # Emptied in place: what was shown is no longer there.
        if edge:
            skipped = True
            return
        start, changed = 0, True
    first = max(start,end-WINDOW)
    data = b''
    while len(data) < end-first:
        part = os.pread(fd,end-first-len(data),first+len(data))
        if not part:
            break
        data += part
    if first > start:
        # Cut inside a line: begin with the next whole one.
        cut = data.find(b'\n')+1
        first, data = (first+cut,data[cut:]) if cut else (end,b'')
        skipped = bool(known) and not edge
    # The last line may still be growing. It is shown when it is complete.
    whole = data.rfind(b'\n')+1
    marks.update(file=ident, at=first+whole)
    at = first
    lines = []
    for raw in data[:whole].split(b'\n')[:-1]:
        lines.append((at,raw))
        at += len(raw)+1
    lines = [line for line in lines if line[1].strip()]
    more = bool(lines) and (first > 0 or len(lines) > limit)
    if len(lines) > limit:
        skipped = skipped or edge is None
    for at, raw in lines[-limit:]:
        append(0,'stdout',None,raw,dict(file=ident,at=at))

def record(entry, ident, replica):
    stamp, stream, msg = entry
    sec = datetime.datetime.fromisoformat(stamp[:19]+'+00:00')
    append(int(sec.timestamp())*10**9+int(stamp[20:29]),stream,replica,msg,(ident,stamp))

def trim():
    global more, skipped
    rows.sort(key=lambda item:item[0])
    if len(rows)>limit:
        more = True
        skipped = skipped or edge is None
        del rows[:-limit]

try:
    if kind == 'unit':
        unit()
    elif kind == 'process':
        program()
    else:
        boxes()
    trim()
    finish('ok')
except PermissionError:
    finish('denied')
except Exception:
    finish('unavailable')
JOURNAL
