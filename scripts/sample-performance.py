#!/usr/bin/env python3
r"""Read CPU/RSS for this repository's running app; never launch it or operate its UI.

Example:
  python3 /Users/shun/project/github/spe-shun/dns-viewer/scripts/sample-performance.py \
    --pid 12345 --duration 60 --interval 0.5 \
    --output-dir /Users/shun/project/github/spe-shun/dns-viewer/build/performance/after-idle \
    --footprint

Use separate output directories for idle, expanded results and editor runs.
CPU interval values are derived from the process's cumulative CPU time. RSS is
resident memory, not physical footprint; --footprint additionally runs vmmap once.
"""

import argparse
import csv
import ctypes
import datetime as dt
import json
import math
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import time


ROOT = Path(__file__).resolve().parent.parent
OUTPUT_ROOT = ROOT / "build" / "performance"
BUNDLE_ID = "com.speshun.dns-viewer"
FIELDS = ["timestamp", "elapsed_seconds", "cpu_seconds", "interval_cpu_percent",
          "ps_cpu_percent", "rss_kib", "rss_mib"]


class SamplingError(RuntimeError):
    pass


def executable_path(pid):
    libproc = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)
    libproc.proc_pidpath.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32]
    libproc.proc_pidpath.restype = ctypes.c_int
    buffer = ctypes.create_string_buffer(4096)
    if libproc.proc_pidpath(pid, buffer, len(buffer)) <= 0:
        raise SamplingError("无法读取指定 PID 的可执行文件；进程可能已经退出。")
    return Path(buffer.value.decode()).resolve()


def validate_app(pid):
    path = executable_path(pid)
    if not path.is_relative_to(ROOT) or path.name != "DNS Viewer":
        raise SamplingError("指定 PID 不是本仓库生成的 DNS Viewer.app，已拒绝采样。")
    app = path.parent.parent.parent
    if app.suffix != ".app" or path.parent != app / "Contents" / "MacOS":
        raise SamplingError("指定 PID 不属于可识别的应用包，已拒绝采样。")
    try:
        with (app / "Contents" / "Info.plist").open("rb") as stream:
            bundle = plistlib.load(stream)
    except (OSError, plistlib.InvalidFileException) as error:
        raise SamplingError("无法验证应用包 Info.plist，已拒绝采样。") from error
    if bundle.get("CFBundleIdentifier") != BUNDLE_ID:
        raise SamplingError("应用包标识与 DNS Viewer 不符，已拒绝采样。")
    return path


def cpu_seconds(text):
    days = 0
    if "-" in text:
        days_text, text = text.split("-", 1)
        days = int(days_text)
    parts = text.split(":")
    value = 0.0
    for part in parts:
        value = value * 60 + float(part)
    return days * 86400 + value


def read_process(pid, expected_path, expected_start=None):
    if executable_path(pid) != expected_path:
        raise SamplingError("PID 对应的可执行文件已变化，已停止采样。")
    result = subprocess.run(
        ["/bin/ps", "-p", str(pid), "-o", "pid=,pcpu=,rss=,time=,lstart="],
        capture_output=True, text=True, timeout=5, check=False)
    values = result.stdout.strip().split(maxsplit=4)
    if result.returncode != 0 or len(values) != 5 or values[0] != str(pid):
        raise SamplingError("指定进程已退出或无法读取其统计信息。")
    start = values[4]
    if expected_start is not None and start != expected_start:
        raise SamplingError("指定 PID 已被新的进程复用，已停止采样。")
    return {"ps_cpu_percent": float(values[1]), "rss_kib": int(values[2]),
            "cpu_seconds": cpu_seconds(values[3]), "start": start}


def capture_footprint(pid, expected_path, expected_start, output):
    try:
        read_process(pid, expected_path, expected_start)
        result = subprocess.run(["/usr/bin/vmmap", "-summary", str(pid)],
                                capture_output=True, text=True, timeout=30, check=False)
        (output / "vmmap.txt").write_text(result.stdout + result.stderr)
        matches = re.findall(r"^Physical footprint(?: \(peak\))?:.*$", result.stdout, re.MULTILINE)
        return {"status": "ok" if result.returncode == 0 else "failed",
                "exit_code": result.returncode, "physical_footprint": matches,
                "report": "vmmap.txt"}
    except (SamplingError, OSError, subprocess.TimeoutExpired) as error:
        return {"status": "unavailable", "reason": str(error)}


def parse_args():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--pid", required=True, type=int, help="已运行的本仓库应用 PID")
    parser.add_argument("--duration", required=True, type=float, help="采样时长，秒")
    parser.add_argument("--interval", default=1.0, type=float, help="采样间隔，秒，默认 1")
    parser.add_argument("--output-dir", required=True, type=Path,
                        help="绝对输出目录，必须位于本仓库 build/performance 下")
    parser.add_argument("--footprint", action="store_true", help="结束后额外读取一次 vmmap -summary")
    args = parser.parse_args()
    if args.pid <= 0:
        parser.error("PID 必须为正整数。")
    if not math.isfinite(args.duration) or args.duration <= 0:
        parser.error("duration 必须为大于 0 的有限秒数。")
    if not math.isfinite(args.interval) or args.interval < 0.1:
        parser.error("interval 至少为 0.1 秒。")
    if not args.output_dir.is_absolute():
        parser.error("output-dir 必须是绝对路径。")
    args.output_dir = args.output_dir.resolve()
    if not args.output_dir.is_relative_to(OUTPUT_ROOT.resolve()):
        parser.error("output-dir 必须位于 " + str(OUTPUT_ROOT))
    for name in ["samples.csv", "summary.json", "vmmap.txt"]:
        if (args.output_dir / name).exists():
            parser.error("输出文件已存在，请使用新的输出目录：" + name)
    return args


def main():
    args = parse_args()
    path = validate_app(args.pid)
    first = read_process(args.pid, path)
    args.output_dir.mkdir(parents=True, exist_ok=True)
    rows = []
    status, reason = "completed", None
    started = time.monotonic()
    next_sample = started
    previous = None
    print("只读采样 PID " + str(args.pid) + " → " + str(args.output_dir), flush=True)
    with (args.output_dir / "samples.csv").open("x", newline="") as stream:
        writer = csv.DictWriter(stream, fieldnames=FIELDS)
        writer.writeheader()
        try:
            while True:
                now = time.monotonic()
                if now < next_sample:
                    time.sleep(next_sample - now)
                raw = first if not rows else read_process(args.pid, path, first["start"])
                elapsed = time.monotonic() - started
                cpu = None
                if previous is not None:
                    cpu = max(0, raw["cpu_seconds"] - previous["cpu_seconds"]) / max(0.001, elapsed - previous["elapsed_seconds"]) * 100
                row = {"timestamp": dt.datetime.now().astimezone().isoformat(timespec="milliseconds"),
                       "elapsed_seconds": round(elapsed, 4), "cpu_seconds": raw["cpu_seconds"],
                       "interval_cpu_percent": round(cpu, 3) if cpu is not None else None,
                       "ps_cpu_percent": raw["ps_cpu_percent"], "rss_kib": raw["rss_kib"],
                       "rss_mib": round(raw["rss_kib"] / 1024, 3)}
                rows.append(row)
                writer.writerow(row)
                stream.flush()
                previous = row
                if elapsed >= args.duration:
                    break
                next_sample = min(started + args.duration, time.monotonic() + args.interval)
        except KeyboardInterrupt:
            status, reason = "interrupted", "用户中断，已保留现有样本。"
        except (SamplingError, OSError, subprocess.SubprocessError) as error:
            status, reason = "stopped", str(error)
    if not rows:
        raise SamplingError("未取得样本；采样已停止。")
    elapsed = rows[-1]["elapsed_seconds"] - rows[0]["elapsed_seconds"]
    cpu_values = [row["interval_cpu_percent"] for row in rows if row["interval_cpu_percent"] is not None]
    summary = {
        "pid": args.pid, "executable": str(path), "process_started": first["start"],
        "status": status, "reason": reason, "requested_duration_seconds": args.duration,
        "requested_interval_seconds": args.interval, "sample_count": len(rows),
        "measured_duration_seconds": round(elapsed, 4),
        "cpu_interval_peak_percent": max(cpu_values) if cpu_values else None,
        "cpu_average_percent": round((rows[-1]["cpu_seconds"] - rows[0]["cpu_seconds"]) / elapsed * 100, 3) if elapsed > 0 else None,
        "ps_cpu_peak_percent": max(row["ps_cpu_percent"] for row in rows),
        "rss_start_mib": rows[0]["rss_mib"], "rss_end_mib": rows[-1]["rss_mib"],
        "rss_peak_mib": max(row["rss_mib"] for row in rows),
        "notes": "CPU 可超过 100%（多核）。interval CPU 来自累计 CPU 时间差；ps CPU 是系统滚动估计。RSS 不等同于 physical footprint。",
    }
    if args.footprint and status == "completed":
        summary["footprint"] = capture_footprint(args.pid, path, first["start"], args.output_dir)
    with (args.output_dir / "summary.json").open("x") as stream:
        json.dump(summary, stream, ensure_ascii=False, indent=2)
        stream.write("\n")
    print(json.dumps(summary, ensure_ascii=False, indent=2))
    return 0 if status == "completed" else 2


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (SamplingError, OSError, subprocess.SubprocessError) as error:
        print("采样未开始：" + str(error), file=sys.stderr)
        sys.exit(1)
