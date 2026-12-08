"""price.py <league> <source> [slot..] : quick-sale price of gear, from the cheapest comparable instant-buyout listings.
source: a pulled character JSON (slots as in the JSON: Helm BodyArmour Gloves Boots Belt Amulet Ring Ring2 Weapon), or tab:<name> for the user's
priced items in that public tab. Comparable = same item class, mods at 85% of the roll or better, dropping mods until 5 sellers
are found. Junk mods are ignored (they make an item look rare, not wanted) and skill levels are always required."""
import json, re, statistics, sys, time, urllib.parse, urllib.request
from pathlib import Path
sys.path.insert(0, str(Path(__file__).parent))
from trade_search import call, HOST, TOKEN

LG = urllib.parse.quote(sys.argv[1])
CAT = {"Amulet": "accessory.amulet", "Ring": "accessory.ring", "Belt": "accessory.belt", "Gloves": "armour.gloves", "Boots": "armour.boots", "Helmet": "armour.helmet",
       "Body Armour": "armour.chest", "Staff": "weapon.staff", "Wand": "weapon.wand", "Focus": "armour.focus"}
# ponytail: fixed list of mods buyers rarely pay for, extend when an estimate looks inflated
JUNK = re.compile(r"Thorns|Accuracy|Light Radius|duration on you|Stun Threshold|Life Regeneration per|Attribute Requirements|per enemy killed|chance to Shock|to Armour$|increased Armour$|to Evasion Rating$|to Attacks$|Flask|Charm")
KEY = re.compile(r"to Level of")
NUM = re.compile(r"[+-]?\d+(?:\.\d+)?")


def get(url, hdr={}):
    return json.load(urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "pob-pricer/0.1", **hdr}), timeout=30))


def plain(t):
    t = t.get("description", "") if isinstance(t, dict) else t
    return re.sub(r"\[([^\]|]+)\]", r"\1", re.sub(r"\[([^\]|]+)\|([^\]]+)\]", r"\2", t))


def category(it):
    prop = plain((it.get("properties") or [{"name": ""}])[0]["name"])
    return CAT.get(prop) or next((c for k, c in CAT.items() if re.search(rf"\b{k}$", it["typeLine"])), None)


def mods(it):
    return [plain(m) for k in ("explicitMods", "fracturedMods", "desecratedMods") for m in it.get(k) or []]


def stat_filter(text, idx):
    nums, key = [abs(float(n)) for n in NUM.findall(text)], NUM.sub("#", text)
    ids = idx.get(key.replace("+#", "#"))
    return ids and nums and {"id": ids, "value": {"min": round(sum(nums) / len(nums) * 0.85, 1)}}


def main():
    nin = get(f"https://poe.ninja/poe2/api/economy/exchange/current/overview?league={LG}&type=Currency")
    ex = nin["core"]["rates"]["exalted"]
    rate = {l["id"]: l["primaryValue"] * ex for l in nin["lines"]} | {"divine": ex, "exalted": 1.0}
    print(f"poe.ninja: divine {rate['divine']:.0f} ex, chaos {rate['chaos']:.1f} ex")
    idx = {e["text"].replace("+#", "#"): e["id"] for g in get(f"{HOST}/data/stats")["result"] for e in g["entries"] if e["type"] == "explicit"}
    me = get("https://api.pathofexile.com/profile", {"Authorization": "Bearer " + TOKEN, "User-Agent": "OAuth pob/2.0"})["name"]

    def fetch(q):
        r = call(f"{HOST}/search/poe2/{LG}", {"query": q, "sort": {"price": "asc"}}); time.sleep(6)
        ids = r.get("result", [])[:10]
        out = [x for x in call(f"{HOST}/fetch/{','.join(ids)}?query={r['id']}")["result"] if x] if ids else []
        time.sleep(2)
        return out, r.get("total", 0)

    if sys.argv[2].startswith("tab:"):
        got, total = [], 0
        r = call(f"{HOST}/search/poe2/{LG}", {"query": {"status": {"option": "any"}, "filters": {"trade_filters": {"filters": {"account": {"input": me}}}}}, "sort": {"price": "asc"}})
        for i in range(0, len(r["result"]), 10):
            time.sleep(2); got += [x for x in call(f"{HOST}/fetch/{','.join(r['result'][i:i + 10])}?query={r['id']}")["result"] if x]
        tab = sys.argv[2][4:].lower()
        items = [x["item"] for x in got if x["listing"].get("stash", {}).get("name", "").lower() == tab]
    else:
        eq = json.load(open(sys.argv[2])); eq = eq.get("character", eq); eq = eq["equipment"] + eq.get("jewels", [])
        items = [i for i in eq if i["inventoryId"] in sys.argv[3:]]
    print(len(items), "items")
    for it in items:
        unique, st = it.get("frameType") == 3, {"status": {"option": "securable"}}
        print(f"\n{it.get('name', '')}, {it['typeLine']}{' CORRUPTED' if it.get('corrupted') else ''}\n   {' / '.join(mods(it))}", flush=True)
        cat, key, fs = category(it), [], []
        for m in mods(it):
            f = None if JUNK.search(m) else stat_filter(m, idx)
            if f: (key if KEY.search(m) else fs).append(f)
        if unique: tries = [("same unique", dict(st, name=it["name"], type=it["typeLine"]))]
        else:
            tf = {"rarity": {"option": "nonunique"}, **({"category": {"option": cat}} if cat else {})}
            base = dict(st, filters={"type_filters": {"filters": tf}}, **({} if cat else {"type": it["typeLine"]}))
            tries = [(f"{n}/{len(fs)} useful mods" + (" + skill levels" if key else ""), dict(base, stats=[{"type": "and", "filters": key}, {"type": "count", "value": {"min": n}, "filters": fs}]))
                     for n in range(len(fs), max(0, len(fs) - 3), -1)]
        for label, q in tries:
            rows, total = fetch(q)
            p = [(x["listing"]["price"]["amount"] * rate[x["listing"]["price"]["currency"]], x) for x in rows
                 if x["listing"].get("price") and x["listing"]["price"]["currency"] in rate and x["listing"]["account"]["name"] != me]
            p.sort(key=lambda r: r[0])
            print(f"   {label}: {total} listed, cheapest ex: {' '.join(f'{v:.0f}' for v, _ in p)}", flush=True)
            if len(p) >= 5 or (p and unique):
                print(f"   => about {statistics.median(v for v, _ in p[:5]):.0f} ex (median of the 5 cheapest)", flush=True)
                for v, x in p[:3]: print(f"      {v:.0f} ex: {x['item']['typeLine']} | {' / '.join(mods(x['item']))[:170]}")
                break
        else: print("   => too few comparable listings; judge from the rows above")


if __name__ == "__main__":
    main()
