"""Uses the app on an Android emulator like a person would, and saves pictures. Run by GitHub (check.yml)."""
import os, re, subprocess, sys, time
from PIL import Image, ImageDraw, ImageFont

PKG = 'com.example.screenshot_triage'
OUT = 'phone'
os.makedirs(OUT, exist_ok=True)
sh = lambda *a: subprocess.run(['adb', *a], capture_output=True, timeout=90).stdout
font = ImageFont.truetype('/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf', 46)

def put(*a):
    # The emulator's storage appears a little after the phone has started.
    for _ in range(30):
        p = subprocess.run(['adb', *a], capture_output=True, text=True, timeout=90)
        if p.returncode == 0 and 'rror' not in p.stdout + p.stderr: return
        time.sleep(3)
    sys.exit(f'FAILED: adb {a}: {p.stdout} {p.stderr}')

def picture(name, text, color):
    im = Image.new('RGB', (1080, 1600), color)
    ImageDraw.Draw(im).multiline_text((60, 200), text, font=font, fill='black', spacing=24)
    im.save(name)
    put('push', name, f'/sdcard/Pictures/Screenshots/{name}')

def nodes():
    for _ in range(4):
        sh('shell', 'uiautomator', 'dump', '/sdcard/ui.xml')
        x = sh('exec-out', 'cat', '/sdcard/ui.xml').decode('utf8', 'ignore')
        if '<node' in x:
            found = []
            for n in re.findall(r'<node [^>]*>', x):
                a = dict(re.findall(r'([\w-]+)="([^"]*)"', n))
                label = (a.get('content-desc') or a.get('text') or '').replace('&#10;', '\n')
                b = list(map(int, re.findall(r'\d+', a['bounds'])))
                if label: found.append((label, (b[0] + b[2]) // 2, (b[1] + b[3]) // 2))
            stuck = next((n for n in found if n[0] == 'Wait'), None)
            if stuck and any("isn't responding" in n[0] and 'triage' not in n[0].lower() for n in found):
                sh('shell', 'input', 'tap', str(stuck[1]), str(stuck[2]))  # the emulator's own apps, not ours
                time.sleep(3)
                continue
            return found
        time.sleep(2)
    return []

shots = 0
def snap(name):
    global shots
    shots += 1
    open(f'{OUT}/{shots:02d}-{name}.png', 'wb').write(sh('exec-out', 'screencap', '-p'))

def see(text, wait=40, scroll=False):
    end = time.time() + wait
    while time.time() < end:
        for n in nodes():
            if re.search(text, n[0]): return n
        if scroll: sh('shell', 'input', 'swipe', '500', '1500', '500', '900', '300')
        time.sleep(1)
    snap('FAILED')
    sys.exit(f'FAILED: never saw {text!r}. On screen: {[n[0][:60] for n in nodes()]}')

def tap(text, **k):
    n = see(text, **k)
    sh('shell', 'input', 'tap', str(n[1]), str(n[2]))
    time.sleep(2)

def count(): return len(sh('shell', 'ls', '/sdcard/Pictures/Screenshots').decode().split())

put('shell', 'mkdir -p /sdcard/Pictures/Screenshots && touch /sdcard/Pictures/Screenshots/.ready && rm /sdcard/Pictures/Screenshots/.ready')
picture('Screenshot_1.png', 'KIJANI BURSARY 2027\n\nApply by 20 January 2030\nhttps://example.org/apply', '#cfe8dc')
time.sleep(1)
put('shell', 'cp', '/sdcard/Pictures/Screenshots/Screenshot_1.png', '/sdcard/Pictures/Screenshots/Screenshot_2.png')
picture('Screenshot_3.png', 'Your verification code is\n482913', '#ffffff')
picture('Screenshot_4.png', 'when the lecturer says\nthis will not be on the exam', '#ffe9b0')
picture('Screenshot_5.png', 'Our new menu is online\nsee www.example.com today', '#d9e4ff')
def listed(): return sh('shell', 'content query --uri content://media/external/images/media --projection _display_name').decode()
for _ in range(20):
    for k in range(1, 6):
        path = f'/storage/emulated/0/Pictures/Screenshots/Screenshot_{k}.png'
        sh('shell', f'am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file://{path}')
    said = sh('shell', 'content call --uri content://media --method scan_volume --arg external_primary').decode()
    if listed().count('Screenshot_') == 5: break
    time.sleep(3)
else:
    sys.exit(f"FAILED: Android lists {listed()!r}. Files: {sh('shell', 'ls -l /sdcard/Pictures/Screenshots')!r}. Scan said: {said!r}")
sh('shell', 'settings', 'put', 'global', 'hide_error_dialogs', '1')
print(sh('install', '-r', '-g', sys.argv[1]).decode())
sh('shell', 'monkey', '-p', PKG, '-c', 'android.intent.category.LAUNCHER', '1')
see('Tracked in ledger', wait=90)
snap('home')
tap('Scan new screenshots', scroll=True)
sh('shell', 'input', 'swipe', '500', '600', '500', '1900', '200')
started = time.time()
while True:
    now = nodes()  # empty while the screen is moving, which means nothing either way
    if now and any('Tracked in ledger' in n[0] for n in now) and not any('New this scan' in n[0] for n in now): break
    print('scanning', [n[0] for n in now if 'New this scan' in n[0]])
    if time.time() - started > 300:
        snap('FAILED')
        log = sh('logcat', '-d', '-t', '4000').decode('utf8', 'ignore').splitlines()
        print('\n'.join('LOG ' + l[:220] for l in log if re.search(r'flutter|mlkit|tflite|ocr|FATAL|Exception|photo_manager', l, re.I))[-6000:])
        sys.exit('FAILED: the scan did not finish in 5 minutes')
    time.sleep(2)
print(f'scan took {time.time() - started:.0f} s; screen: {[n[0] for n in nodes()][:30]}')
snap('scanned')
tap('Review maybes', scroll=True)
time.sleep(2)
snap('review')
sh('shell', 'input', 'keyevent', '4')
time.sleep(1)
tap('Closing soon', scroll=True)
see('KIJANI')
snap('closing-soon')
sh('shell', 'input', 'keyevent', '4')
time.sleep(1)
tap('^Laptop$', scroll=True)
snap('laptop')
sh('shell', 'input', 'keyevent', '4')
time.sleep(1)
tap('^Clean up$', scroll=True)
see('Exact copies')
snap('clean-up')
before = count()
tap('Exact copies')
see('Move 1 to the bin')
snap('exact-copies')
tap('Move 1 to the bin')
time.sleep(3)
snap('android-asks')
tap('^(Allow|Move to trash|Move)$')
see('moved to the bin')
snap('moved')
assert count() == before - 1, f'{before} files before, {count()} after'
print('PHONE TEST PASSED: scanned, found the date, hid the code, and moved one exact copy to the bin')
