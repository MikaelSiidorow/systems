# A failed transfer leaves both the previous snapshot and the retry intact.
set -eu
umask 077
cd "$HOME/.local/state/saha-heavy"
test -s jobs.db || exit 0
sqlite3 -readonly -json jobs.db '.timeout 1500' \
  'SELECT at, project, queue, admission, run, result FROM jobs ORDER BY rowid' > next.json
test -s next.json || exit 1
if cmp -s next.json sent.json; then exit 0; fi
rsync --checksum --perms --chmod=F640 --timeout=20 -e 'ssh -o BatchMode=yes -o ConnectTimeout=8' \
  next.json hestia:/var/lib/saha-resources/phobos-heavy.json
mv -f next.json sent.json
