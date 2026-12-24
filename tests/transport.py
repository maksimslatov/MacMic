"""Run only on an idle receiver. Requires pip install cryptography."""
import sys, base64, os, socket, subprocess, time, hmac, math, struct, pathlib
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
os.chdir(pathlib.Path(__file__).resolve().parent.parent)
secret = base64.b64decode(pathlib.Path('macmic.key').read_bytes())
endpoint = ('127.0.0.1',45828)
def sign(body, key=secret):
    return hmac.digest(key, body, 'sha256')
live = '--reference' in sys.argv
server = subprocess.Popen(['./bin/macmic','--stats' if live else '--raw'], stdout=subprocess.PIPE, text=True)
try:
    print(server.stdout.readline().strip())
    assert 'bekleniyor' in server.stdout.readline()
    if not live:
        check = subprocess.Popen(['.build/loopback'],stdout=subprocess.PIPE,text=True)
        print(check.stdout.readline().strip())
        assert check.stdout.readline().strip() == 'ready'
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.settimeout(.7)
    challenge = os.urandom(16)
    hello = b'HI02' + challenge
    sock.sendto(hello + sign(hello), endpoint)
    reply, _ = sock.recvfrom(256)
    assert reply[:20] == b'OK02' + challenge and reply[36:] == sign(reply[:36])
    session = sign(b'KEY2' + reply[4:36])
    cipher = AESGCM(session)
    tone = struct.pack('<480h',*(int(4096*math.sin(2*math.pi*i/48)) for i in range(480)))
    if live: tone = bytes(960)
    def send(i, data=tone):
        nonce = b'MIC2' + struct.pack('>Q',i)
        sock.sendto(nonce + cipher.encrypt(nonce,data,None),endpoint)
    start = time.monotonic()
    frames = 610 if live else 200
    for i in range(frames):
        time.sleep(max(0,start+i*.01-time.monotonic()))
        if i == 40:
            send(41)
            send(40)
        elif i not in (41, 130):
            send(i)
        if i == 0:
            ack, _ = sock.recvfrom(256)
            assert ack[:4] == b'ACK2' and ack[12:] == sign(ack[:12],session)
    send(frames,b'')
    if not live:
        print(check.stdout.read().strip())
        assert check.wait()==0
    else:
        time.sleep(.2)
finally:
    server.terminate()
    report = server.communicate(timeout=3)[0]
    print(report.strip())
assert f'{frames-1} paket · 1 eksik' in report
if live:
    assert 'WebRTC AEC3' in report and 'veri bekliyor' not in report
    assert 'telefon -120 · çıkış -120' in report
