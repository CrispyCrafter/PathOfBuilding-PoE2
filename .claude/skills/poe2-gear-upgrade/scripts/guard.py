"""guard.py <cmd>... : run one command with a memory ceiling (MAXMB, default 2500) and a time limit (MAXSEC, default 900).
Exists because unguarded PoB runs reached 30 GB each and kernel-panicked a 16 GB Mac. Filters PoB startup noise from the output."""
import os, re, subprocess, sys, threading, time
NOISE = re.compile(r"^(missing node|Loading|Processing|Unicode|Executing|Startup|Uniques|Rares|Warning: config|filters:|Failed to test)")
maxmb, maxsec = int(os.getenv("MAXMB", 2500)), int(os.getenv("MAXSEC", 900))
p = subprocess.Popen(sys.argv[1:], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace", preexec_fn=lambda: os.nice(10))
peak, why, t0 = 0, None, time.time()


def watch():
    global peak, why
    while p.poll() is None:
        rss = subprocess.run(["ps", "-o", "rss=", "-p", str(p.pid)], capture_output=True, text=True).stdout.strip()
        mb = int(rss or 0) // 1024
        peak = max(peak, mb)
        if mb > maxmb or time.time() - t0 > maxsec:
            why = f"{mb} MB > {maxmb} MB" if mb > maxmb else f"over {maxsec}s"
            p.kill()
            return
        time.sleep(0.25)


threading.Thread(target=watch, daemon=True).start()
for line in p.stdout:
    if not NOISE.match(line): print(line, end="", flush=True)
p.wait()
print(f"[guard] peak {peak} MB, {time.time() - t0:.0f}s" + (f", KILLED: {why}" if why else ""), file=sys.stderr, flush=True)
sys.exit(137 if why else p.returncode)
