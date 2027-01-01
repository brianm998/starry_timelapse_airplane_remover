#!/usr/bin/env python3
"""Run one I/O profiling arm of star and record everything about it.

See plans/APPLE_SILICON_IO.md.  --star must be a release cli built with
scripts/profile/io_instrumentation.patch.  Writes <out>/<sequence>-<arm>/ with meta.json,
star.log, io.tsv.gz and monitor.csv.  The CPU median merge is forced unless
--gpu-merge-allowed; meta.json records it.
"""
import argparse, gzip, json, os, shutil, subprocess, sys, threading, time

EXTENSIONS = (".tif", ".tiff", ".jpg", ".jpeg", ".png")


def output(command):
    return subprocess.run(command, capture_output=True, text=True).stdout.strip()


def frames_of(directory, count, first):
    names = sorted(n for n in os.listdir(directory)
                   if n.lower().endswith(EXTENSIONS) and not n.startswith("."))
    if not names:
        sys.exit("no images in " + directory)
    return names[first:first + count]


def place(source, names, destination, uncompressed):
    """The frames in a fresh folder: an APFS clone or a copy, or rewritten uncompressed."""
    os.makedirs(destination)
    for name in names:
        src, dst = os.path.join(source, name), os.path.join(destination, name)
        if uncompressed:
            subprocess.run(["/usr/bin/tiffutil", "-none", src, "-out", dst], check=True,
                           capture_output=True)
        elif subprocess.run(["/bin/cp", "-c", src, dst], capture_output=True).returncode:
            shutil.copyfile(src, dst)


def compressor_bytes():
    page = int(output(["/usr/sbin/sysctl", "-n", "hw.pagesize"]))
    for line in output(["/usr/bin/vm_stat"]).splitlines():
        if "occupied by compressor" in line:
            return int(line.split()[-1].rstrip(".")) * page
    return 0


def monitor(proc, path, stop):
    with open(path, "w") as out:
        out.write("t,cpu_pct,footprint,compressor_bytes,load1\n")
        while not stop.wait(2):
            text = output(["/usr/bin/top", "-l", "1", "-pid", str(proc.pid), "-stats", "cpu,mem"])
            last = text.splitlines()[-1].split() if text else []
            if len(last) != 2 or not last[1][:1].isdigit():
                continue
            out.write("%.1f,%s,%s,%d,%.1f\n" % (time.time(), last[0], last[1],
                                              compressor_bytes(), os.getloadavg()[0]))
            out.flush()


def volume_info(path):
    mount = output(["/bin/df", path]).splitlines()[-1].split()[-1]
    info = output(["/usr/sbin/diskutil", "info", mount])
    wanted = ("Protocol", "Solid State", "File System Personality", "Device Location")
    found = dict((k.strip(), v.strip()) for k, _, v in
                 (line.partition(":") for line in info.splitlines()) if k.strip() in wanted)
    found["mount"] = mount
    return found


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--star", required=True)
    p.add_argument("--source", required=True, help="folder of the sequence's frames")
    p.add_argument("--sequence", required=True, choices=["static", "moving"])
    p.add_argument("--arm", required=True, help="name of the results folder's suffix")
    p.add_argument("--out", required=True)
    p.add_argument("--work", required=True, help="scratch for temp and output (fixed volume)")
    p.add_argument("--input-work", help="where the input frames are put; default --work")
    p.add_argument("--frames", type=int, default=100)
    p.add_argument("--first", type=int, default=0, help="index of the first frame by name")
    p.add_argument("--memory-limit-mb", type=int, help="STAR_MEMORY_LIMIT_MB")
    p.add_argument("--throttle-mbps", type=float, help="cap input-volume reads and writes")
    p.add_argument("--read-ahead-mb", type=int,
                   help="STAR_READ_AHEAD_MB: read originals ahead into the page cache")
    p.add_argument("--uncompressed", action="store_true", help="rewrite the inputs uncompressed")
    p.add_argument("--smoke", action="store_true", help="few frames; checks the script itself")
    p.add_argument("--gpu-merge-allowed", action="store_true")
    a = p.parse_args()

    name = a.sequence + "-" + a.arm
    arm_dir = os.path.join(a.out, name)
    if os.path.exists(arm_dir):
        sys.exit(arm_dir + " already exists")
    names = frames_of(os.path.expanduser(a.source), 6 if a.smoke else a.frames, a.first)
    scratch = os.path.join(a.work, name)
    input_dir = os.path.join(a.input_work or a.work, name + "-input", "seq")
    shutil.rmtree(scratch, ignore_errors=True)
    shutil.rmtree(os.path.dirname(input_dir), ignore_errors=True)
    os.makedirs(arm_dir)
    os.makedirs(scratch)
    place(os.path.expanduser(a.source), names, input_dir, a.uncompressed)

    events = os.path.join(scratch, "io.tsv")
    env = dict(os.environ, STAR_IO_OUT=events)
    for key in ("STAR_USE_GPU_FOR_MERGE", "STAR_MEMORY_LIMIT_MB", "STAR_IO_THROTTLE_MBPS",
                "STAR_READ_AHEAD_MB"):
        env.pop(key, None)
    flags = ["-l", "debug", "-o", os.path.join(scratch, "out")]
    if a.sequence == "moving":
        flags.append("--moving-camera")
    if not a.gpu_merge_allowed:
        env["STAR_USE_GPU_FOR_MERGE"] = "0"
        flags.append("--no-use-gpu")
    if a.memory_limit_mb:
        env["STAR_MEMORY_LIMIT_MB"] = str(a.memory_limit_mb)
    if a.read_ahead_mb:
        env["STAR_READ_AHEAD_MB"] = str(a.read_ahead_mb)
    if a.throttle_mbps:
        env["STAR_IO_THROTTLE_MBPS"] = str(a.throttle_mbps)
        env["STAR_IO_THROTTLE_PREFIX"] = input_dir

    command = ["/usr/bin/time", "-l", "-o", os.path.join(arm_dir, "time.txt"),
               os.path.abspath(a.star)] + flags + [input_dir]
    meta = {"arm": a.arm, "sequence": a.sequence, "frames": len(names), "command": command,
            "source": a.source, "first": a.first, "input_dir": input_dir, "scratch": scratch,
            "uncompressed": a.uncompressed,
            "STAR_USE_GPU_FOR_MERGE": env.get("STAR_USE_GPU_FOR_MERGE", "unset"),
            "STAR_MEMORY_LIMIT_MB": env.get("STAR_MEMORY_LIMIT_MB"),
            "STAR_IO_THROTTLE_MBPS": env.get("STAR_IO_THROTTLE_MBPS"),
            "STAR_READ_AHEAD_MB": env.get("STAR_READ_AHEAD_MB"),
            "input_volume": volume_info(os.path.dirname(input_dir)),
            "work_volume": volume_info(scratch),
            "input_bytes": sum(os.path.getsize(os.path.join(input_dir, n)) for n in names),
            "chip": output(["/usr/sbin/sysctl", "-n", "machdep.cpu.brand_string"]),
            "memory_bytes": output(["/usr/sbin/sysctl", "-n", "hw.memsize"]),
            "commit": output(["git", "-C", os.path.dirname(os.path.abspath(__file__)),
                              "rev-parse", "HEAD"]),
            "compressor_before": compressor_bytes(), "load_before": os.getloadavg()[0],
            "start": time.time()}
    with open(os.path.join(arm_dir, "star.log"), "wb") as log:
        proc = subprocess.Popen(command, env=env, stdout=log, stderr=subprocess.STDOUT)
        # `time` is the child; star is its child
        time.sleep(1)
        child = output(["/usr/bin/pgrep", "-P", str(proc.pid)]).split()
        stop = threading.Event()
        watched = argparse.Namespace(pid=int(child[0]) if child else proc.pid)
        watcher = threading.Thread(target=monitor,
                                   args=(watched, os.path.join(arm_dir, "monitor.csv"), stop))
        watcher.start()
        meta["exit"] = proc.wait()
        meta["end"] = time.time()
        stop.set()
        watcher.join()
    with open(events, "rb") as src, gzip.open(os.path.join(arm_dir, "io.tsv.gz"), "wb", 6) as dst:
        shutil.copyfileobj(src, dst)
    with open(os.path.join(arm_dir, "meta.json"), "w") as f:
        json.dump(meta, f, indent=2)
    shutil.rmtree(scratch, ignore_errors=True)
    shutil.rmtree(os.path.dirname(input_dir), ignore_errors=True)
    print(name, "exit", meta["exit"], "wall %.0f s" % (meta["end"] - meta["start"]), flush=True)
    sys.exit(meta["exit"])


if __name__ == "__main__":
    main()
