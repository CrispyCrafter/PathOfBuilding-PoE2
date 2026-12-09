"""trade_search.py <querydir> <league> <n> [cap,cap..] : run each <slot>.json weighted query on the PoE2 trade site, once
per price cap (ex), and save the top-n listings of each (by weighted sum) to <slot>.results.json. Auth: PoB's saved OAuth token. Honours 429 Retry-After."""
import json, re, sys, time, glob, os, urllib.request, urllib.parse, urllib.error

# PoB login: POB_SETTINGS, else dev mode (src/Settings.xml), else the installed app's data folder
SETTINGS = next(p for p in [os.getenv("POB_SETTINGS") or "", os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../../../src/Settings.xml"), os.path.expanduser(("~/Library/Application Support" if sys.platform == "darwin" else "~/.local/share") + "/Path of Building (PoE2)/Settings.xml")] if os.path.isfile(p))
TOKEN = re.search(r'lastToken="([^"]+)"', open(SETTINGS).read()).group(1)
HOST = "https://www.pathofexile.com/api/trade2"
HDR = {"Authorization": "Bearer " + TOKEN, "User-Agent": "OAuth pob/2.0", "Content-Type": "application/json"}


def call(url, body=None):
    for attempt in range(6):
        req = urllib.request.Request(url, data=body and json.dumps(body).encode(), headers=HDR, method="POST" if body else "GET")
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                return json.load(r)
        except urllib.error.HTTPError as e:
            if e.code == 429:
                wait = int(e.headers.get("Retry-After") or 10) + 1
                print(f"  rate limited, waiting {wait}s", flush=True)
                time.sleep(wait)
                continue
            raise SystemExit(f"HTTP {e.code} for {url}: {e.read()[:300]!r}")
    raise SystemExit("gave up after repeated 429s")


def main():
    qdir, league, n = sys.argv[1], urllib.parse.quote(sys.argv[2]), int(sys.argv[3])
    caps = [float(x) for x in sys.argv[4].split(",")] if len(sys.argv) > 4 else [None]
    for path in sorted(glob.glob(os.path.join(qdir, "*.json"))):
        if path.endswith(".results.json"):
            continue
        q = json.load(open(path))
        sort = q.pop("sort", {"statgroup.0": "desc"})
        items, seen = [], set()
        for cap in caps:
            if cap:
                q["filters"].setdefault("trade_filters", {}).setdefault("filters", {}).setdefault("price", {})["max"] = cap
            res = call(f"{HOST}/search/poe2/{league}", {"query": q, "sort": sort})
            ids = [i for i in res.get("result", []) if i not in seen][:n]
            seen.update(ids)
            for i in range(0, len(ids), 10):
                time.sleep(2)
                items += [x for x in call(f"{HOST}/fetch/{','.join(ids[i:i + 10])}?query={res['id']}")["result"] if x]
            time.sleep(6)
        json.dump(items, open(path[:-5] + ".results.json", "w"))
        print(f"{os.path.basename(path)}: {len(items)} listings", flush=True)


if __name__ == "__main__":
    main()
