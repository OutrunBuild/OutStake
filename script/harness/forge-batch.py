#!/usr/bin/env python3
"""Snapshot-batched serialized forge wrapper (ADR-0007 workflow)."""

import errno
import fcntl
import hashlib
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
import time
import traceback
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
FORGE = shutil.which("forge")


def _forge_identity():
    if not FORGE:
        return None
    resolved = Path(FORGE).resolve()
    try:
        st = resolved.stat()
        size = st.st_size
        mtime_ns = st.st_mtime_ns
    except OSError:
        size = 0
        mtime_ns = 0
    return {"path": str(resolved), "size": size, "mtime_ns": mtime_ns}


_raw_lock_base = (
    os.environ.get("FOUNDRY_SERIALIZE_LOCK_DIR")
    or os.environ.get("OUTSTAKE_FORGE_LOCK_DIR")
    or f"/tmp/outstake-forge-{os.getuid()}"
)
LOCK_BASE = Path(_raw_lock_base)
if FORGE:
    _root_hash = hashlib.sha256(str(ROOT).encode("utf-8")).hexdigest()[:16]
    _forge_hash = hashlib.sha256(
        json.dumps(_forge_identity(), sort_keys=True).encode("utf-8")
    ).hexdigest()[:16]
    STATE = LOCK_BASE / "roots" / f"{_root_hash}-{_forge_hash}"
else:
    STATE = LOCK_BASE / "roots" / "unknown"

EXCLUDED_DIRS = {"out", "cache", ".git", ".harness"}
ROOT_FILES = ("foundry.toml", "remappings.txt", ".env", ".env.example")
LAYOUT_ENV_KEYS = (
    "FOUNDRY_OUT",
    "FOUNDRY_CACHE_PATH",
    "FOUNDRY_SRC",
    "FOUNDRY_TEST",
    "FOUNDRY_SCRIPT",
    "FOUNDRY_LIBS",
    "FOUNDRY_LIB_PATHS",
    "FOUNDRY_ALLOW_PATHS",
    "FOUNDRY_FS_PERMISSIONS",
)
COMPILE_ENV_KEYS = (
    "FOUNDRY_PROFILE",
    "FOUNDRY_SRC",
    "FOUNDRY_TEST",
    "FOUNDRY_SCRIPT",
    "FOUNDRY_OUT",
    "FOUNDRY_CACHE_PATH",
    "FOUNDRY_LIBS",
    "FOUNDRY_LIB_PATHS",
    "FOUNDRY_SOLC",
    "FOUNDRY_SOLC_VERSION",
    "FOUNDRY_USE",
    "FOUNDRY_OPTIMIZER",
    "FOUNDRY_OPTIMIZER_RUNS",
    "FOUNDRY_VIA_IR",
    "FOUNDRY_EVM_VERSION",
    "FOUNDRY_EXTRA_OUTPUT",
    "FOUNDRY_EXTRA_OUTPUT_FILES",
    "FOUNDRY_IGNORED_ERROR_CODES",
    "FOUNDRY_DENY_WARNINGS",
    "FOUNDRY_REVERT_STRINGS",
    "FOUNDRY_METADATA",
    "FOUNDRY_USE_LITERAL_CONTENT",
    "FOUNDRY_AUTO_DETECT_SOLC",
    "FOUNDRY_OFFLINE",
    "FOUNDRY_BUILD_INFO",
    "FOUNDRY_DYNAMIC_TEST_LINKING",
    "FOUNDRY_LIBRARIES",
    "FOUNDRY_ALLOW_PATHS",
    "FOUNDRY_FS_PERMISSIONS",
)
TEST_BOOL_FLAGS = frozenset(
    {
        "--list",
        "-v",
        "-vv",
        "-vvv",
        "-vvvv",
        "-vvvvv",
        "-q",
        "--quiet",
        "--json",
        "--summary",
        "--gas-report",
        "--decode-internal",
        "--show-progress",
        "--no-progress",
    }
)
TEST_VALUE_FLAGS = frozenset(
    {
        "--match-path",
        "--match-contract",
        "--match-test",
        "--no-match-path",
        "--no-match-contract",
        "--no-match-test",
        "--fuzz-runs",
        "--fuzz-seed",
        "--fuzz-timeout",
        "--invariant-runs",
        "--invariant-depth",
        "--invariant-fail-on-revert",
        "--invariant-timeout",
        "--fork-url",
        "--fork-block-number",
        "--fork-chain-id",
        "--rpc-url",
        "--rpc-timeout",
        "--threads",
        "--jobs",
        "--verbosity",
    }
)
ID_PATTERN = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
SAFE_FORGE_SUBCOMMANDS = frozenset(
    {
        "build",
        "compile",
        "test",
        "script",
        "clean",
        "doc",
        "inspect",
        "snapshot",
        "coverage",
        "bind",
        "bind-json",
        "geiger",
        "tree",
        "create",
        "verify-contract",
        "flatten",
        "config",
        "fmt",
        "lint",
        "install",
        "update",
        "remove",
        "remappings",
        "selectors",
    }
)
REDACTED_HOLDER_MARKER = "<redacted holder>"
HOLDER_RECORD_RE = re.compile(r"pid (\d+) since (\d+): (.*)")
HOLDER_PREFIX_RE = re.compile(r"pid (\d+) since (\d+):")
BATCH_HOLDER_BODY_RE = re.compile(r"batch ([0-9]+-[0-9]+-[0-9a-f]{12}) \(([0-9]+) requests\)")
NEW_FINDINGS_MESSAGE = (
    "forge-serialize: NEW forge-lint findings beyond baseline (listed above); fix them, "
    "or re-snapshot as an explicit git-reviewed decision via: "
    "bash script/harness/forge-lint-baseline.sh regen --accept-new "
    "(or rehash --write for unchanged accepted findings)"
)


class SnapshotUnstable(Exception):
    pass


def _chmod700(path):
    try:
        os.chmod(str(path), 0o700)
    except OSError:
        pass


def open_lock_fd(path):
    path = str(path)
    flags = os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_CLOEXEC
    try:
        fd = os.open(path, flags, 0o600)
    except OSError as exc:
        raise RuntimeError(
            f"forge-serialize: cannot open lock/state file {path}: {exc}"
        ) from exc
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise RuntimeError(
                f"forge-serialize: lock/state file {path} is not a regular file"
            )
        if st.st_uid != os.getuid():
            raise RuntimeError(
                f"forge-serialize: lock/state file {path} is not owned by current user"
            )
        os.fchmod(fd, 0o600)
        final_st = os.fstat(fd)
        if not stat.S_ISREG(final_st.st_mode) or stat.S_IMODE(final_st.st_mode) != 0o600:
            raise RuntimeError(
                f"forge-serialize: lock/state file {path} permissions are not 0600"
            )
    except BaseException:
        try:
            os.close(fd)
        except OSError:
            pass
        raise
    return fd


def ensure_base_dirs():
    base = str(LOCK_BASE)
    try:
        st = os.lstat(base)
    except FileNotFoundError:
        try:
            os.makedirs(base, mode=0o700, exist_ok=True)
        except OSError as exc:
            raise RuntimeError(f"forge-serialize: cannot create lock base {base}: {exc}") from exc
        try:
            st = os.lstat(base)
        except OSError as exc:
            raise RuntimeError(
                f"forge-serialize: cannot inspect lock base {base} after create: {exc}"
            ) from exc
    except OSError as exc:
        raise RuntimeError(f"forge-serialize: cannot inspect lock base {base}: {exc}") from exc
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
        raise RuntimeError(f"forge-serialize: lock base {base} is not a real directory")
    if st.st_uid != os.getuid():
        raise RuntimeError(f"forge-serialize: lock base {base} is not owned by current user")
    _chmod700(LOCK_BASE)
    exec_dir = LOCK_BASE / "exec"
    exec_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    _chmod700(exec_dir)


def ensure_state_dirs():
    ensure_base_dirs()
    roots_dir = LOCK_BASE / "roots"
    roots_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    _chmod700(roots_dir)
    STATE.mkdir(parents=True, exist_ok=True, mode=0o700)
    _chmod700(STATE)
    for sub in ("requests", "snapshots", "latest", "logs"):
        sub_dir = STATE / sub
        sub_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
        _chmod700(sub_dir)


def pid_alive(pid):
    if not isinstance(pid, int) or pid <= 0 or pid > 0x7FFFFFFF:
        return False
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except OSError:
        return False


def safe_subcommand_token(args):
    sub = args[0] if args else ""
    if sub in SAFE_FORGE_SUBCOMMANDS:
        return sub
    return "forge"


def _holder_pid(text):
    try:
        return int(text)
    except ValueError:
        return -1


def _safe_holder_record(line):
    match = HOLDER_RECORD_RE.fullmatch(line)
    if not match:
        return None
    body = match.group(3)
    if body not in SAFE_FORGE_SUBCOMMANDS and body != "forge":
        if not BATCH_HOLDER_BODY_RE.fullmatch(body):
            return None
    return line, _holder_pid(match.group(1))


def read_holder(lock_path):
    try:
        with open(str(lock_path), "r", encoding="utf-8", errors="replace") as fh:
            line = fh.readline().rstrip("\n")
    except OSError:
        line = ""
    if not line.strip():
        return "not recorded"
    safe = _safe_holder_record(line)
    if safe is not None:
        holder, pid = safe
    else:
        match = HOLDER_PREFIX_RE.match(line)
        if match:
            pid = _holder_pid(match.group(1))
            holder = (
                f"pid {match.group(1)} since {match.group(2)}: "
                f"{REDACTED_HOLDER_MARKER}"
            )
        else:
            pid = -1
            holder = REDACTED_HOLDER_MARKER
    if pid_alive(pid):
        return holder
    return f"{holder} (record stale: pid gone)"


def write_holder_fd(fd, record):
    data = record.encode("utf-8", errors="surrogateescape")
    try:
        os.lseek(fd, 0, os.SEEK_SET)
        os.ftruncate(fd, 0)
        view = memoryview(data)
        while view:
            written = os.write(fd, view)
            if written <= 0:
                break
            view = view[written:]
    except OSError:
        pass


def try_flock(fd):
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return True
    except OSError as exc:
        if exc.errno in (errno.EAGAIN, errno.EWOULDBLOCK, errno.EACCES):
            return False
        raise


def norm_rc(rc):
    return rc if rc >= 0 else 128 - rc


def write_json_atomic(path, data):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix="." + path.name + ".", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(data, fh)
            fh.write("\n")
        os.replace(tmp, str(path))
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def read_json(path):
    try:
        with open(str(path), "r", encoding="utf-8") as fh:
            return json.load(fh)
    except (OSError, ValueError):
        return None


def write_log(batch_id, name, text):
    log_dir = STATE / "logs" / batch_id
    log_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    _chmod700(log_dir)
    (log_dir / name).write_text(text, encoding="utf-8")


def _write_stream(stream, text):
    if not text:
        return
    stream.write(text)
    if not text.endswith("\n"):
        stream.write("\n")
    stream.flush()


def _lint_exit_code(status, log, stream):
    if status is None:
        return 0
    try:
        code = int(status)
    except (TypeError, ValueError):
        return 1
    if code == 0:
        return 0
    if code == 1:
        _write_stream(stream, log)
        sys.stderr.write(NEW_FINDINGS_MESSAGE + "\n")
        sys.stderr.flush()
        return 1
    if code == 2:
        _write_stream(sys.stderr, log)
        return 2
    return code


def _walk_input_files(base, top_dirs, only_sol=False):
    entries = []
    for top in top_dirs:
        top_path = base / top
        if not top_path.is_dir():
            continue
        for walk_root, dirs, files in os.walk(str(top_path), followlinks=False):
            dirs[:] = sorted(d for d in dirs if d not in EXCLUDED_DIRS)
            for fname in files:
                if fname in EXCLUDED_DIRS:
                    continue
                if only_sol and not fname.endswith(".sol"):
                    continue
                full = Path(walk_root) / fname
                try:
                    rel = full.relative_to(base).as_posix()
                except ValueError:
                    continue
                entries.append(rel)
    return entries


def _hash_input_entries(h, base, entries):
    for rel in sorted(set(entries)):
        h.update(rel.encode("utf-8", errors="surrogateescape"))
        h.update(b"\0")
        try:
            with open(str(base / rel), "rb") as fh:
                h.update(fh.read())
        except OSError:
            h.update(b"<unreadable>")


def _lib_sol_entries(lib_path):
    entries = []
    lib_path = Path(lib_path)
    if not lib_path.is_dir():
        return entries
    for walk_root, dirs, files in os.walk(str(lib_path), followlinks=False):
        dirs[:] = sorted(
            d
            for d in dirs
            if d not in EXCLUDED_DIRS and not os.path.islink(os.path.join(walk_root, d))
        )
        for fname in sorted(files):
            if fname in EXCLUDED_DIRS:
                continue
            full = os.path.join(walk_root, fname)
            if not os.path.isfile(full):
                continue
            rel = os.path.relpath(full, str(lib_path)).replace(os.sep, "/")
            entries.append((rel, full))
    entries.sort()
    return entries


def _copy_lib_tree(src_lib, dst_lib):
    src_lib = Path(src_lib)
    dst_lib = Path(dst_lib)
    if not src_lib.is_dir():
        return
    dst_lib.mkdir(parents=True, exist_ok=True, mode=0o700)
    for rel, full in _lib_sol_entries(src_lib):
        dest = dst_lib / rel
        dest.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        shutil.copy2(full, str(dest), follow_symlinks=True)


def _update_lib_fingerprint(h, base):
    lib_path = Path(base) / "lib"
    for rel, full in _lib_sol_entries(lib_path):
        h.update(rel.encode("utf-8", errors="surrogateescape"))
        h.update(b"\0")
        try:
            with open(full, "rb") as fh:
                while True:
                    chunk = fh.read(1 << 20)
                    if not chunk:
                        break
                    h.update(chunk)
        except OSError:
            h.update(b"<unreadable>")
        h.update(b"\0")


def content_fingerprint(base):
    base = Path(base)
    h = hashlib.sha256()
    entries = _walk_input_files(base, ("src", "test", "script", "docs"))
    for name in ROOT_FILES:
        if (base / name).is_file():
            entries.append(name)
    _hash_input_entries(h, base, entries)
    _update_lib_fingerprint(h, base)
    return h.hexdigest()


def source_fingerprint(base):
    base = Path(base)
    h = hashlib.sha256()
    entries = _walk_input_files(base, ("src", "test", "script"), only_sol=True)
    for name in ("foundry.toml", "remappings.txt", ".env"):
        if (base / name).is_file():
            entries.append(name)
    _hash_input_entries(h, base, entries)
    _update_lib_fingerprint(h, base)
    return h.hexdigest()


def _normalize_compile_env(compile_env):
    if not isinstance(compile_env, dict):
        return {}
    return {str(k): str(v) for k, v in compile_env.items()}


def current_compile_env():
    return {k: os.environ[k] for k in COMPILE_ENV_KEYS if k in os.environ}


def compile_key_for(compile_env):
    return hashlib.sha256(
        json.dumps(_normalize_compile_env(compile_env), sort_keys=True).encode("utf-8")
    ).hexdigest()


def compile_fingerprint(base, compile_env=None):
    if compile_env is None:
        compile_env = current_compile_env()
    h = hashlib.sha256()
    h.update(source_fingerprint(base).encode("ascii"))
    h.update(b"\0")
    h.update(
        json.dumps(_normalize_compile_env(compile_env), sort_keys=True).encode("utf-8")
    )
    h.update(b"\0")
    h.update(json.dumps(_forge_identity(), sort_keys=True).encode("utf-8"))
    return h.hexdigest()


def _iter_cache_artifact_infos(cache_data):
    files = cache_data.get("files") if isinstance(cache_data, dict) else None
    if not isinstance(files, dict):
        return
    for file_entry in files.values():
        if not isinstance(file_entry, dict):
            continue
        artifacts = file_entry.get("artifacts")
        if not isinstance(artifacts, dict):
            continue
        for contract_entry in artifacts.values():
            if not isinstance(contract_entry, dict):
                continue
            for version_entry in contract_entry.values():
                if not isinstance(version_entry, dict):
                    continue
                for info in version_entry.values():
                    if isinstance(info, dict):
                        yield info


def _valid_build_id(build_id):
    return (
        isinstance(build_id, str)
        and bool(build_id)
        and "/" not in build_id
        and ID_PATTERN.match(build_id) is not None
    )


def _cache_build_ids(cache_file):
    data = read_json(cache_file)
    if not isinstance(data, dict):
        return set()
    build_ids = set()
    for info in _iter_cache_artifact_infos(data):
        build_id = info.get("build_id")
        if _valid_build_id(build_id):
            build_ids.add(build_id)
    return build_ids


def _snapshot_cache_ready(snap_repo):
    snap_repo = Path(snap_repo)
    data = read_json(snap_repo / "cache" / "solidity-files-cache.json")
    if not isinstance(data, dict):
        return False
    files = data.get("files")
    if not isinstance(files, dict) or not files:
        return False
    build_ids = set()
    for info in _iter_cache_artifact_infos(data):
        path = info.get("path")
        if not isinstance(path, str) or not path:
            return False
        if not (snap_repo / "out" / path).is_file():
            return False
        build_id = info.get("build_id")
        if _valid_build_id(build_id):
            build_ids.add(build_id)
    if not build_ids:
        return False
    for build_id in build_ids:
        if not (snap_repo / "out" / "build-info" / f"{build_id}.json").is_file():
            return False
    return True


def _copy_state_tree(src, dst):
    src_path = Path(src)
    out_root = src_path if src_path.name == "out" else src_path / "out"

    def ignore(dirpath, names):
        ignored = []
        for name in names:
            if name == "build-info" and Path(dirpath) == out_root:
                ignored.append(name)
            elif name.startswith(".") and ".tmp-" in name:
                ignored.append(name)
        return ignored

    shutil.copytree(
        str(src),
        str(dst),
        symlinks=True,
        copy_function=shutil.copy2,
        dirs_exist_ok=True,
        ignore=ignore,
    )


def _seed_build_info(src_repo, snap_repo):
    src_repo = Path(src_repo)
    snap_repo = Path(snap_repo)
    cache_file = snap_repo / "cache" / "solidity-files-cache.json"
    if not cache_file.is_file():
        return
    for build_id in sorted(_cache_build_ids(cache_file)):
        src = src_repo / "out" / "build-info" / f"{build_id}.json"
        dst = snap_repo / "out" / "build-info" / f"{build_id}.json"
        if dst.exists() or dst.is_symlink() or not src.is_file():
            continue
        dst.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        try:
            os.link(str(src), str(dst))
        except OSError:
            shutil.copy2(str(src), str(dst))


def prune_build_info(snap_repo=None):
    build_info_dir = ROOT / "out" / "build-info"
    if not build_info_dir.is_dir():
        return
    keep = set(_cache_build_ids(ROOT / "cache" / "solidity-files-cache.json"))
    if snap_repo is not None:
        keep.update(
            _cache_build_ids(Path(snap_repo) / "cache" / "solidity-files-cache.json")
        )
    try:
        entries = list(build_info_dir.iterdir())
    except OSError:
        return
    regular = []
    for entry in entries:
        try:
            if entry.is_symlink() or entry.is_dir():
                continue
        except OSError:
            continue
        name = entry.name
        if name.startswith(".") and ".tmp-" in name:
            try:
                entry.unlink()
            except OSError:
                pass
        elif name.endswith(".json"):
            regular.append(entry)
    newest = None
    newest_mtime = None
    for path in regular:
        try:
            mtime = path.stat().st_mtime_ns
        except OSError:
            continue
        if (
            newest is None
            or mtime > newest_mtime
            or (mtime == newest_mtime and path.name > newest.name)
        ):
            newest = path
            newest_mtime = mtime
    if newest is not None:
        keep.add(newest.stem)
    if not keep:
        return
    for path in regular:
        if path.stem in keep:
            continue
        try:
            path.unlink()
        except OSError:
            pass


def _snapshot_metadata(
    compile_key, batch_id, snapshot, content_fp, source_fp, compile_fp
):
    return {
        "fingerprint": compile_fp,
        "source_fingerprint": source_fp,
        "content_fingerprint": content_fp,
        "compile_fingerprint": compile_fp,
        "compile_key": compile_key,
        "batch_id": batch_id,
        "snapshot": snapshot,
        "created": int(time.time()),
    }


def write_legacy_metadata():
    if has_layout_override():
        return
    build_info_dir = ROOT / "out" / "build-info"
    try:
        if not any(p.is_file() for p in build_info_dir.glob("*.json")):
            return
    except OSError:
        return
    compile_env = current_compile_env()
    compile_key = compile_key_for(compile_env)
    source_fp = source_fingerprint(ROOT)
    content_fp = content_fingerprint(ROOT)
    compile_fp = compile_fingerprint(ROOT, compile_env)
    metadata = _snapshot_metadata(
        compile_key,
        f"legacy-{os.getpid()}-{int(time.time())}",
        str(ROOT),
        content_fp,
        source_fp,
        compile_fp,
    )
    write_json_atomic(ROOT / "out" / "forge-serialize-snapshot.json", metadata)
    prune_build_info()


def legacy_run_command(args, lock_fd=None):
    pass_fds = (lock_fd,) if lock_fd is not None else ()
    if any(arg in ("--help", "-h", "--version", "-V") for arg in args):
        return norm_rc(
            subprocess.run([FORGE] + list(args), pass_fds=pass_fds).returncode
        )
    sub = args[0] if args else ""
    if sub in ("build", "compile"):
        cmd = list(args)
        if "--no-lint" not in cmd[1:]:
            cmd = [cmd[0], "--no-lint"] + cmd[1:]
        rc = norm_rc(subprocess.run([FORGE] + cmd, pass_fds=pass_fds).returncode)
        if rc == 0:
            lint_script = ROOT / "script" / "harness" / "forge-lint-baseline.sh"
            proc = subprocess.run(
                ["bash", str(lint_script), "check"],
                stdout=subprocess.PIPE,
                pass_fds=pass_fds,
            )
            lint_status = norm_rc(proc.returncode)
            lint_out = proc.stdout.decode("utf-8", errors="replace") if proc.stdout else ""
            rc = _lint_exit_code(lint_status, lint_out, sys.stdout)
    else:
        rc = norm_rc(
            subprocess.run([FORGE] + list(args), pass_fds=pass_fds).returncode
        )
    if rc == 0 and sub in ("build", "compile", "script", "test"):
        write_legacy_metadata()
    return rc


def legacy_direct(args):
    ensure_base_dirs()
    lock_path = LOCK_BASE / "outstake-forge.lock"
    fd = open_lock_fd(lock_path)
    hb_stop = None
    hb_thread = None
    try:
        if not try_flock(fd):
            holder = read_holder(lock_path)
            sys.stderr.write(
                f"forge-serialize: another wrapped forge invocation is running (holder: {holder}); "
                f"waiting on lock {lock_path}. This is normal serialization, not a hang — "
                "the call proceeds once the prior invocation finishes.\n"
            )
            sys.stderr.flush()
            hb_stop = threading.Event()

            def heartbeat():
                elapsed = 0
                while not hb_stop.wait(15):
                    elapsed += 15
                    sys.stderr.write(
                        f"forge-serialize: still waiting on lock, {elapsed}s elapsed "
                        f"(holder: {read_holder(lock_path)}) ...\n"
                    )
                    sys.stderr.flush()

            hb_thread = threading.Thread(target=heartbeat, daemon=True)
            hb_thread.start()
            fcntl.flock(fd, fcntl.LOCK_EX)
            hb_stop.set()
            hb_thread.join(timeout=1.0)
            hb_thread = None
        write_holder_fd(
            fd,
            f"pid {os.getpid()} since {int(time.time())}: {safe_subcommand_token(args)}\n",
        )
        return legacy_run_command(args, fd)
    finally:
        if hb_stop is not None:
            hb_stop.set()
        if hb_thread is not None and hb_thread.is_alive():
            try:
                hb_thread.join(timeout=1.0)
            except Exception:
                pass
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
        except OSError:
            pass
        try:
            os.close(fd)
        except OSError:
            pass


def enqueue_request(mode, compile_env, compile_key):
    ensure_state_dirs()
    reqid = f"{time.time_ns()}-{os.getpid()}-{uuid.uuid4().hex[:8]}"
    tmp_dir = STATE / "requests" / f".tmp-{reqid}"
    final_dir = STATE / "requests" / reqid
    try:
        tmp_dir.mkdir(mode=0o700, parents=True, exist_ok=False)
        request = {
            "id": reqid,
            "mode": mode,
            "compile_env": compile_env,
            "compile_key": compile_key,
            "pid": os.getpid(),
            "created": time.time(),
        }
        write_json_atomic(tmp_dir / "request.json", request)
        os.rename(str(tmp_dir), str(final_dir))
    except BaseException:
        shutil.rmtree(str(tmp_dir), ignore_errors=True)
        raise
    return final_dir, reqid


def list_pending():
    req_root = STATE / "requests"
    pending = []
    if not req_root.is_dir():
        return pending
    try:
        entries = list(req_root.iterdir())
    except OSError:
        return pending
    required = ("id", "mode", "compile_env", "compile_key", "pid", "created")
    for entry in entries:
        try:
            if not entry.is_dir() or entry.is_symlink() or entry.name.startswith("."):
                continue
            if (entry / "result.json").exists():
                continue
            req_file = entry / "request.json"
            if not req_file.is_file():
                continue
            data = read_json(req_file)
            if not isinstance(data, dict):
                continue
            if any(k not in data for k in required):
                continue
            if not isinstance(data.get("id"), str) or data.get("mode") not in ("build", "test"):
                continue
            if not ID_PATTERN.match(data["id"]) or data["id"] != entry.name:
                continue
            if not isinstance(data.get("compile_env"), dict):
                continue
            if not isinstance(data.get("compile_key"), str):
                continue
            if not isinstance(data.get("pid"), int):
                continue
            if not pid_alive(data.get("pid")):
                continue
            if not isinstance(data.get("created"), (int, float)):
                continue
            data["_dir"] = entry
            pending.append(data)
        except OSError:
            continue
    return pending


def count_pending():
    req_root = STATE / "requests"
    if not req_root.is_dir():
        return 0
    count = 0
    try:
        entries = list(req_root.iterdir())
    except OSError:
        return 0
    for entry in entries:
        try:
            if not entry.is_dir() or entry.name.startswith("."):
                continue
            if (entry / "request.json").is_file() and not (entry / "result.json").exists():
                count += 1
        except OSError:
            continue
    return count


def _is_latest_snapshot(snap_dir, latest_snapshots):
    snap_abs = os.path.abspath(str(snap_dir))
    repo_abs = os.path.abspath(str(snap_dir / "repo"))
    snap_path = Path(snap_abs)
    for raw in latest_snapshots:
        try:
            p = Path(os.path.abspath(str(raw)))
        except (OSError, ValueError):
            continue
        if str(p) in (snap_abs, repo_abs):
            return True
        if snap_path in p.parents:
            return True
    return False


def cleanup_state():
    now = time.time()
    req_root = STATE / "requests"
    if req_root.is_dir():
        try:
            entries = list(req_root.iterdir())
        except OSError:
            entries = []
        for entry in entries:
            try:
                if not entry.is_dir() or entry.is_symlink():
                    continue
                if entry.name.startswith("."):
                    try:
                        mtime = entry.stat().st_mtime
                    except OSError:
                        continue
                    if now - mtime > 24 * 3600:
                        shutil.rmtree(str(entry), ignore_errors=True)
                    continue
                result_path = entry / "result.json"
                if result_path.exists():
                    try:
                        mtime = result_path.stat().st_mtime
                    except OSError:
                        mtime = now
                    if now - mtime > 6 * 3600:
                        shutil.rmtree(str(entry), ignore_errors=True)
                else:
                    req_file = entry / "request.json"
                    data = read_json(req_file) if req_file.is_file() else None
                    if (
                        isinstance(data, dict)
                        and isinstance(data.get("pid"), int)
                        and not pid_alive(data["pid"])
                    ):
                        shutil.rmtree(str(entry), ignore_errors=True)
                        continue
                    try:
                        mtime = (req_file if req_file.exists() else entry).stat().st_mtime
                    except OSError:
                        mtime = now
                    if now - mtime > 24 * 3600:
                        shutil.rmtree(str(entry), ignore_errors=True)
            except OSError:
                continue

    logs_root = STATE / "logs"
    if logs_root.is_dir():
        try:
            log_entries = list(logs_root.iterdir())
        except OSError:
            log_entries = []
        for entry in log_entries:
            try:
                newest = entry.stat().st_mtime
                if entry.is_dir() and not entry.is_symlink():
                    for walk_root, dirs, files in os.walk(str(entry), followlinks=False):
                        for name in dirs + files:
                            try:
                                mt = os.stat(os.path.join(walk_root, name)).st_mtime
                            except OSError:
                                continue
                            if mt > newest:
                                newest = mt
                if now - newest > 7 * 24 * 3600:
                    if entry.is_dir() and not entry.is_symlink():
                        shutil.rmtree(str(entry), ignore_errors=True)
                    else:
                        entry.unlink()
            except OSError:
                continue

    latest_snapshots = []
    latest_root = STATE / "latest"
    if latest_root.is_dir():
        try:
            latest_files = list(latest_root.glob("*.json"))
        except OSError:
            latest_files = []
        for latest_file in latest_files:
            data = read_json(latest_file)
            if isinstance(data, dict):
                snap = data.get("snapshot")
                if snap:
                    latest_snapshots.append(str(snap))

    snap_root = STATE / "snapshots"
    if snap_root.is_dir():
        try:
            snap_dirs = list(snap_root.iterdir())
        except OSError:
            snap_dirs = []
        for snap_dir in snap_dirs:
            try:
                if not snap_dir.is_dir() or snap_dir.is_symlink():
                    continue
                live_ref = False
                refs_dir = snap_dir / "refs"
                if refs_dir.is_dir():
                    try:
                        refs = list(refs_dir.iterdir())
                    except OSError:
                        refs = []
                    for ref in refs:
                        rfd = None
                        try:
                            if not ref.is_file() or ref.is_symlink():
                                continue
                            live = False
                            rfd = os.open(str(ref), os.O_RDWR)
                            try:
                                fcntl.flock(rfd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                            except OSError as exc:
                                if exc.errno in (
                                    errno.EAGAIN,
                                    errno.EWOULDBLOCK,
                                    errno.EACCES,
                                ):
                                    live = True
                                else:
                                    raise
                            if not live:
                                try:
                                    os.lseek(rfd, 0, os.SEEK_SET)
                                    raw_ref = os.read(rfd, 128)
                                    text = raw_ref.decode("utf-8", errors="replace").strip()
                                    pid = int(text.split()[0]) if text else -1
                                except (OSError, ValueError, IndexError):
                                    pid = -1
                                if pid_alive(pid):
                                    live = True
                                else:
                                    try:
                                        ref.unlink()
                                    except OSError:
                                        pass
                            if live:
                                live_ref = True
                        except OSError:
                            continue
                        finally:
                            if rfd is not None:
                                try:
                                    fcntl.flock(rfd, fcntl.LOCK_UN)
                                except OSError:
                                    pass
                                try:
                                    os.close(rfd)
                                except OSError:
                                    pass
                if live_ref:
                    continue
                if _is_latest_snapshot(snap_dir, latest_snapshots):
                    continue
                shutil.rmtree(str(snap_dir), ignore_errors=True)
            except OSError:
                continue


def create_stable_snapshot(batch_id):
    snap_dir = STATE / "snapshots" / batch_id
    snap_repo = snap_dir / "repo"
    if snap_dir.exists() or snap_dir.is_symlink():
        shutil.rmtree(str(snap_dir), ignore_errors=True)
    snap_dir.mkdir(parents=True, mode=0o700)
    (snap_dir / "refs").mkdir(mode=0o700, exist_ok=True)
    last_error = None
    for attempt in range(20):
        if snap_repo.exists() or snap_repo.is_symlink():
            shutil.rmtree(str(snap_repo), ignore_errors=True)
        try:
            snap_repo.mkdir(mode=0o700)
            for dirname in ("src", "test", "script", "docs"):
                src_dir = ROOT / dirname
                if src_dir.is_dir():
                    shutil.copytree(
                        str(src_dir),
                        str(snap_repo / dirname),
                        symlinks=True,
                        copy_function=shutil.copy2,
                    )
            for name in ROOT_FILES:
                src_file = ROOT / name
                if src_file.is_file():
                    shutil.copy2(str(src_file), str(snap_repo / name))
            baseline = ROOT / "script" / "harness" / "forge-lint-baseline.json"
            if baseline.is_file():
                harness_dir = snap_repo / "script" / "harness"
                harness_dir.mkdir(parents=True, exist_ok=True)
                shutil.copy2(str(baseline), str(harness_dir / "forge-lint-baseline.json"))
            lib_dst = snap_repo / "lib"
            if lib_dst.exists() or lib_dst.is_symlink():
                if lib_dst.is_dir() and not lib_dst.is_symlink():
                    shutil.rmtree(str(lib_dst), ignore_errors=True)
                else:
                    lib_dst.unlink()
            _copy_lib_tree(ROOT / "lib", lib_dst)
            fp_snap = content_fingerprint(snap_repo)
            fp_live = content_fingerprint(ROOT)
            if fp_snap == fp_live:
                return snap_dir, snap_repo, fp_snap
            last_error = f"content fingerprint mismatch (snapshot {fp_snap}, live {fp_live})"
        except (OSError, shutil.Error) as exc:
            last_error = str(exc)
        if attempt < 19:
            time.sleep(0.1)
    shutil.rmtree(str(snap_dir), ignore_errors=True)
    raise SnapshotUnstable(
        "forge-serialize: snapshot copy did not stabilize after 20 attempts"
        + (f": {last_error}" if last_error else "")
    )


def rewrite_snapshot_cache_paths(snap_repo):
    snap_repo = Path(snap_repo)
    cache_file = snap_repo / "cache" / "solidity-files-cache.json"
    if not cache_file.is_file():
        return
    try:
        text = cache_file.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError):
        return
    updated = re.sub(
        re.escape(str(LOCK_BASE))
        + r"/roots/[^/\"\\\s]+/snapshots/[^/\"\\\s]+/repo",
        lambda _m: str(snap_repo),
        text,
    )
    updated = re.sub(
        r"/tmp/outstake-forge-[^/\"\\\s]+/roots/[^/\"\\\s]+/snapshots/[^/\"\\\s]+/repo",
        lambda _m: str(snap_repo),
        updated,
    )
    updated = updated.replace(str(ROOT), str(snap_repo))
    if updated != text:
        cache_file.write_text(updated, encoding="utf-8")


def publish_and_record(batch_id, compile_key, snap_repo, content_fp, source_fp, compile_fp):
    snap_repo = Path(snap_repo)
    src_dir = snap_repo / "out" / "build-info"
    dst_dir = ROOT / "out" / "build-info"
    build_infos = []
    if src_dir.is_dir():
        build_infos = [src for src in sorted(src_dir.glob("*.json")) if src.is_file()]
    snap_cache_ids = _cache_build_ids(snap_repo / "cache" / "solidity-files-cache.json")
    if snap_cache_ids:
        build_infos = [p for p in build_infos if p.stem in snap_cache_ids]
    if not build_infos and not _snapshot_cache_ready(snap_repo):
        return
    dst_dir.mkdir(parents=True, exist_ok=True)
    for src in build_infos:
        dst = dst_dir / src.name
        if dst.is_file():
            continue
        tmp = dst_dir / f".{src.name}.tmp-{os.getpid()}-{uuid.uuid4().hex}"
        try:
            try:
                os.link(str(src), str(tmp))
            except OSError:
                shutil.copy2(str(src), str(tmp))
            os.replace(str(tmp), str(dst))
        except BaseException:
            try:
                os.unlink(str(tmp))
            except OSError:
                pass
            raise
    metadata = _snapshot_metadata(
        compile_key, batch_id, str(snap_repo), content_fp, source_fp, compile_fp
    )
    write_json_atomic(ROOT / "out" / "forge-serialize-snapshot.json", metadata)
    write_json_atomic(
        STATE / "latest" / f"{compile_key}.json",
        {
            key: value
            for key, value in metadata.items()
            if key not in ("compile_key", "created")
        },
    )
    prune_build_info(snap_repo)


def _result_fields(state=None, **overrides):
    fields = {
        "status": 1,
        "snapshot": "",
        "batch_id": "",
        "build_log": "",
        "lint_status": None,
        "lint_log": "",
        "reused": False,
        "fingerprint": "",
        "source_fingerprint": "",
        "content_fingerprint": "",
        "compile_fingerprint": "",
    }
    if state is not None:
        for key in fields:
            if key in state:
                fields[key] = state[key]
    fields.update(overrides)
    return fields


def coordinate():
    cleanup_state()
    pending = list_pending()
    if not pending:
        try:
            (STATE / "current.json").unlink(missing_ok=True)
        except OSError:
            pass
        return
    pending.sort(
        key=lambda r: (
            float(r.get("created", 0)),
            int(r.get("pid", 0)),
            str(r.get("id", "")),
        )
    )
    compile_key = str(pending[0].get("compile_key", ""))
    group = [r for r in pending if str(r.get("compile_key", "")) == compile_key]
    batch_id = f"{int(time.time())}-{os.getpid()}-{uuid.uuid4().hex[:12]}"
    batch_started = time.time()
    current_data = {
        "batch_id": batch_id,
        "phase": "preparing",
        "requests": len(group),
        "pid": os.getpid(),
        "started": batch_started,
    }
    try:
        write_json_atomic(STATE / "current.json", current_data)
    except OSError:
        pass

    compile_fd = None
    hb_stop = threading.Event()
    hb_thread = None
    hb_phase = {"phase": "waiting for compile lock"}
    hb_start = time.time()
    fresh_snap_dir = None
    published = False
    state = _result_fields(batch_id=batch_id)

    def set_phase(phase, hb=None):
        current_data["phase"] = phase
        try:
            write_json_atomic(STATE / "current.json", current_data)
        except OSError:
            pass
        if hb is not None:
            hb_phase["phase"] = hb

    def hb_loop():
        while not hb_stop.wait(15):
            elapsed = int(time.time() - hb_start)
            sys.stderr.write(
                f"forge-serialize: batch {batch_id} {hb_phase['phase']}, elapsed {elapsed}s ...\n"
            )
            sys.stderr.flush()

    def stop_heartbeat():
        nonlocal hb_thread
        hb_stop.set()
        if hb_thread is not None:
            try:
                hb_thread.join(timeout=1.0)
            except Exception:
                pass
            hb_thread = None

    try:
        ensure_state_dirs()
        compile_env = _normalize_compile_env(group[0].get("compile_env"))
        batch_env = {k: v for k, v in os.environ.items() if not k.startswith("FOUNDRY_")}
        batch_env.update(compile_env)
        lock_isolated = bool(
            os.environ.get("FOUNDRY_SERIALIZE_LOCK_DIR")
            or os.environ.get("OUTSTAKE_FORGE_LOCK_DIR")
        )
        latest_path = STATE / "latest" / f"{compile_key}.json"
        latest = read_json(latest_path)
        if not isinstance(latest, dict):
            latest = None
        compile_lock_path = LOCK_BASE / "outstake-forge.lock"
        compile_fd = open_lock_fd(compile_lock_path)
        hb_thread = threading.Thread(target=hb_loop, daemon=True)
        hb_thread.start()
        if not try_flock(compile_fd):
            sys.stderr.write(
                f"forge-serialize: batch {batch_id} waiting for compile lock "
                f"(holder: {read_holder(compile_lock_path)}), elapsed 0s ...\n"
            )
            sys.stderr.flush()
            fcntl.flock(compile_fd, fcntl.LOCK_EX)
        write_holder_fd(
            compile_fd,
            f"pid {os.getpid()} since {int(time.time())}: batch {batch_id} ({len(group)} requests)\n",
        )
        set_phase("snapshotting", "preparing snapshot")
        reused = False
        snap_dir = None
        snap_repo = None
        snap_content_fp = ""
        snap_source_fp = ""
        snap_compile_fp = ""
        latest_content_fp = ""
        latest_compile_fp = ""
        latest_source_fp = ""
        latest_snap_path = None
        if latest is not None:
            raw_content = latest.get("content_fingerprint")
            if raw_content:
                latest_content_fp = str(raw_content)
            raw_compile = latest.get("compile_fingerprint")
            if raw_compile:
                latest_compile_fp = str(raw_compile)
            elif latest.get("fingerprint"):
                latest_compile_fp = str(latest["fingerprint"])
            raw_source = latest.get("source_fingerprint")
            if isinstance(raw_source, str) and raw_source:
                latest_source_fp = raw_source
            lsnap = latest.get("snapshot")
            if lsnap:
                latest_snap_path = Path(str(lsnap))
        latest_valid = (
            latest is not None
            and latest_snap_path is not None
            and latest_snap_path.is_dir()
        )
        if latest_valid and not latest_source_fp:
            try:
                latest_source_fp = source_fingerprint(latest_snap_path)
            except OSError:
                latest_source_fp = ""
        if latest_valid and not latest_source_fp:
            latest_valid = False
        if not latest_valid:
            latest_snap_path = None
        direct_reuse = False
        latest_lib_frozen = False
        if latest_valid:
            latest_lib = latest_snap_path / "lib"
            latest_lib_frozen = latest_lib.is_dir() and not latest_lib.is_symlink()
        if latest_valid and latest_lib_frozen and latest_content_fp:
            try:
                live_content_fp = content_fingerprint(ROOT)
            except OSError:
                live_content_fp = ""
            if live_content_fp and latest_content_fp == live_content_fp:
                direct_reuse = True
        if direct_reuse:
            reused = True
            snap_repo = latest_snap_path
            snap_dir = latest_snap_path.parent
            snap_content_fp = latest_content_fp
            snap_source_fp = latest_source_fp
            snap_compile_fp = latest_compile_fp
        else:
            snap_dir, snap_repo, snap_content_fp = create_stable_snapshot(batch_id)
            fresh_snap_dir = snap_dir
            snap_source_fp = source_fingerprint(snap_repo)
            snap_compile_fp = compile_fingerprint(snap_repo, compile_env)
            seeded_any = False
            seed_src_repo = None
            if latest_valid:
                for sub in ("out", "cache"):
                    src = latest_snap_path / sub
                    dst = snap_repo / sub
                    if src.is_dir():
                        try:
                            _copy_state_tree(src, dst)
                        except (OSError, shutil.Error) as exc:
                            raise RuntimeError(
                                f"forge-serialize: failed to seed snapshot {sub} from latest snapshot {src}: {exc}"
                            ) from exc
                        seeded_any = True
                if seeded_any:
                    seed_src_repo = latest_snap_path
            else:
                # Isolated lock dirs (tests) must not copy main worktree out/cache.
                if not lock_isolated:
                    for sub in ("out", "cache"):
                        src = ROOT / sub
                        dst = snap_repo / sub
                        if src.is_dir():
                            try:
                                _copy_state_tree(src, dst)
                            except (OSError, shutil.Error) as exc:
                                raise RuntimeError(
                                    f"forge-serialize: failed to seed snapshot {sub} from worktree {src}: {exc}"
                                ) from exc
                            seeded_any = True
                    if seeded_any:
                        seed_src_repo = ROOT
            rewrite_snapshot_cache_paths(snap_repo)
            if seed_src_repo is not None:
                _seed_build_info(seed_src_repo, snap_repo)
            skip_compile = (
                latest_valid
                and seeded_any
                and bool(latest_compile_fp)
                and latest_compile_fp == snap_compile_fp
                and _snapshot_cache_ready(snap_repo)
            )
            if skip_compile:
                reused = True
                state["status"] = 0
            else:
                set_phase("compiling", "compiling")
                proc = subprocess.run(
                    [FORGE, "build", "--no-lint"],
                    cwd=str(snap_repo),
                    env=batch_env,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.STDOUT,
                    pass_fds=(compile_fd,),
                )
                compile_status = norm_rc(proc.returncode)
                build_log = proc.stdout.decode("utf-8", errors="replace") if proc.stdout else ""
                state["build_log"] = build_log
                state["status"] = compile_status
                write_log(batch_id, "build.log", build_log)
                if compile_status == 0:
                    set_phase("publishing", "publishing")
                    publish_and_record(
                        batch_id,
                        compile_key,
                        snap_repo,
                        snap_content_fp,
                        snap_source_fp,
                        snap_compile_fp,
                    )
                    published = True
                    fresh_snap_dir = None
        if reused:
            state["status"] = 0
            set_phase("publishing", "publishing")
            publish_and_record(
                batch_id,
                compile_key,
                snap_repo,
                snap_content_fp,
                snap_source_fp,
                snap_compile_fp,
            )
            published = True
            fresh_snap_dir = None
        stop_heartbeat()
        state["snapshot"] = str(snap_repo)
        state["fingerprint"] = snap_compile_fp
        state["source_fingerprint"] = snap_source_fp
        state["content_fingerprint"] = snap_content_fp
        state["compile_fingerprint"] = snap_compile_fp
        state["reused"] = bool(reused)
        if state["status"] == 0 and any(r.get("mode") == "build" for r in group):
            set_phase("linting", "linting")
            baseline_src = ROOT / "script" / "harness" / "forge-lint-baseline.json"
            if baseline_src.is_file():
                harness_dir = snap_repo / "script" / "harness"
                harness_dir.mkdir(parents=True, exist_ok=True)
                shutil.copy2(str(baseline_src), str(harness_dir / "forge-lint-baseline.json"))
            proc = subprocess.run(
                ["bash", "script/harness/forge-lint-baseline.sh", "check"],
                cwd=str(snap_repo),
                env=batch_env,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                pass_fds=(compile_fd,),
            )
            lint_status = norm_rc(proc.returncode)
            lint_log = proc.stdout.decode("utf-8", errors="replace") if proc.stdout else ""
            state["lint_status"] = lint_status
            state["lint_log"] = lint_log
            write_log(batch_id, "lint.log", lint_log)
        set_phase("writing-results", "writing results")
        for req in group:
            result_fields = _result_fields(state)
            if state["status"] == 0:
                refs_dir = snap_dir / "refs"
                refs_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
                ref_path = refs_dir / str(req.get("id", ""))
                ref_path.write_text(str(req.get("pid", 0)), encoding="utf-8")
            write_json_atomic(req["_dir"] / "result.json", result_fields)
    except Exception:
        err_log = traceback.format_exc()
        try:
            write_log(batch_id, "build.log", err_log)
        except OSError:
            pass
        if fresh_snap_dir is not None and not published:
            shutil.rmtree(str(fresh_snap_dir), ignore_errors=True)
        fail_fields = _result_fields(
            state,
            status=1,
            build_log=err_log,
            lint_status=None,
            lint_log="",
            reused=False,
        )
        for req in group:
            try:
                write_json_atomic(req["_dir"] / "result.json", fail_fields)
            except OSError:
                pass
    finally:
        stop_heartbeat()
        if compile_fd is not None:
            try:
                fcntl.flock(compile_fd, fcntl.LOCK_UN)
            except OSError:
                pass
            try:
                os.close(compile_fd)
            except OSError:
                pass
        try:
            (STATE / "current.json").unlink(missing_ok=True)
        except OSError:
            pass


def print_waiter_heartbeat(wait_start):
    pending = count_pending()
    current = read_json(STATE / "current.json")
    batch_id = "none"
    phase = "queued"
    elapsed = int(max(0.0, time.time() - wait_start))
    if isinstance(current, dict):
        if current.get("batch_id"):
            batch_id = str(current["batch_id"])
        if current.get("phase"):
            phase = str(current["phase"])
        started = current.get("started")
        if isinstance(started, (int, float)):
            elapsed = int(max(0.0, time.time() - float(started)))
    sys.stderr.write(
        f"forge-serialize: waiting for batch compile (batch {batch_id}, "
        f"phase {phase}, pending {pending}, elapsed {elapsed}s) ...\n"
    )
    sys.stderr.flush()


def wait_for_result(req_dir, reqid):
    result_path = req_dir / "result.json"
    coord_path = STATE / "coord.lock"
    wait_start = time.time()
    last_heartbeat = wait_start
    while not result_path.exists():
        fd = None
        acquired = False
        try:
            ensure_state_dirs()
            fd = open_lock_fd(coord_path)
            if try_flock(fd):
                acquired = True
                try:
                    coordinate()
                except Exception:
                    traceback.print_exc(file=sys.stderr)
                finally:
                    try:
                        fcntl.flock(fd, fcntl.LOCK_UN)
                    except OSError:
                        pass
                    try:
                        os.close(fd)
                    except OSError:
                        pass
                    fd = None
        finally:
            if fd is not None:
                try:
                    os.close(fd)
                except OSError:
                    pass
        if acquired and result_path.exists():
            continue
        now = time.time()
        if now - last_heartbeat >= 15:
            print_waiter_heartbeat(wait_start)
            last_heartbeat = now
        if not result_path.exists():
            time.sleep(0.2)
    for _ in range(5):
        data = read_json(result_path)
        if isinstance(data, dict):
            return data
        time.sleep(0.05)
    raise RuntimeError(f"forge-serialize: unreadable batch result {result_path}")


def run_test_in_snapshot(snapshot, test_args, ref_path=None):
    ensure_base_dirs()
    exec_dir = LOCK_BASE / "exec"
    slot0 = open_lock_fd(exec_dir / "slot0")
    try:
        slot1 = open_lock_fd(exec_dir / "slot1")
    except BaseException:
        try:
            os.close(slot0)
        except OSError:
            pass
        raise
    ref_fd = None
    try:
        if ref_path is not None:
            try:
                ref_fd = os.open(str(ref_path), os.O_RDWR)
            except OSError as exc:
                sys.stderr.write(
                    f"forge-serialize: cannot open snapshot ref {ref_path}: {exc}\n"
                )
                sys.stderr.flush()
                return 1
            fcntl.flock(ref_fd, fcntl.LOCK_EX)
        held_slot = None
        if try_flock(slot0):
            held_slot = slot0
        elif try_flock(slot1):
            held_slot = slot1
        else:
            sys.stderr.write(
                "forge-serialize: both test execution slots busy (2 running); "
                "waiting for a free slot ...\n"
            )
            sys.stderr.flush()
            while held_slot is None:
                if try_flock(slot0):
                    held_slot = slot0
                elif try_flock(slot1):
                    held_slot = slot1
                else:
                    time.sleep(0.05)
        pass_fds = [held_slot]
        if ref_fd is not None:
            pass_fds.append(ref_fd)
        return norm_rc(
            subprocess.run(
                [FORGE, "test"] + list(test_args),
                cwd=str(snapshot),
                env=os.environ.copy(),
                pass_fds=tuple(pass_fds),
            ).returncode
        )
    finally:
        if ref_fd is not None:
            try:
                fcntl.flock(ref_fd, fcntl.LOCK_UN)
            except OSError:
                pass
            try:
                os.close(ref_fd)
            except OSError:
                pass
        for sfd in (slot0, slot1):
            try:
                fcntl.flock(sfd, fcntl.LOCK_UN)
            except OSError:
                pass
            try:
                os.close(sfd)
            except OSError:
                pass


def batch_main(mode, req_args):
    ensure_state_dirs()
    compile_env = current_compile_env()
    compile_key = compile_key_for(compile_env)
    req_dir, reqid = enqueue_request(mode, compile_env, compile_key)
    have_result = False
    snapshot = ""
    try:
        result = wait_for_result(req_dir, reqid)
        have_result = True
        snapshot = str(result.get("snapshot") or "")
        try:
            status = int(result.get("status", 1))
        except (TypeError, ValueError):
            status = 1
        build_log = result.get("build_log") or ""
        if status != 0:
            _write_stream(sys.stderr, build_log)
            return status
        if mode == "build":
            _write_stream(sys.stdout, build_log)
            return _lint_exit_code(
                result.get("lint_status"), result.get("lint_log") or "", sys.stdout
            )
        if not snapshot or not Path(snapshot).is_dir():
            sys.stderr.write(f"forge-serialize: compiled snapshot missing: {snapshot}\n")
            sys.stderr.flush()
            return 1
        return run_test_in_snapshot(
            snapshot, req_args, Path(snapshot).parent / "refs" / reqid
        )
    finally:
        if have_result:
            if snapshot:
                try:
                    (Path(snapshot).parent / "refs" / reqid).unlink(missing_ok=True)
                except OSError:
                    pass
            shutil.rmtree(str(req_dir), ignore_errors=True)


def is_batchable_test_args(args):
    i = 0
    total = len(args)
    while i < total:
        arg = args[i]
        if arg in TEST_BOOL_FLAGS:
            i += 1
            continue
        if arg in TEST_VALUE_FLAGS:
            if i + 1 >= total or args[i + 1].startswith("-"):
                return False
            i += 2
            continue
        if arg.startswith("--") and "=" in arg:
            name, _value = arg.split("=", 1)
            if name in TEST_VALUE_FLAGS:
                i += 1
                continue
        return False
    return True


def _dotenv_keys(path):
    keys = set()
    try:
        with open(str(path), "r", encoding="utf-8", errors="replace") as fh:
            for raw in fh:
                line = raw.strip()
                if not line or line.startswith("#"):
                    continue
                if line.startswith("export "):
                    line = line[len("export "):].lstrip()
                if "=" not in line:
                    continue
                key = line.split("=", 1)[0].strip()
                if key:
                    keys.add(key)
    except FileNotFoundError:
        return keys
    except OSError:
        return None
    return keys


def has_layout_override():
    for key in LAYOUT_ENV_KEYS:
        if os.environ.get(key):
            return True
    keys = _dotenv_keys(ROOT / ".env")
    if keys is None:
        return True
    return any(key in LAYOUT_ENV_KEYS for key in keys)


def main():
    args = sys.argv[1:]
    if args == ["--print-source-fingerprint"]:
        sys.stdout.write(source_fingerprint(ROOT) + "\n")
        return 0
    if not FORGE:
        sys.stderr.write("forge-serialize: forge not found in PATH\n")
        sys.stderr.flush()
        return 127
    sub = args[0] if args else ""
    if sub in ("fmt", "config", "lint"):
        os.execvp(FORGE, [FORGE] + args)
    if not args:
        return legacy_direct(args)
    if has_layout_override():
        return legacy_direct(args)
    if sub == "test":
        if not is_batchable_test_args(args[1:]):
            return legacy_direct(args)
        return batch_main("test", args[1:])
    if sub in ("build", "compile"):
        if all(arg in ("--no-lint", "--skip-lint") for arg in args[1:]):
            return batch_main("build", args[1:])
        return legacy_direct(args)
    return legacy_direct(args)


if __name__ == "__main__":
    sys.exit(main())
