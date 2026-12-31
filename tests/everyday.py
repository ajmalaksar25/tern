"""Everyday tasks from openskydive.bot/benchmarks, run for real and read back independently.
They use the screen, so each one waits until nobody has touched the Mac for a while.
    python3 tests/everyday.py [task ...]    default: every task below
Pages, TextEdit, Safari and QuickTime Player must be closed first: their windows are closed again afterwards."""
import html.parser, pathlib, re, shutil, subprocess, sys, tempfile, time

ROOT = pathlib.Path(__file__).resolve().parents[1]
DESK = pathlib.Path.home() / "Desktop/osd-compare"
LIMIT = 180

def sh(*args, timeout=15):
    try:
        return subprocess.run(args, capture_output=True, text=True, timeout=timeout).stdout.strip()
    except subprocess.TimeoutExpired:
        return ""

def script(text): return sh("osascript", "-e", text)
def idle(): return int(re.search(r'"HIDIdleTime" = (\d+)', sh("ioreg", "-c", "IOHIDSystem")).group(1)) / 1e9
def running(app): return bool(sh("pgrep", "-x", app))
def until(check, seconds=6):
    end = time.time() + seconds
    while True:
        found = check()
        if found or time.time() > end: return found
        time.sleep(0.2)

def keys(app, text):
    script(f'tell application "System Events"\nset frontmost of process "{app}" to true\ndelay 0.3\n{text}\nend tell')

def close(app):
    """Leave an app by keyboard, without saving. This terminal may not be allowed to script the app itself."""
    if not running(app): return
    keys(app, 'keystroke "w" using {command down, option down}')
    time.sleep(1)
    # Answers "Do you want to keep this new document?" with Delete, only while it is asked.
    keys(app, f'if exists sheet 1 of window 1 of process "{app}" then key code 51 using command down')
    time.sleep(0.5)
    keys(app, 'keystroke "q" using command down')
    until(lambda: not running(app))

class Page(html.parser.HTMLParser):
    def __init__(self, text):
        super().__init__()
        self.open, self.heading, self.title, self.items = [], "", "", 0
        self.feed(text)
    def handle_starttag(self, tag, attrs):
        self.open.append(tag); self.items += tag == "li"
    def handle_endtag(self, tag):
        if tag in self.open: self.open.remove(tag)
    def handle_data(self, data):
        if any(re.fullmatch("h[1-6]", t) for t in self.open): self.heading += data
        if "title" in self.open: self.title += data

def dark():
    was = sh("defaults", "read", "-g", "AppleInterfaceStyle")
    script('tell application "System Events" to tell appearance preferences to set dark mode to false')
    yield "Turn on Dark Mode."
    yield sh("defaults", "read", "-g", "AppleInterfaceStyle") == "Dark", ""
    if was != "Dark": script('tell application "System Events" to tell appearance preferences to set dark mode to false')

def web():
    DESK.mkdir(exist_ok=True)
    file = DESK / "fish.html"
    file.unlink(missing_ok=True)
    yield "In TextEdit, write a small HTML page with a heading 'Fish facts' and three bullet points, save it as fish.html in the osd-compare folder on the Desktop, then open it in Safari."
    text = file.read_text(errors="replace") if file.exists() else ""
    page = Page(text)
    # Safari was closed before, and it names its window after the page.
    seen = until(lambda: script('tell application "System Events" to get name of every window of process "Safari"'))
    shown = (page.title.strip() or "fish.html") in seen
    yield "Fish facts" in page.heading and page.items >= 3 and shown, f"heading {page.heading!r}, {page.items} items, Safari shows {seen!r}\n{text[:600]}"
    for app in ("Safari", "TextEdit"): close(app)

def names():
    photos = DESK / "photos"
    shutil.rmtree(photos, ignore_errors=True)
    photos.mkdir(parents=True)
    before = ["IMG_1.heic", "IMG_2.jpg", "IMG_3.png", "IMG_10.jpg", "IMG_11.jpeg"]
    for name in before: (photos / name).write_text(name)
    yield "Rename the five files in osd-compare/photos to trip-1 to trip-5, keeping their extensions."
    after = {f.name: f.read_text() for f in photos.iterdir() if not f.name.startswith(".")}
    yield after == {f"trip-{i + 1}{pathlib.Path(n).suffix}": n for i, n in enumerate(before)}, after

def fixture(*args): return sh(ROOT / "build/fixtures", *args, timeout=60)

def moment(said, start, end, share=0):
    DESK.mkdir(exist_ok=True)
    fixture("clip", DESK / "clip.mov")
    sh("open", "-a", "QuickTime Player", DESK / "clip.mov")
    def slider(): return script('tell application "System Events" to get value of slider 1 of group 1 of window 1 of process "QuickTime Player"')
    until(slider, 10)
    yield said
    def now():
        try: return float(slider())
        except ValueError: return -1
    first = now(); time.sleep(0.5)
    red = float(fixture("seen", sh("pgrep", "-x", "QuickTime Player")) or -1)
    yield first == now() and start - 0.05 <= first < end and red >= share, f"at {first} s, wanted {start} to {end}, {red:.0%} of the window is red"
    close("QuickTime Player")

# The times are the ones the clip was made with.
def red(): yield from moment("In QuickTime, go to the frame where the screen turns red.", 12, 13, 0.5)
def zebra(): yield from moment("Go to the part where a zebra appears.", 5, 7)
def words(): yield from moment("Find the scene where it says Thank you.", 15, 17)
def black(): yield from moment("Skip to the moment the screen goes black.", 18, 19)

CELLS = ["Region", "Units", "Revenue", "North", "120", "4,310.50", "South", "98", "3,275.00", "West", "143", "5,018.75"]

def table(said, app):
    DESK.mkdir(exist_ok=True)
    fixture("table", DESK / "sales.pdf")
    until(lambda: sh("mdfind", "-onlyin", DESK, "kMDItemFSName == 'sales.pdf'"), 20)
    yield said
    text = script(f'tell application "System Events" to get value of text area 1 of scroll area 1 of window 1 of process "{app}"')
    yield [c.strip() for row in text.replace("\r", "\n").split("\n") for c in row.split("\t")] == CELLS, repr(text)
    close(app)

# The public task names Numbers. TextEdit shows the same cells without that app's own questions.
def cells(): yield from table("Copy the table from sales.pdf into a new TextEdit document.", "TextEdit")

def letter():
    yield "Create a new Pages document and write a short letter to Alex inviting them to Friday's demo at 3 PM."
    kept = sh("pbpaste")
    keys("Pages", 'keystroke "a" using command down\ndelay 0.3\nkeystroke "c" using command down\ndelay 0.5')
    text = sh("pbpaste")
    subprocess.run(["pbcopy"], input=kept, text=True)
    yield text != kept and all(w in text for w in ("Alex", "Friday", "3")) and len([l for l in text.replace("\r", "\n").split("\n") if l.strip()]) >= 2, text if text != kept else "nothing to copy"
    close("Pages")

def game():
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as folder:
        page = pathlib.Path(folder) / "2048.html"
        page.write_text("<title>2048 · 0</title><h1>2048</h1><script>let n=0;addEventListener('keydown',e=>{if(e.key.startsWith('Arrow'))document.title='2048 · '+(++n)})</script>")
        chrome = subprocess.Popen(["/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", f"--user-data-dir={folder}/profile", "--no-first-run", "--no-default-browser-check", page.as_uri()],
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        def title(): return script(f'tell application "System Events" to get name of window 1 of (first process whose unix id is {chrome.pid})')
        until(lambda: "2048" in title(), 15)
        script(f'tell application "System Events" to set frontmost of (first process whose unix id is {chrome.pid}) to true')
        yield "Play 2048: press up, left, down, right five times."
        count = re.search(r"2048 · (\d+)", title())
        yield bool(count) and int(count[1]) >= 20, title()
        chrome.terminate(); chrome.wait(10)

TASKS = dict(dark=dark, names=names, web=web, letter=letter, game=game, red=red, zebra=zebra, words=words, black=black, cells=cells)

def main():
    names = [n for n in sys.argv[1:] if n != "-v"] or list(TASKS)
    busy = [a for a in ("TextEdit", "Pages", "Safari", "QuickTime Player") if running(a)]
    if busy: sys.exit(f"Close {', '.join(busy)} first. This test closes their windows.")
    subprocess.run(["swiftc", "-swift-version", "5", "-suppress-warnings", "tests/Fixtures.swift", "-o", "build/fixtures"], cwd=ROOT, check=True)
    front = script('tell application "System Events" to get name of first process whose frontmost is true')
    passed = 0
    if DESK.exists(): sys.exit(f"{DESK} already exists. Move it first.")
    for name in names:
        if name == names[0] and idle() < 60: sys.exit("Someone is using this Mac.")
        task = TASKS[name]()
        said = next(task)
        time.sleep(1)
        start = time.time()
        try:
            run = subprocess.run([ROOT / "build/tern", "drive", said], capture_output=True, text=True, timeout=LIMIT)
            log = run.stdout + run.stderr
        except subprocess.TimeoutExpired as late:
            log = f"Stopped after {LIMIT} s\n{(late.stdout or b'').decode()}"
        took = time.time() - start
        time.sleep(0.5)
        ok, seen = next(task)
        passed += ok
        print(f"{'pass' if ok else 'FAIL'} {name} {took:.1f}s", flush=True)
        if not ok or "-v" in sys.argv: print("   read back:", seen, "\n   ", log.strip().replace("\n", "\n    "), flush=True)
        next(task, None)
    shutil.rmtree(DESK, ignore_errors=True)
    if front: script(f'tell application "System Events" to set frontmost of process "{front}" to true')
    print(f"{passed}/{len(names)} passed")
    sys.exit(passed != len(names))

if __name__ == "__main__": main()
