#!/usr/bin/env python3
"""guard: did a gesture open a card in Maps? (2026-12-08, run 47982549461: app-wide pinch hit the bottom card,
[com.apple.Maps:ProactiveTray] itemTapped, view jumped). Invocation: workflow `sh guard` ->
python3 sim/guard.py out/simlog.txt /tmp/guard-offset. Reads the live `log stream --level debug` file
(log show drops info-level lines unless they were persisted, Apple logging docs) from the byte where the last
guard stopped. Output to a file can be block-buffered, so it first waits (max 30 s) until the file holds a line
timestamped at or after this guard's start; that proves the window is flushed. Then it counts itemTapped lines.
Prints status=ok|INCOMPLETE|primed, window first/last timestamps, line count, itemTapped count and lines.
The offset only advances on ok/primed, so an INCOMPLETE window is rescanned next time. Always exits 0."""
import datetime, os, re, sys, time
path, state = sys.argv[1], sys.argv[2]
TS = re.compile(rb'^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+)')
def ts(line):
    m = TS.match(line)
    return datetime.datetime.strptime(m.group(1).decode(), '%Y-%m-%d %H:%M:%S.%f').timestamp() if m else None
if not os.path.exists(path):
    print('guard status=INCOMPLETE reason=no-stream-file'); sys.exit(0)
if not os.path.exists(state):
    with open(state, 'w') as f: f.write(str(os.path.getsize(path)))
    print('guard status=primed offset=%d' % os.path.getsize(path)); sys.exit(0)
off = int(open(state).read().strip() or 0)
start = time.time()
deadline, data, flushed = start + 30, b'', False
while True:
    with open(path, 'rb') as f:
        f.seek(off); data = f.read()
    complete = data[:data.rfind(b'\n') + 1] if b'\n' in data else b''
    stamps = [t for t in (ts(l) for l in complete.split(b'\n')) if t is not None]
    if stamps and max(stamps) >= start: flushed = True; break
    if time.time() > deadline: break
    time.sleep(0.5)
lines = complete.split(b'\n')
hits = [l for l in lines if b'ProactiveTray' in l and b'itemTapped' in l]
first = next((l[:23].decode(errors='replace') for l in lines if TS.match(l)), '-')
last = next((l[:23].decode(errors='replace') for l in reversed(lines) if TS.match(l)), '-')
status = 'ok' if flushed else 'INCOMPLETE'
print('guard status=%s from=%s to=%s lines=%d itemTapped=%d' % (status, first, last, len(lines) - 1, len(hits)))
for h in hits: print(h[:240].decode(errors='replace'))
if flushed:
    with open(state, 'w') as f: f.write(str(off + len(complete)))
