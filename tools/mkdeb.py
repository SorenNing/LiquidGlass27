#!/usr/bin/env python3
"""Cross-platform deterministic .deb builder (avoids macOS ar Mach-O stripping)."""
import os
import sys
import time
import gzip
import tarfile
import io


def ar_member(name: str, data: bytes, mtime: int) -> bytes:
    name_b = name.encode("ascii")[:16].ljust(16, b" ")
    mtime_b = f"{mtime:<12d}".encode("ascii")[:12]
    uid_b = b"0     "
    gid_b = b"0     "
    mode_b = b"100644  "
    size_b = f"{len(data):<10d}".encode("ascii")[:10]
    header = name_b + mtime_b + uid_b + gid_b + mode_b + size_b + b"`\n"
    assert len(header) == 60
    pad = b"\n" if (len(data) % 2 == 1) else b""
    return header + data + pad


def make_targz(src_dir: str, mtime: int) -> bytes:
    buf = io.BytesIO()
    with gzip.GzipFile(fileobj=buf, mode="wb", mtime=mtime) as gz:
        with tarfile.open(fileobj=gz, mode="w") as tf:
            for root, dirs, files in os.walk(src_dir):
                dirs.sort()
                files.sort()
                for d in dirs:
                    full = os.path.join(root, d)
                    rel = "./" + os.path.relpath(full, src_dir).replace(os.sep, "/")
                    ti = tf.gettarinfo(full, arcname=rel)
                    ti.uid = 0
                    ti.gid = 0
                    ti.uname = "root"
                    ti.gname = "wheel"
                    ti.mtime = mtime
                    tf.addfile(ti)
                for f in files:
                    full = os.path.join(root, f)
                    rel = "./" + os.path.relpath(full, src_dir).replace(os.sep, "/")
                    ti = tf.gettarinfo(full, arcname=rel)
                    ti.uid = 0
                    ti.gid = 0
                    ti.uname = "root"
                    ti.gname = "wheel"
                    ti.mtime = mtime
                    with open(full, "rb") as fp:
                        tf.addfile(ti, fp)
    return buf.getvalue()


def main():
    if len(sys.argv) != 3:
        print(f"Usage: {sys.argv[0]} <staging_dir> <output_deb>")
        sys.exit(1)

    staging = sys.argv[1]
    out_deb = sys.argv[2]
    debian_dir = os.path.join(staging, "DEBIAN")
    if not os.path.isdir(debian_dir):
        print(f"Missing DEBIAN directory in {staging}")
        sys.exit(1)

    mtime = int(time.time())
    control_tgz = make_targz(debian_dir, mtime)

    # Temporarily exclude DEBIAN when packing data.tar.gz
    tmp_data_dir = staging + "_data_tmp"
    if os.path.exists(tmp_data_dir):
        import shutil
        shutil.rmtree(tmp_data_dir)
    import shutil
    shutil.copytree(staging, tmp_data_dir, symlinks=True, ignore=shutil.ignore_patterns("DEBIAN"))
    data_tgz = make_targz(tmp_data_dir, mtime)
    shutil.rmtree(tmp_data_dir)

    with open(out_deb, "wb") as fp:
        fp.write(b"!<arch>\n")
        fp.write(ar_member("debian-binary", b"2.0\n", mtime))
        fp.write(ar_member("control.tar.gz", control_tgz, mtime))
        fp.write(ar_member("data.tar.gz", data_tgz, mtime))

    print(f"Built {out_deb} ({os.path.getsize(out_deb)} bytes)")


if __name__ == "__main__":
    main()
