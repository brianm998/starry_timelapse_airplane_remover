#!/usr/bin/env python3
"""Run star's four profiling arms over a static and a moving sequence, recording everything.

Run by scripts/profile/profile.sh, which builds the instrumented cli first.
"""
import argparse, datetime, json, os, shlex, shutil, subprocess, sys, threading, time

EXTENSIONS = (".tif", ".tiff", ".jpg", ".jpeg", ".png")
ARMS = ["default", "cloud", "cpu-merge", "light"]
SAMPLE_EVERY_S, SAMPLE_FOR_S, MONITOR_EVERY_S = 15, 2, 2
# A tool started by an x86_64 Python runs translated, and a translated `sample` cannot read the
# threads of an arm64 process (its call graph comes out empty).
NATIVE = ["/usr/bin/arch", "-arm64"]


def output(command):
    return subprocess.run(command, capture_output=True, text=True).stdout.strip()


def frames_of(directory, count):
    names = sorted(n for n in os.listdir(directory)
                   if n.lower().endswith(EXTENSIONS) and not n.startswith("."))
    if not names:
        sys.exit("no images in " + directory)
    return names[:count]


def folder_from(text):
    """A folder as typed, or as Terminal writes one dragged onto the window (spaces escaped)."""
    text = text.strip()
    if text and not os.path.isdir(os.path.expanduser(text)):
        words = shlex.split(text)
        text = words[0] if len(words) == 1 else text
    return os.path.expanduser(text)


def pixel_size(path):
    words = output(["/usr/bin/sips", "-g", "pixelWidth", "-g", "pixelHeight", path]).split()
    return int(words[-3]), int(words[-1])


def check_sequence(kind, given, count, smoke):
    """The folder and frame names of one sequence, asked for if not given. Exits on a bad one."""
    if given is None:
        if not sys.stdin.isatty():
            sys.exit("pass --" + kind)
        given = input("Folder of the %s-camera sequence, 24 MP or larger (drag it here, then Return): "
                      % ("fixed" if kind == "static" else "moving"))
    source = folder_from(given)
    if not os.path.isdir(source):
        sys.exit("no such folder: " + repr(source))
    names = frames_of(source, count)
    width, height = pixel_size(os.path.join(source, names[0]))
    if not smoke and width * height < 23_900_000:
        sys.exit(source + " is smaller than 24 MP")
    return source, names, width, height


def clone(source, names, destination):
    """APFS clone of the frames: a fresh input folder for each arm, at no disk cost."""
    os.makedirs(destination)
    for name in names:
        src, dst = os.path.join(source, name), os.path.join(destination, name)
        if subprocess.run(["/bin/cp", "-c", src, dst], capture_output=True).returncode:
            shutil.copyfile(src, dst)


def compressor_bytes():
    page = int(output(["/usr/sbin/sysctl", "-n", "hw.pagesize"]))
    for line in output(["/usr/bin/vm_stat"]).splitlines():
        if "occupied by compressor" in line:
            return int(line.split()[-1].rstrip(".")) * page
    return 0


def gpu_percent():
    text = output(["/usr/sbin/ioreg", "-r", "-d", "1", "-c", "IOAccelerator"])
    marker = '"Device Utilization %"='
    at = text.find(marker)
    if at < 0:
        return -1
    return int("".join(c for c in text[at + len(marker):at + len(marker) + 4] if c.isdigit()))


def child_pid(parent):
    text = output(["/usr/bin/pgrep", "-P", str(parent)])
    return int(text.split()[0]) if text else None


def monitor(timer, arm_dir, stop):
    """%cpu, footprint, compressor and GPU use every MONITOR_EVERY_S."""
    with open(os.path.join(arm_dir, "monitor.csv"), "w") as out:
        out.write("t,cpu_pct,mem,compressor_bytes,gpu_pct\n")
        while not stop.wait(MONITOR_EVERY_S):
            pid = child_pid(timer.pid)
            if not pid:
                continue
            fields = output(["/bin/ps", "-o", "%cpu=", "-p", str(pid)])
            top = output(["/usr/bin/top", "-l", "1", "-pid", str(pid), "-stats", "mem"])
            mem = top.splitlines()[-1].strip() if top else ""
            if not mem[:1].isdigit():  # it exited between the two calls
                continue
            out.write("%.1f,%s,%s,%d,%d\n" % (time.time(), fields, mem, compressor_bytes(),
                                              gpu_percent()))
            out.flush()


def sampler(timer, arm_dir, stop, every, length):
    samples = os.path.join(arm_dir, "samples")
    os.makedirs(samples)
    while not stop.wait(every - length):
        pid = child_pid(timer.pid)
        if pid:
            path = os.path.join(samples, "%.0f.txt" % time.time())
            subprocess.run(NATIVE + ["/usr/bin/sample", str(pid), str(length), "-mayDie",
                            "-file", path], capture_output=True)


def run_arm(star, arm, sequence, source, names, work, out, smoke, moving):
    name = sequence + "-" + arm
    arm_dir = os.path.join(out, name)
    os.makedirs(arm_dir)
    scratch = os.path.join(work, name)
    input_dir = os.path.join(scratch, "seq")
    clone(source, names, input_dir)

    env = dict(os.environ, STAR_PROF_OUT=os.path.join(arm_dir, "prof.tsv"))
    env.pop("STAR_USE_GPU_FOR_MERGE", None)
    flags = ["-l", "debug"]
    if moving:
        flags.append("--moving-camera")
    if arm == "cloud":
        flags.append("--cloud-aware-merge")
    if arm == "light":
        flags += ["--use", "light"]
    if arm == "cpu-merge":
        env["STAR_USE_GPU_FOR_MERGE"] = "0"
    if smoke:  # this Mac may not run the GPU median merge
        env["STAR_USE_GPU_FOR_MERGE"] = "0"
        flags.append("--no-use-gpu")

    command = ["/usr/bin/time", "-l", "-o", os.path.join(arm_dir, "time.txt"),
               star] + flags + [input_dir]
    meta = {"arm": arm, "sequence": sequence, "frames": len(names), "command": command,
            "STAR_USE_GPU_FOR_MERGE": env.get("STAR_USE_GPU_FOR_MERGE", "unset"),
            "compressor_before": compressor_bytes(),
            "start": time.time()}
    print(datetime.datetime.now().isoformat(timespec="seconds"), name, "starting", flush=True)
    timer = subprocess.Popen(command, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    stop = threading.Event()
    threads = [threading.Thread(target=monitor, args=(timer, arm_dir, stop)),
               threading.Thread(target=sampler, args=(timer, arm_dir, stop,
                                                      2 if smoke else SAMPLE_EVERY_S,
                                                      1 if smoke else SAMPLE_FOR_S))]
    for thread in threads:
        thread.start()
    with open(os.path.join(arm_dir, "star.log"), "w", errors="replace") as log:
        for line in iter(timer.stdout.readline, b""):
            log.write(line.decode("utf-8", "replace"))
    meta["exit"] = timer.wait()
    meta["end"] = time.time()
    stop.set()
    for thread in threads:
        thread.join()
    with open(os.path.join(arm_dir, "meta.json"), "w") as f:
        json.dump(meta, f, indent=2)
    print(datetime.datetime.now().isoformat(timespec="seconds"), name, "exit", meta["exit"],
          "after %.0f s" % (meta["end"] - meta["start"]), flush=True)
    shutil.rmtree(scratch, ignore_errors=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--star", required=True)
    parser.add_argument("--static", help="folder of a fixed-camera sequence, 24 MP or larger (asked for if left out)")
    parser.add_argument("--moving", help="folder of a moving-camera sequence, 24 MP or larger (asked for if left out)")
    parser.add_argument("--out", required=True, help="new folder for the results")
    parser.add_argument("--work", required=True, help="scratch folder on a local APFS volume")
    parser.add_argument("--frames", type=int, default=200)
    parser.add_argument("--arms", default=",".join(ARMS))
    parser.add_argument("--smoke", action="store_true",
                        help="CPU only, any frame size: checks the script itself")
    parser.add_argument("--gpu-merge-allowed", action="store_true",
                        help="confirm this machine may run the GPU median merge")
    args = parser.parse_args()
    if not args.smoke and not args.gpu_merge_allowed:
        sys.exit("pass --gpu-merge-allowed only on a machine that can run the GPU median merge")
    # Everything that can be wrong with the arguments is checked before anything is written.
    if os.path.exists(args.out) and (not os.path.isdir(args.out) or os.listdir(args.out)):
        sys.exit(args.out + " already exists and is not empty")

    machine = {
        "model": output(["/usr/sbin/sysctl", "-n", "hw.model"]),
        "chip": output(["/usr/sbin/sysctl", "-n", "machdep.cpu.brand_string"]),
        "cores": output(["/usr/sbin/sysctl", "-n", "hw.ncpu"]),
        "memory_bytes": output(["/usr/sbin/sysctl", "-n", "hw.memsize"]),
        "macos": output(["/usr/bin/sw_vers", "-productVersion"]),
        "arm64": output(["/usr/sbin/sysctl", "-n", "hw.optional.arm64"]) == "1",
        "commit": output(["git", "-C", os.path.dirname(os.path.abspath(__file__)), "rev-parse", "HEAD"]),
        "smoke": args.smoke,
    }
    if not machine["arm64"]:
        sys.exit("this profile is for Apple silicon")

    checked = [(sequence, check_sequence(sequence, given, args.frames, args.smoke))
               for sequence, given in (("static", args.static), ("moving", args.moving))]
    os.makedirs(args.out, exist_ok=True)
    os.makedirs(args.work, exist_ok=True)

    sequences = []
    for sequence, (source, names, width, height) in checked:
        # A local copy first, so that no arm reads over a network.
        local = os.path.join(args.work, "source-" + sequence)
        shutil.rmtree(local, ignore_errors=True)
        clone(source, names, local)
        machine[sequence] = {"source": source, "frames": len(names),
                             "width": width, "height": height}
        sequences.append((sequence, local, names))
    with open(os.path.join(args.out, "machine.json"), "w") as f:
        json.dump(machine, f, indent=2)

    here = os.path.dirname(os.path.abspath(__file__))
    width, height = machine["static"]["width"], machine["static"]["height"]
    with open(os.path.join(args.out, "blit_bench.txt"), "w") as f:
        f.write(output(NATIVE + ["/usr/bin/swift", os.path.join(here, "blit_bench.swift"),
                        str(width), str(height)]) + "\n")

    awake = subprocess.Popen(["/usr/bin/caffeinate", "-i", "-w", str(os.getpid())])
    for sequence, local, names in sequences:
        for arm in args.arms.split(","):
            run_arm(args.star, arm, sequence, local, names, args.work, args.out, args.smoke,
                    sequence == "moving")
        shutil.rmtree(local, ignore_errors=True)
    awake.terminate()
    subprocess.run([sys.executable, os.path.join(here, "analyze.py"), args.out])
    print("results:", args.out)


if __name__ == "__main__":
    main()
