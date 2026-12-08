"""links.py <querydir> <league> <idprefix>... : trade-site link per listing (by base, seller and price), and whether it is still listed."""
import glob, json, sys, time, urllib.parse
from pathlib import Path
sys.path.insert(0, str(Path(__file__).parent))
from trade_search import call, HOST

qdir, lg, want = sys.argv[1], urllib.parse.quote(sys.argv[2]), sys.argv[3:]
items = {x["id"]: x for f in glob.glob(qdir + "/*.results.json") for x in json.load(open(f))}
for pre in want:
    it = next(v for k, v in items.items() if k.startswith(pre))
    L = it["listing"]
    q = {"query": {"status": {"option": "any"}, "type": it["item"]["typeLine"], "filters": {"trade_filters": {"filters": {
        "account": {"input": L["account"]["name"]}, "price": {"min": L["price"]["amount"], "max": L["price"]["amount"], "option": L["price"]["currency"]}}}}}}
    r = call(f"{HOST}/search/poe2/{lg}", q)
    live = it["id"] in r.get("result", [])
    print(f"{it['item']['name']}, {it['item']['typeLine']} | {L['price']['amount']} {L['price']['currency']} | {L['account']['name']} | {'LIVE' if live else 'GONE'}\n   https://www.pathofexile.com/trade2/search/poe2/{lg}/{r['id']}", flush=True)
    time.sleep(6)
