#!/usr/bin/env python3
"""Parse nginx TR-143 access logs into a JSON summary for the dashboard."""
import glob, gzip, json, re, io, os
from collections import defaultdict, Counter
from datetime import datetime

LOG_GLOB = "/var/log/nginx/tr143_access.log*"
OUT = "/var/www/tr143/dashboard/data.json"

# IP - - [10/Oct/2000:13:55:36 +0000] "GET /path HTTP/1.1" 200 2326 ...
LINE = re.compile(r'^(\S+) \S+ \S+ \[([^\]]+)\] "(\S+) (\S+)[^"]*" (\d+) (\S+)')

def openlog(path):
    return gzip.open(path, "rt", errors="replace") if path.endswith(".gz") \
        else io.open(path, "rt", errors="replace")

dl = ul = dl_bytes = 0
status = Counter()
ips = defaultdict(lambda: {"downloads": 0, "uploads": 0, "allowed": 0, "denied": 0})
files = Counter()
hourly = defaultdict(lambda: {"downloads": 0, "uploads": 0})

for path in sorted(glob.glob(LOG_GLOB)):
    try:
        with openlog(path) as fh:
            for line in fh:
                m = LINE.match(line)
                if not m:
                    continue
                ip, ts, method, url, st, nbytes = m.groups()
                st = int(st)
                status[f"{st // 100}xx"] += 1
                # hour bucket like 17/Jun/2026:08
                hour = ts.split(" ")[0].rsplit(":", 2)[0]
                # access result: 403 == blocked by the allowlist, anything else got through
                access = "denied" if st == 403 else "allowed"
                if method == "GET" and url.startswith("/download/") and url != "/download/":
                    dl += 1
                    files[url.rsplit("/", 1)[-1]] += 1
                    hourly[hour]["downloads"] += 1
                    ips[ip]["downloads"] += 1
                    ips[ip][access] += 1
                    if st < 400:  # only count bytes actually served, not error bodies
                        try:
                            dl_bytes += int(nbytes)
                        except ValueError:
                            pass
                elif method in ("PUT", "POST") and url.startswith("/upload/"):
                    ul += 1
                    hourly[hour]["uploads"] += 1
                    ips[ip]["uploads"] += 1
                    ips[ip][access] += 1
    except OSError:
        continue

top_ips = sorted(
    ({"ip": k, **v, "total": v["downloads"] + v["uploads"]} for k, v in ips.items()),
    key=lambda x: x["total"], reverse=True)[:10]

ts_sorted = sorted(hourly.items())[-24:]  # last 24 buckets

data = {
    "generated_at": datetime.now().astimezone().strftime("%Y-%m-%d %H:%M:%S %Z"),
    "totals": {"downloads": dl, "uploads": ul, "download_bytes": dl_bytes,
               "unique_ips": len(ips),
               "allowed": sum(v["allowed"] for v in ips.values()),
               "denied": sum(v["denied"] for v in ips.values())},
    "status": dict(sorted(status.items())),
    "top_ips": top_ips,
    "top_files": [{"name": k, "count": v} for k, v in files.most_common(10)],
    "timeseries": [{"hour": h, **v} for h, v in ts_sorted],
}

# write atomically so a concurrent reader never sees a half-written file
tmp = OUT + ".tmp"
with open(tmp, "w") as f:
    json.dump(data, f, indent=2)
os.replace(tmp, OUT)
print(json.dumps(data["totals"]))
