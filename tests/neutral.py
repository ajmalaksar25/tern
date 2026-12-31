# The core works from what is on the screen and what is installed. A named app or site in
# a rule means it was built for one case, so this fails when one appears outside comments and tests.
import pathlib, re, sys

NAMES = """meet teams zoom webex skype facetime slack discord whatsapp telegram imessage gmail outlook notion figma
spotify youtube netflix facebook instagram twitter linkedin reddit amazon trello jira asana dropbox chrome safari firefox
comet brave edge opera arc keynote numbers pages textedit quicktime shortcuts photoshop excel word powerpoint xcode vscode""".split()
# Everyday words that are also names count only when written as a name.
WORDS = {"meet", "teams", "zoom", "edge", "arc", "opera", "word", "pages", "numbers", "shortcuts", "brave", "comet", "excel", "chrome"}
root = pathlib.Path(__file__).parent.parent
files = [*root.glob("engine/*.blood"), *(root / "mac" / f"{n}.swift" for n in "Agent Planner Intent Windows Context Evidence Tools Desktop Folders Browser Media".split())]
bad = []
for path in files:
    in_test = False
    for number, line in enumerate(path.read_text().splitlines(), 1):
        if path.suffix == ".blood":
            if line.startswith('test "') or line.startswith("priv fn sample("): in_test = True
            if in_test:
                if line.startswith("}"): in_test = False
                continue
        code = re.sub(r"(^|\s)//.*", "", line)
        for text in re.findall(r'"((?:[^"\\]|\\.)*)"', code) + ([code] if '"' not in code and "\"\"\"" not in code else []):
            for word in re.findall(r"[A-Za-z]+", text):
                low = word.lower()
                if low in NAMES and (low not in WORDS or (word[0].isupper() and '"' in code)): bad.append(f"{path.relative_to(root)}:{number}: {word}: {line.strip()[:120]}")
print("\n".join(bad) or f"No app or site is named in {len(files)} core files")
sys.exit(bool(bad))
