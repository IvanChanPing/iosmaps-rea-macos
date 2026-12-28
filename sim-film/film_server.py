"""film_server.py - on the Mac, for sim-film/UITests/FilmTests.swift: records ONE step of the simulator into one file and sends it to the box.
One recorder at a time and no screenshots (owner 2026-12-25: "no photo bursts an only 1 recordin at a tim to get every fram").
GET /start/NAME answers once recording has begun, /stop/NAME after the file is sent, /slow flips Simulator > Debug > Slow Animations and
answers with its mark, /seq/N keeps the number of the last finished command, /seq reads it."""
import http.server, os, re, signal, subprocess, threading, time
UDID, UP = os.environ['UDID'], 'https://204-168-163-118.sslip.io/vol-upload/upload'
run, seq = None, '0'

def send(path, name):
    return subprocess.run(['curl', '-s', '-m', '120', '-o', '/dev/null', '-w', '%{http_code}', '-F', f'file=@{path};filename={name}', UP], capture_output=True, text=True).stdout

def start(name):
    global run
    if run: return 409, 'a recording is running'
    p = subprocess.Popen(['xcrun', 'simctl', 'io', UDID, 'recordVideo', '--codec', 'h264', '--force', f'out/{name}.mp4'], stderr=subprocess.PIPE, text=True)
    begun = threading.Event()
    def read():
        for line in p.stderr:
            print(name, line.strip(), flush=True)
            if 'Recording started' in line: begun.set()
    threading.Thread(target=read, daemon=True).start()
    run = p
    return (200, 'recording') if begun.wait(20) else (500, 'recording did not begin')

def stop(name):
    global run
    if not run: return 409, 'no recording'
    run.send_signal(signal.SIGINT)
    try: run.wait(30)
    except subprocess.TimeoutExpired: run.kill()
    run = None
    return 200, 'sent ' + send(f'out/{name}.mp4', f'homeicon-{name}.mp4')

def shot(name):
    if run: return 409, 'a recording is running'
    p = subprocess.run(['xcrun', 'simctl', 'io', UDID, 'screenshot', '--type', 'png', f'out/{name}.png'], capture_output=True, text=True)
    return 200, f'shot rc={p.returncode} sent ' + send(f'out/{name}.png', f'homeicon-{name}.png')

def slow():
    menu = 'menu item "Slow Animations" of menu "Debug" of menu bar 1'
    tell = 'tell application "System Events" to tell process "Simulator" to '
    a = subprocess.run(['osascript', '-e', 'tell application "Simulator" to activate', '-e', tell + 'click ' + menu], capture_output=True, text=True)
    time.sleep(1)
    b = subprocess.run(['osascript', '-e', tell + 'get value of attribute "AXMenuItemMarkChar" of ' + menu], capture_output=True, text=True)
    return 200, f'slow mark={b.stdout.strip()} {a.stderr.strip()} {b.stderr.strip()}'

class H(http.server.BaseHTTPRequestHandler):
    def do_GET(s):
        global seq
        m = re.match(r'^/(start|stop|slow|seq|helper|shot)(?:/([\w-]+))?$', s.path)
        if not m: code, text = 400, 'bad'
        elif m[1] == 'seq':
            if m[2]: seq = m[2]
            code, text = 200, seq
        elif m[1] == 'slow': code, text = slow()
        elif m[1] == 'shot': code, text = shot(m[2])
        elif m[1] == 'helper': code, text = 200, open('/tmp/pinslow.txt').read() if os.path.exists('/tmp/pinslow.txt') else 'no helper'
        else: code, text = (start if m[1] == 'start' else stop)(m[2])
        s.send_response(code); s.end_headers(); s.wfile.write(text.encode())
    def log_message(s, *a): pass

http.server.ThreadingHTTPServer(('127.0.0.1', 8765), H).serve_forever()
