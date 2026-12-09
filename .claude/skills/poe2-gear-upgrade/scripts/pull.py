"""pull.py <character> <out.json> : fetch a character from the PoE API with PoB's saved login (read-only). Token is never printed."""
import json, os, re, sys, urllib.error, urllib.parse, urllib.request
# PoB login: POB_SETTINGS, else dev mode (src/Settings.xml), else the installed app's data folder
s = open(next(p for p in [os.getenv("POB_SETTINGS") or "", os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../../../src/Settings.xml"), os.path.expanduser(("~/Library/Application Support" if sys.platform == "darwin" else "~/.local/share") + "/Path of Building (PoE2)/Settings.xml")] if os.path.isfile(p))).read()
t = re.search(r'lastToken="([^"]+)"', s)
if not t: raise SystemExit("No login saved: log in from PoB's Import tab first")
r = urllib.request.Request("https://api.pathofexile.com/character/poe2/" + urllib.parse.quote(sys.argv[1]),
                           headers={"Authorization": "Bearer " + t.group(1), "User-Agent": "OAuth pob/2.0"})
try: d = json.load(urllib.request.urlopen(r, timeout=30))
except urllib.error.HTTPError as e:
    raise SystemExit(f"HTTP {e.code}" + (": login expired, log in again from PoB's Import tab" if e.code == 401 else ""))
json.dump(d, open(sys.argv[2], "w"))
c = d["character"]
print("level", c["level"], "league", c.get("league"), "passives", len(c["passives"].get("hashes", [])))
for i in c["equipment"]:
    q = [p["values"] for p in i.get("properties", []) if "Quality" in p["name"]]
    print(" ", i["inventoryId"], i.get("name"), i.get("typeLine"), "q", q[0][0][0] if q and q[0] else 0, i.get("runeMods", []))
