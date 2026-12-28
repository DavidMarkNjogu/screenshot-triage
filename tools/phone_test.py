"""Uses the app on an Android emulator like a person would, and saves pictures. Run by GitHub (check.yml)."""
import os, re, subprocess, sys, time
from PIL import Image, ImageDraw, ImageFont

PKG = 'com.example.screenshot_triage'
OUT = 'phone'
os.makedirs(OUT, exist_ok=True)
sh = lambda *a: subprocess.run(['adb', *a], capture_output=True, timeout=90).stdout
font = ImageFont.truetype('/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf', 46)

def picture(name, text, color):
    im = Image.new('RGB', (1080, 1600), color)
    ImageDraw.Draw(im).multiline_text((60, 200), text, font=font, fill='black', spacing=24)
    im.save(name)
    sh('push', name, f'/sdcard/Pictures/Screenshots/{name}')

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

sh('shell', 'mkdir', '-p', '/sdcard/Pictures/Screenshots')
picture('Screenshot_1.png', 'KIJANI BURSARY 2027\n\nApply by 20 January 2030\nhttps://example.org/apply', '#cfe8dc')
time.sleep(1)
sh('shell', 'cp', '/sdcard/Pictures/Screenshots/Screenshot_1.png', '/sdcard/Pictures/Screenshots/Screenshot_2.png')
picture('Screenshot_3.png', 'Your verification code is\n482913', '#ffffff')
picture('Screenshot_4.png', 'when the lecturer says\nthis will not be on the exam', '#ffe9b0')
sh('shell', 'content', 'call', '--uri', 'content://media', '--method', 'scan_volume', '--arg', 'external_primary')
time.sleep(5)
print(sh('install', '-r', '-g', sys.argv[1]).decode())
sh('shell', 'monkey', '-p', PKG, '-c', 'android.intent.category.LAUNCHER', '1')
see('Tracked in ledger', wait=90)
snap('home')
tap('1. Scan new', scroll=True)
time.sleep(25)
sh('shell', 'input', 'swipe', '500', '600', '500', '1900', '200')
time.sleep(2)
snap('scanned')
see('Private, text not kept\n?1?|Private')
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
