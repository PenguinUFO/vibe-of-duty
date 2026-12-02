"""The owner's module placement: edit tools/placement/<weapon>.tscn (move the module nodes - the
magazine, the muzzle devices, the sight - no rotation), save, then:
  blender --background --python vibe-of-duty-p/tools/gen/place_modules.py -- --weapon ak
The build (split_weapon_models.py) reads the nodes' offsets itself and bakes them into the weapon's
glb; the runner reimports, renders the check shots and clears the scene's overrides - the scene then
shows the new bake and the next round starts from it. The movable nodes per weapon: MODULE_NODES in
split_weapon_models.py (scale it when a weapon gets its scene). Axes: +x left, +y up, +z to the muzzle.
"""
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
PROJ = os.path.join(ROOT, "vibe-of-duty-p")
BLENDER = r"C:\Program Files\Blender Foundation\Blender 4.3\blender.exe"
GODOT = r"C:\Users\mestr\Documents\Godot\Godot_v4.7.2.exe"
TOOL = os.path.join(PROJ, "tools", "split_weapon_models.py")

# the check shots per weapon: (SHOT_CASE, tool); the default is the weapon's model shots alone
SHOTS = {"ak": [("ak", "shot_model"), ("ak_kobra", "shot_sight"), ("ak_kobra_ads", "shot_fp")]}

args = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
weapon = args[args.index("--weapon") + 1] if "--weapon" in args else "ak"
scene = os.path.join(PROJ, "tools", "placement", weapon + ".tscn")
if not os.path.exists(scene):
    sys.exit("place_modules: no scene %s" % scene)


def read(path):
    with open(path, encoding="utf-8", newline="") as f:
        return f.read()


def write(path, text):
    with open(path, "w", encoding="utf-8", newline="") as f:
        f.write(text)


def movable_nodes(path):
    """The scene's module node names (MODULE_NODES' values for the weapon, read out of the build tool)."""
    tool = read(TOOL)
    m = re.search(r'MODULE_NODES = \{.*?\n\}', tool, re.S)
    block = re.search(r'"%s": \{(.*?)\}' % weapon, m.group(0), re.S) if m else None
    if not block:
        sys.exit("place_modules: no MODULE_NODES for %s in %s" % (weapon, TOOL))
    return set(re.findall(r':\s*"([^"]+)"', block.group(1)))


def clear_overrides(path, names):
    """Drop the module nodes' transform overrides: the nodes ride the rebuilt glb again."""
    out, skipping = [], False
    for line in read(path).splitlines(keepends=True):
        if line.startswith("[node"):
            m = re.search(r'name="([^"]+?)(?:\.\d+)?"', line)
            skipping = bool(m and m.group(1) in names)
        elif skipping and "transform = Transform3D(" in line:
            continue
        out.append(line)
    write(path, "".join(out))


r = subprocess.run([BLENDER, "--background", "--python", TOOL, "--", weapon], cwd=ROOT,
                   capture_output=True, text=True, errors="replace", timeout=600)
log = r.stdout + r.stderr
if r.returncode != 0 or "Traceback" in log or "aborting" in log:
    print(log[-3000:])
    sys.exit("place_modules: the Blender build failed")
for line in log.splitlines():
    if "placement:" in line or "wrote" in line:
        print("  " + line.strip())

r = subprocess.run([GODOT, "--headless", "--path", PROJ, "--import"], cwd=ROOT,
                   capture_output=True, text=True, errors="replace", timeout=300)
if r.returncode != 0:
    print((r.stdout + r.stderr)[-2000:])
    sys.exit("place_modules: the Godot reimport failed")

for case, tool in SHOTS.get(weapon, [(weapon, "shot_model")]):
    env = dict(os.environ, SHOT_CASE=case)
    r = subprocess.run([GODOT, "--path", PROJ, "res://tools/run_tool.tscn", "--", "--tool=" + tool],
                       cwd=ROOT, capture_output=True, text=True, errors="replace", timeout=300, env=env)
    if r.returncode != 0:
        print((r.stdout + r.stderr)[-2000:])
        sys.exit("place_modules: the %s render failed" % tool)

clear_overrides(scene, movable_nodes(scene))
print("place_modules: done - the scene's overrides cleared; edit and run again")
