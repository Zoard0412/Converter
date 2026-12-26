#!/usr/bin/env python3
"""A segédprogramok (ffmpeg, ffprobe, cwebp) becsomagolása az alkalmazásba.

Használat: bundle-tools.py <cél mappa>
A cél mappába egy Helpers/ (programok) és egy Frameworks/ (dinamikus könyvtárak) mappa kerül;
minden hivatkozást relatívra írunk át, így az app Homebrew nélkül is működik.
"""
import os
import re
import shutil
import subprocess
import sys

TOOLS = ["ffmpeg", "ffprobe", "cwebp"]
SEARCH = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"]
SYSTEM_PREFIXES = ("/usr/lib/", "/System/")


def run(*args):
    return subprocess.run(args, capture_output=True, text=True)


def find_tool(name):
    for d in SEARCH:
        p = os.path.join(d, name)
        if os.path.isfile(p) and os.access(p, os.X_OK):
            return os.path.realpath(p)
    return None


def rpaths(path):
    out = run("otool", "-l", path).stdout
    found = re.findall(r"cmd LC_RPATH\n\s+cmdsize \d+\n\s+path (.+?) \(offset", out)
    base = os.path.dirname(path)
    return [r.replace("@loader_path", base).replace("@executable_path", base) for r in found]


def deps(path):
    """A fájl nem rendszerszintű függőségei: [(hivatkozás, tényleges útvonal)]."""
    lines = run("otool", "-L", path).stdout.splitlines()[1:]
    result = []
    own_id = run("otool", "-D", path).stdout.splitlines()[1:]
    own_id = own_id[0].strip() if own_id else None
    for line in lines:
        ref = line.strip().split(" (compatibility")[0]
        if not ref or ref == own_id or ref.startswith(SYSTEM_PREFIXES):
            continue
        base = os.path.dirname(path)
        candidates = []
        if ref.startswith("@rpath/"):
            tail = ref[len("@rpath/"):]
            candidates = [os.path.join(r, tail) for r in rpaths(path)] + [os.path.join(base, tail)]
            candidates += [os.path.join(d.replace("/bin", "/lib"), tail) for d in SEARCH]
        elif ref.startswith("@loader_path/"):
            candidates = [os.path.join(base, ref[len("@loader_path/"):])]
        elif ref.startswith("@executable_path/"):
            candidates = [os.path.join(base, ref[len("@executable_path/"):])]
        else:
            candidates = [ref]
        real = next((os.path.realpath(c) for c in candidates if os.path.isfile(c)), None)
        if real is None:
            sys.exit(f"hiba: nem található függőség: {ref} (innen: {path})")
        result.append((ref, real))
    return result


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    dest = sys.argv[1]
    helpers = os.path.join(dest, "Helpers")
    frameworks = os.path.join(dest, "Frameworks")

    tools = {t: find_tool(t) for t in TOOLS}
    if not tools["ffmpeg"] or not tools["ffprobe"]:
        sys.exit("hiba: az ffmpeg / ffprobe nem található (brew install ffmpeg)")
    if not tools["cwebp"]:
        print("  figyelem: a cwebp nem található – WebP kimenet nem lesz (brew install webp)")
    tools = {t: p for t, p in tools.items() if p}

    # Ha a forrásprogramok nem változtak, a meglévő csomag újrahasználható.
    stamp_path = os.path.join(dest, ".stamp")
    stamp = "\n".join(f"{p} {os.path.getmtime(p)}" for p in sorted(tools.values()))
    stamp += f"\n{os.path.getmtime(os.path.abspath(__file__))}"
    if os.path.isfile(stamp_path) and open(stamp_path).read() == stamp and os.path.isfile(os.path.join(helpers, "ffmpeg")):
        print("  a becsomagolt segédprogramok naprakészek")
        return

    shutil.rmtree(dest, ignore_errors=True)
    os.makedirs(helpers)
    os.makedirs(frameworks)

    # 1. A teljes függőségi fa bejárása. A könyvtárakat a hivatkozott névvel másoljuk.
    libs = {}      # tényleges útvonal -> fájlnév a csomagban
    names = {}     # fájlnév -> tényleges útvonal (ütközés ellen)
    graph = {}     # tényleges útvonal -> [(hivatkozás, tényleges útvonal)]
    queue = list(tools.values())
    while queue:
        path = queue.pop()
        if path in graph:
            continue
        graph[path] = deps(path)
        for ref, real in graph[path]:
            if real not in libs:
                name = os.path.basename(ref)
                if names.get(name, real) != real:
                    sys.exit(f"hiba: névütközés: {name} ({names[name]} és {real})")
                names[name] = real
                libs[real] = name
                queue.append(real)

    # 2. Másolás és a hivatkozások átírása.
    def patch(src, target, is_tool):
        shutil.copyfile(src, target)
        os.chmod(target, 0o755)
        args = []
        if not is_tool:
            args += ["-id", "@rpath/" + os.path.basename(target)]
        for ref, real in graph[src]:
            new = ("@executable_path/../Frameworks/" if is_tool else "@loader_path/") + libs[real]
            args += ["-change", ref, new]
        if args:
            r = run("install_name_tool", *args, target)
            if r.returncode != 0:
                sys.exit(f"hiba: install_name_tool: {target}\n{r.stderr}")
        r = run("codesign", "--force", "--sign", "-", target)
        if r.returncode != 0:
            sys.exit(f"hiba: codesign: {target}\n{r.stderr}")

    for name, src in tools.items():
        patch(src, os.path.join(helpers, name), True)
    for src, name in libs.items():
        patch(src, os.path.join(frameworks, name), False)

    # 3. Ellenőrzés: ne maradjon külső hivatkozás, és a programok induljanak el.
    for folder in (helpers, frameworks):
        for f in sorted(os.listdir(folder)):
            p = os.path.join(folder, f)
            for line in run("otool", "-L", p).stdout.splitlines()[1:]:
                ref = line.strip().split(" (compatibility")[0]
                if ref.startswith(("@executable_path/", "@loader_path/", "@rpath/")) or ref.startswith(SYSTEM_PREFIXES):
                    continue
                sys.exit(f"hiba: külső hivatkozás maradt: {p} → {ref}")
    env = {"PATH": "/usr/bin:/bin", "HOME": os.environ.get("HOME", "/")}
    for name, flag in (("ffmpeg", "-version"), ("ffprobe", "-version"), ("cwebp", "-version")):
        p = os.path.join(helpers, name)
        if not os.path.exists(p):
            continue
        r = subprocess.run([p, flag], capture_output=True, text=True, env=env)
        if r.returncode != 0:
            sys.exit(f"hiba: a becsomagolt {name} nem indul el:\n{r.stderr}")

    with open(stamp_path, "w") as f:
        f.write(stamp)
    total = sum(os.path.getsize(os.path.join(d, f)) for d in (helpers, frameworks) for f in os.listdir(d))
    print(f"  {len(tools)} program és {len(libs)} könyvtár becsomagolva ({total / 1e6:.0f} MB)")


if __name__ == "__main__":
    main()
