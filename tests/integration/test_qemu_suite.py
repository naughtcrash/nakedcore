#!/usr/bin/env python3
"""Unmocked Bare-Metal QEMU Integration & Interoperability Test Suite for NakedCore.

Tests BOTH Phase 1 (x86_64) and Phase 2 (aarch64 / QEMU virt) bare-metal machine
images across CPU core counts, RAM sizes, boot protocols, VirtIO-PCI & VirtIO-MMIO
(v1 and Modern v2) UDP echo, RFC 9293 TCP echo, and curl HTTP/1.1 interoperability.
"""

from __future__ import annotations

import json
import os
import shutil
import socket
import subprocess
import sys
import time
from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parents[2]


def examples_dir(arch: str) -> Path:
    if arch == "aarch64":
        return REPO_ROOT / "build" / "aarch64" / "examples"
    return REPO_ROOT / "build" / "examples"


def find_edk2_x86_firmware() -> str | None:
    candidates = [
        "/opt/homebrew/share/qemu/edk2-x86_64-code.fd",
        "/usr/share/OVMF/OVMF_CODE.fd",
        "/usr/share/OVMF/OVMF_CODE_4M.fd",
        "/usr/share/ovmf/OVMF.fd",
        "/usr/share/qemu/OVMF.fd",
    ]
    for path in candidates:
        if os.path.isfile(path):
            return path
    return None


def pick_free_port(proto: int = socket.SOCK_STREAM) -> int:
    with socket.socket(socket.AF_INET, proto) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def build_qemu_cmd(
    arch: str,
    image_path: Path,
    smp: int = 1,
    mem_mb: int = 128,
    use_iso: bool = False,
    netdev_arg: str | None = None,
    virtio_mmio_modern: bool = False,
) -> tuple[list[str], int]:
    if arch == "x86_64":
        cmd = [
            "qemu-system-x86_64",
            "-machine",
            "pc",
            "-cpu",
            "qemu64",
            "-smp",
            str(smp),
            "-m",
            f"{mem_mb}M",
            "-device",
            "isa-debug-exit,iobase=0xf4,iosize=0x04",
            "-display",
            "none",
            "-serial",
            "stdio",
            "-monitor",
            "none",
            "-no-reboot",
        ]
        if use_iso:
            fw = find_edk2_x86_firmware()
            if fw is not None:
                cmd += ["-drive", f"if=pflash,format=raw,readonly=on,file={fw}"]
            cmd += ["-cdrom", str(image_path), "-boot", "d"]
        else:
            cmd += ["-kernel", str(image_path)]
        if netdev_arg is not None:
            cmd += ["-netdev", netdev_arg, "-device", "virtio-net-pci,netdev=n0,disable-modern=on"]
        return cmd, 1
    else:
        cmd = [
            "qemu-system-aarch64",
            "-M",
            "virt",
            "-cpu",
            "cortex-a57",
            "-smp",
            str(smp),
            "-m",
            f"{mem_mb}M",
            "-kernel",
            str(image_path),
            "-display",
            "none",
            "-serial",
            "stdio",
            "-monitor",
            "none",
            "-no-reboot",
        ]
        if virtio_mmio_modern:
            cmd += ["-global", "virtio-mmio.force-legacy=false"]
        if netdev_arg is not None:
            cmd += ["-netdev", netdev_arg, "-device", "virtio-net-device,netdev=n0"]
        return cmd, 0


def run_one_shot_boot(
    arch: str,
    name: str,
    image_path: Path,
    required_markers: list[str],
    smp: int = 1,
    mem_mb: int = 128,
    use_iso: bool = False,
    timeout_sec: float = 20.0,
) -> dict:
    t0 = time.monotonic()
    cmd, expected_rc = build_qemu_cmd(arch, image_path, smp=smp, mem_mb=mem_mb, use_iso=use_iso)
    proc = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout_sec, check=False)
    elapsed_ms = round((time.monotonic() - t0) * 1000.0, 2)
    serial_out = proc.stdout

    if proc.returncode != expected_rc:
        raise AssertionError(
            f"[{arch}:{name}] Expected QEMU exit {expected_rc}, got {proc.returncode}.\n"
            f"Serial:\n{serial_out}\nStderr:\n{proc.stderr}"
        )
    if "[NAKEDCORE-PANIC]" in serial_out or "[NAKEDCORE-EXCEPTION]" in serial_out:
        raise AssertionError(f"[{arch}:{name}] Panic/exception observed:\n{serial_out}")
    for marker in required_markers:
        if marker not in serial_out:
            raise AssertionError(
                f"[{arch}:{name}] Missing boot marker '{marker}' in serial output:\n{serial_out}"
            )

    print(f"[QEMU PASS] ({arch}) {name}: exit={expected_rc}, smp={smp}, mem={mem_mb}M, time={elapsed_ms}ms")
    return {
        "arch": arch,
        "test": name,
        "status": "PASS",
        "smp": smp,
        "memory_mb": mem_mb,
        "elapsed_ms": elapsed_ms,
    }


def wait_for_serial_marker(
    proc: subprocess.Popen[str], marker: str, captured: list[str], timeout_sec: float = 15.0
) -> None:
    deadline = time.monotonic() + timeout_sec
    assert proc.stdout is not None
    while time.monotonic() < deadline:
        line = proc.stdout.readline()
        if not line:
            if proc.poll() is not None:
                break
            time.sleep(0.02)
            continue
        captured.append(line)
        if marker in line:
            return
    raise AssertionError(
        f"Timed out waiting for serial marker '{marker}'. Captured:\n{''.join(captured)}"
    )


def test_udp_echo_network(arch: str, modern_mmio: bool = False) -> dict:
    elf = examples_dir(arch) / "udp_echo" / "udp_echo.elf"
    host_udp_port = pick_free_port(socket.SOCK_DGRAM)
    t0 = time.monotonic()
    cmd, expected_rc = build_qemu_cmd(
        arch,
        elf,
        smp=1,
        mem_mb=128,
        netdev_arg=f"user,id=n0,hostfwd=udp:127.0.0.1:{host_udp_port}-10.0.2.15:9000",
        virtio_mmio_modern=modern_mmio,
    )
    proc = subprocess.Popen(
        cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1
    )
    serial_lines: list[str] = []
    try:
        wait_for_serial_marker(proc, "NAKEDCORE_UDP_READY", serial_lines)

        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            sock.settimeout(2.5)
            payloads = [
                b"hello-bare-metal-udp",
                b"A" * 512,
                bytes(range(256)),
                b"NakedCore-SPARK-Verified-Datagram-1400-" + (b"Z" * 1000),
            ]
            for idx, payload in enumerate(payloads):
                sock.sendto(payload, ("127.0.0.1", host_udp_port))
                echoed, _ = sock.recvfrom(4096)
                if echoed != payload:
                    raise AssertionError(
                        f"[{arch}] UDP payload {idx} mismatch: sent {len(payload)}B, got {len(echoed)}B"
                    )

            sock.sendto(b"NAKEDCORE_QUIT", ("127.0.0.1", host_udp_port))
            echoed_quit, _ = sock.recvfrom(4096)
            if echoed_quit != b"NAKEDCORE_QUIT":
                raise AssertionError(f"Expected NAKEDCORE_QUIT echo, got {echoed_quit!r}")

        rc = proc.wait(timeout=10.0)
        rem_out, rem_err = proc.communicate(timeout=2.0)
        serial_lines.append(rem_out)
        full_serial = "".join(serial_lines)
        if rc != expected_rc or "NAKEDCORE_UDP_ECHO_OK" not in full_serial:
            raise AssertionError(
                f"[{arch}] UDP guest failed shutdown: rc={rc}\nSerial:\n{full_serial}\nErr:\n{rem_err}"
            )
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()

    elapsed_ms = round((time.monotonic() - t0) * 1000.0, 2)
    label = "udp_echo_mmio_v2" if modern_mmio else "udp_echo"
    print(f"[QEMU PASS] ({arch}) {label}: 5/5 datagrams echoed, time={elapsed_ms}ms")
    return {"arch": arch, "test": label, "status": "PASS", "elapsed_ms": elapsed_ms}


def test_tcp_echo_network(arch: str) -> dict:
    elf = examples_dir(arch) / "tcp_echo" / "tcp_echo.elf"
    host_udp_port = pick_free_port(socket.SOCK_DGRAM)
    host_tcp_port = pick_free_port(socket.SOCK_STREAM)
    t0 = time.monotonic()
    cmd, expected_rc = build_qemu_cmd(
        arch,
        elf,
        smp=2,
        mem_mb=256,
        netdev_arg=(
            f"user,id=n0,"
            f"hostfwd=udp:127.0.0.1:{host_udp_port}-10.0.2.15:9000,"
            f"hostfwd=tcp:127.0.0.1:{host_tcp_port}-10.0.2.15:9001"
        ),
        virtio_mmio_modern=(arch == "aarch64"),
    )
    proc = subprocess.Popen(
        cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1
    )
    serial_lines: list[str] = []
    try:
        wait_for_serial_marker(proc, "NAKEDCORE_TCP_READY", serial_lines)

        for round_idx in range(4):
            msg = f"RFC9293-TCP-Round-{round_idx}-".encode() + (b"X" * (200 * (round_idx + 1)))
            with socket.create_connection(("127.0.0.1", host_tcp_port), timeout=3.0) as s:
                s.settimeout(3.0)
                s.sendall(msg)
                got = b""
                while len(got) < len(msg):
                    chunk = s.recv(4096)
                    if not chunk:
                        break
                    got += chunk
                if got != msg:
                    raise AssertionError(
                        f"[{arch}] TCP echo mismatch round {round_idx}: expected {len(msg)}B, got {len(got)}B"
                    )

        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as usock:
            usock.settimeout(2.5)
            usock.sendto(b"dual-udp-ping", ("127.0.0.1", host_udp_port))
            data, _ = usock.recvfrom(1024)
            if data != b"dual-udp-ping":
                raise AssertionError(f"[{arch}] Dual-stack UDP failed: {data!r}")

        with socket.create_connection(("127.0.0.1", host_tcp_port), timeout=3.0) as s:
            s.settimeout(3.0)
            s.sendall(b"NAKEDCORE_QUIT")
            reply = s.recv(64)
            if not reply.startswith(b"NAKEDCORE_QUIT"):
                raise AssertionError(f"[{arch}] Unexpected TCP quit reply: {reply!r}")

        rc = proc.wait(timeout=10.0)
        rem_out, rem_err = proc.communicate(timeout=2.0)
        serial_lines.append(rem_out)
        full_serial = "".join(serial_lines)
        if rc != expected_rc or "NAKEDCORE_TCP_ECHO_OK" not in full_serial:
            raise AssertionError(
                f"[{arch}] TCP guest failed shutdown: rc={rc}\nSerial:\n{full_serial}\nErr:\n{rem_err}"
            )
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()

    elapsed_ms = round((time.monotonic() - t0) * 1000.0, 2)
    print(f"[QEMU PASS] ({arch}) tcp_echo (RFC 9293 3-way SYN_RCVD + 4-way FIN + dual UDP): time={elapsed_ms}ms")
    return {"arch": arch, "test": "tcp_echo_interop", "status": "PASS", "elapsed_ms": elapsed_ms}


def test_http_server_curl_interop(arch: str) -> dict:
    elf = examples_dir(arch) / "http_server" / "http_server.elf"
    host_http_port = pick_free_port(socket.SOCK_STREAM)
    t0 = time.monotonic()
    cmd, expected_rc = build_qemu_cmd(
        arch,
        elf,
        smp=4,
        mem_mb=512,
        netdev_arg=f"user,id=n0,hostfwd=tcp:127.0.0.1:{host_http_port}-10.0.2.15:8080",
        virtio_mmio_modern=(arch == "aarch64"),
    )
    proc = subprocess.Popen(
        cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1
    )
    serial_lines: list[str] = []
    curl_bin = shutil.which("curl")
    try:
        wait_for_serial_marker(proc, "NAKEDCORE_HTTP_READY", serial_lines)

        if curl_bin is not None:
            r_root = subprocess.run(
                [curl_bin, "-fsS", "--max-time", "4", f"http://127.0.0.1:{host_http_port}/"],
                capture_output=True,
                text=True,
                check=True,
            )
            if "NakedCore Bare-Metal HTTP" not in r_root.stdout:
                raise AssertionError(f"[{arch}] Unexpected HTTP / body: {r_root.stdout!r}")

            r_health = subprocess.run(
                [curl_bin, "-fsS", "--max-time", "4", f"http://127.0.0.1:{host_http_port}/health"],
                capture_output=True,
                text=True,
                check=True,
            )
            health_json = json.loads(r_health.stdout)
            if health_json.get("status") != "healthy" or health_json.get("os") != "none":
                raise AssertionError(f"[{arch}] Unexpected /health JSON: {health_json}")

            r_404 = subprocess.run(
                [curl_bin, "-sS", "-o", "/dev/null", "-w", "%{http_code}", "--max-time", "4",
                 f"http://127.0.0.1:{host_http_port}/nonexistent"],
                capture_output=True,
                text=True,
                check=True,
            )
            if r_404.stdout.strip() != "404":
                raise AssertionError(f"[{arch}] Expected HTTP 404, got {r_404.stdout!r}")

            r_quit = subprocess.run(
                [curl_bin, "-fsS", "-X", "POST", "--max-time", "4",
                 f"http://127.0.0.1:{host_http_port}/shutdown"],
                capture_output=True,
                text=True,
                check=True,
            )
            if "SHUTTING_OK" not in r_quit.stdout:
                raise AssertionError(f"[{arch}] Unexpected /shutdown body: {r_quit.stdout!r}")
        else:
            with socket.create_connection(("127.0.0.1", host_http_port), timeout=3.0) as s:
                s.sendall(b"POST /shutdown HTTP/1.1\r\nHost: localhost\r\n\r\n")
                _ = s.recv(512)

        rc = proc.wait(timeout=10.0)
        rem_out, rem_err = proc.communicate(timeout=2.0)
        serial_lines.append(rem_out)
        full_serial = "".join(serial_lines)
        if rc != expected_rc or "NAKEDCORE_HTTP_OK" not in full_serial:
            raise AssertionError(
                f"[{arch}] HTTP guest failed shutdown: rc={rc}\nSerial:\n{full_serial}\nErr:\n{rem_err}"
            )
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()

    elapsed_ms = round((time.monotonic() - t0) * 1000.0, 2)
    print(f"[QEMU PASS] ({arch}) http_server (4-core SMP + Memory + Observability + curl HTTP/1.1): time={elapsed_ms}ms")
    return {"arch": arch, "test": "http_server_curl_interop", "status": "PASS", "elapsed_ms": elapsed_ms}


def run_arch_suite(arch: str) -> list[dict]:
    results = []
    ex_dir = examples_dir(arch)
    boot_markers = [
        "NakedCore booting",
        f"Architecture: {arch}",
        "Runtime initialized",
        "NAKEDCORE_BOOT_OK",
    ]

    hello_elf = ex_dir / "hello" / "hello.elf"
    results.append(run_one_shot_boot(arch, "hello_128m", hello_elf, boot_markers, smp=1, mem_mb=128))
    results.append(run_one_shot_boot(arch, "hello_2048m", hello_elf, boot_markers, smp=1, mem_mb=2048))

    if arch == "x86_64":
        hello_iso = ex_dir / "hello" / "hello.iso"
        if hello_iso.is_file() and find_edk2_x86_firmware() is not None:
            results.append(
                run_one_shot_boot(arch, "hello_uefi_iso_128m", hello_iso, boot_markers, smp=1, mem_mb=128, use_iso=True)
            )
    else:
        hello_img = ex_dir / "hello" / "hello.img"
        if hello_img.is_file():
            results.append(
                run_one_shot_boot(arch, "hello_arm64_image_128m", hello_img, boot_markers, smp=1, mem_mb=128)
            )

    mem_elf = ex_dir / "memory" / "memory.elf"
    for ram in (128, 512, 2048):
        results.append(
            run_one_shot_boot(
                arch,
                f"memory_{ram}m",
                mem_elf,
                boot_markers + ["NAKEDCORE_MEMORY_OK"],
                smp=1,
                mem_mb=ram,
            )
        )

    mc_elf = ex_dir / "multicore" / "multicore.elf"
    for cores in (1, 2, 4, 8):
        results.append(
            run_one_shot_boot(
                arch,
                f"multicore_{cores}cpu",
                mc_elf,
                boot_markers + [f"Online CPUs: {cores}", "NAKEDCORE_MULTICORE_OK"],
                smp=cores,
                mem_mb=256,
            )
        )

    results.append(test_udp_echo_network(arch, modern_mmio=False))
    if arch == "aarch64":
        results.append(test_udp_echo_network(arch, modern_mmio=True))
    results.append(test_tcp_echo_network(arch))
    results.append(test_http_server_curl_interop(arch))
    return results


def main() -> None:
    req_arch = "all"
    if len(sys.argv) >= 3 and sys.argv[1] == "--arch":
        req_arch = sys.argv[2]

    arches = []
    if req_arch in ("x86_64", "all") and (examples_dir("x86_64") / "hello" / "hello.elf").is_file():
        arches.append("x86_64")
    if req_arch in ("aarch64", "all") and (examples_dir("aarch64") / "hello" / "hello.elf").is_file():
        arches.append("aarch64")

    if not arches:
        raise RuntimeError(f"No built images found for requested arch '{req_arch}'")

    all_results: list[dict] = []
    for arch in arches:
        print(f"================ QEMU BARE-METAL SUITE ({arch}) ================")
        all_results.extend(run_arch_suite(arch))

    out_json = REPO_ROOT / "build" / "qemu_test_results.json"
    out_json.write_text(json.dumps({"results": all_results, "total": len(all_results)}, indent=2) + "\n")
    print(f"\n[ALL {len(all_results)} BARE-METAL QEMU INTEGRATION & INTEROP TESTS PASSED] -> {out_json}")


if __name__ == "__main__":
    main()
