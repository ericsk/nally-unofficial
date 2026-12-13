#!/usr/bin/env python3
"""Verify and package Nally.app into a distributable macOS zip archive with SHA-256 checksum."""

from __future__ import annotations

import argparse
import hashlib
import os
import platform
import plistlib
import subprocess
import sys
from pathlib import Path


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            digest.update(chunk)
    return digest.hexdigest()


def detect_architecture(bundle_path: Path, executable_name: str) -> str:
    binary_path = bundle_path / "Contents" / "MacOS" / executable_name
    if binary_path.is_file():
        result = subprocess.run(
            ["/usr/bin/lipo", "-archs", str(binary_path)],
            capture_output=True,
            text=True,
            check=False,
        )
        if result.returncode == 0:
            archs = result.stdout.strip().split()
            if len(archs) > 1:
                return "universal"
            if len(archs) == 1:
                return archs[0]
    return platform.machine() or "arm64"


def verify_codesign(bundle_path: Path) -> None:
    print(f"[VERIFY] Checking code signature for {bundle_path.name} ...")
    verify_proc = subprocess.run(
        ["/usr/bin/codesign", "--verify", "--deep", "--strict", "--verbose=2", str(bundle_path)],
        capture_output=True,
        text=True,
        check=False,
    )
    if verify_proc.returncode != 0:
        raise RuntimeError(
            f"codesign verification failed for {bundle_path}:\n{verify_proc.stderr.strip()}"
        )

    ent_proc = subprocess.run(
        ["/usr/bin/codesign", "-d", "--entitlements", "-", "--xml", str(bundle_path)],
        capture_output=True,
        check=False,
    )
    if ent_proc.returncode != 0:
        raise RuntimeError(
            f"Failed to inspect entitlements for {bundle_path}:\n"
            f"{ent_proc.stderr.decode('utf-8', errors='replace').strip()}"
        )

    xml_payload = ent_proc.stdout.strip()
    if xml_payload:
        entitlements = plistlib.loads(xml_payload)
        if entitlements.get("com.apple.security.get-task-allow") is True:
            raise RuntimeError(
                f"Release artifact {bundle_path} MUST NOT embed com.apple.security.get-task-allow=true"
            )

    info_proc = subprocess.run(
        ["/usr/bin/codesign", "-dv", str(bundle_path)],
        capture_output=True,
        text=True,
        check=False,
    )
    sig_details = info_proc.stderr
    if "runtime" not in sig_details:
        raise RuntimeError(
            f"Release artifact {bundle_path} does not have Hardened Runtime enabled:\n{sig_details.strip()}"
        )
    print("[VERIFY] Code signature valid, Hardened Runtime enabled, get-task-allow absent.")


def package_bundle(bundle_path: Path, output_dir: Path) -> Path:
    info_plist_path = bundle_path / "Contents" / "Info.plist"
    if not info_plist_path.is_file():
        raise FileNotFoundError(f"Missing Info.plist at {info_plist_path}")

    verify_codesign(bundle_path)

    with info_plist_path.open("rb") as fh:
        plist = plistlib.load(fh)

    bundle_name = plist.get("CFBundleName") or bundle_path.stem
    executable_name = plist.get("CFBundleExecutable") or bundle_name
    short_version = plist.get("CFBundleShortVersionString") or plist.get("CFBundleVersion") or "dev"
    arch_label = detect_architecture(bundle_path, executable_name)

    output_dir.mkdir(parents=True, exist_ok=True)
    archive_path = output_dir / f"{bundle_name}-{short_version}-{arch_label}.zip"
    if archive_path.exists():
        archive_path.unlink()

    print(f"[PACK] Archiving {bundle_path.name} ({arch_label}) -> {archive_path} ...")
    subprocess.run(
        [
            "/usr/bin/ditto",
            "-c",
            "-k",
            "--sequesterRsrc",
            "--keepParent",
            str(bundle_path),
            str(archive_path),
        ],
        check=True,
    )

    checksum = sha256_file(archive_path)
    checksum_path = archive_path.with_suffix(".zip.sha256")
    checksum_path.write_text(f"{checksum}  {archive_path.name}\n", encoding="utf-8")

    size_bytes = archive_path.stat().st_size
    print(f"[PACK] Size:   {size_bytes:,} bytes")
    print(f"[PACK] SHA256: {checksum}")
    print(f"[PACK] Done! Artifacts written to {output_dir}")
    return archive_path


def main() -> int:
    parser = argparse.ArgumentParser(description="Verify and package Nally.app for macOS distribution.")
    parser.add_argument("bundle", type=Path, help="Path to built Nally.app bundle")
    parser.add_argument(
        "--output-dir",
        type=Path,
        default=Path.cwd() / "build" / "dist",
        help="Directory for generated zip and checksum (default: ./build/dist)",
    )
    args = parser.parse_args()

    bundle_path = args.bundle.resolve()
    if not bundle_path.is_dir():
        print(f"Error: bundle not found at {bundle_path}", file=sys.stderr)
        return 1

    try:
        package_bundle(bundle_path, args.output_dir.resolve())
    except RuntimeError as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    os.umask(0o022)
    sys.exit(main())
