# The two placeholders are replaced only with lowercase hex and a mode bit.
exec /usr/bin/env -i PATH=/usr/bin:/bin LC_ALL=C HOME=/nonexistent /bin/bash -s <<'SPACE'
exec 2>/dev/null
echo rr-ready
finish() {
    echo "rr-folder $1"
    echo rr-done
    exit 0
}
hex='@HEX@'
[[ $hex =~ ^(2f)([0-9a-f]{2})*$ ]] || finish unavailable
printf -v path '%b' "$(printf %s "$hex" | sed 's/../\\x&/g')"
[[ $path == /* && ${#hex} -eq 2*${#path} ]] || finish unavailable
# Pin the directory as cwd. Reject symlinks, including intermediate and
# dangling ones, and distinguish a blocked ancestor from a missing child.
cd -P / || finish unavailable
expected=
IFS=/ read -r -a parts <<< "$path"
for part in "${parts[@]}"; do
    [[ -n $part && $part != . ]] || continue
    [[ $part != .. && ! -L $part ]] || finish unavailable
    [[ -x . ]] || finish denied
    [[ -e $part ]] || finish absent
    [[ -d $part ]] || finish unavailable
    [[ -x $part ]] || finish denied
    cd -P -- "./$part" || finish unavailable
    expected+="/$part"
    [[ $PWD == "$expected" ]] || finish unavailable
done
[[ -r . && -x . ]] || finish denied
# stat and du below always address the same cwd. No path is passed as code.
if numbers=$(timeout -k 1 2 stat -f -c '%S %b %a' -- .) &&
   IFS= read -r -d '' mount < <(timeout -k 1 2 stat --printf='%m\0' -- .) &&
   [[ $mount == /* && $mount != *[[:cntrl:]]* && ${#mount} -le 4095 ]]; then
    printf 'rr-disk %s\t%s\t.\n' "$numbers" "$mount"
fi
[[ '@SIZE@' == 1 ]] || finish ok

# A single walk, allocated bytes, no symlink traversal or other file systems.
# Keep only eight children in memory. GNU du emits NUL-terminated records
# with the total last. Never commit partial output on timeout or a signal.
priority=(nice -n 19)
if command -v ionice >/dev/null; then priority+=(ionice -c 3); fi
timeout -k 1 4 "${priority[@]}" du -x -B1 --null --max-depth=1 -- . |
    awk 'BEGIN { RS="\0" }
        {
            tab=index($0,"\t")
            size=substr($0,1,tab-1); path=substr($0,tab+1)
            if (size !~ /^[0-9]+$/) next
            if (path == ".") { total=size; next }
            name=substr(path,3)
            if (path !~ /^\.\// || name ~ /[[:cntrl:]]/ || length(name)>255) next
            i=8
            while (i>0 && (!(i in bytes) || size+0>bytes[i]+0)) {
                if (i<8 && i in bytes) { bytes[i+1]=bytes[i]; names[i+1]=names[i] }
                i--
            }
            if (i<8) { bytes[i+1]=size; names[i+1]=name }
        }
        END {
            if (total=="") exit 1
            print "rr-used " total
            for (i=1;i<=8 && i in bytes;i++) printf "rr-top %s\t%s\t.\n",bytes[i],names[i]
        }'
result=("${PIPESTATUS[@]}")
if [[ ${result[1]} == 0 && ${result[0]} =~ ^[01]$ ]]; then
    printf 'rr-measured %s %s\n' "${result[0]}" "$(date +%s)"
fi
finish ok
SPACE
