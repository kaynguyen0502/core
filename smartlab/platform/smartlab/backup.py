"""Sao lưu cơ sở dữ liệu tự động mỗi ngày.

- SQLite: chép bằng API sao lưu của SQLite (an toàn khi web / tiến trình nền đang ghi), kiểm tra, nén .gz.
- MySQL : mysqldump --single-transaction, nén .gz.
- Giữ `keep_days` ngày gần nhất; chép thêm một bản ra thư mục thứ hai (ổ cứng ngoài / ổ mạng) nếu có cấu hình.
- Trạng thái lần sao lưu gần nhất ghi ở <thư mục sao lưu>/trang-thai.json (trang Cài đặt → Sao lưu, /api/status).
- Lỗi: thử lại sau 60 phút; báo Zalo một lần mỗi ngày.
"""
import gzip
import json
import logging
import os
import re
import shutil
import sqlite3
import subprocess
import tempfile
from contextlib import closing
from datetime import datetime, timedelta, timezone
from urllib.parse import unquote, urlparse

from . import config

log = logging.getLogger("smartlab.backup")
NAME_RE = re.compile(r"^smartlab-(\d{4}-\d{2}-\d{2})(?:-\d{4})?\.(db|sql)\.gz$")
RETRY_MIN = 60


def _utcnow():
    return datetime.now(timezone.utc).replace(tzinfo=None)


def _local(now_utc):
    from .records import to_local
    return to_local(now_utc)


def backup_dir(cfg):
    return (cfg.get("dir") or "").strip() or config.BACKUP_DIR


def status_path(cfg):
    return os.path.join(backup_dir(cfg), "trang-thai.json")


def read_status(cfg):
    try:
        with open(status_path(cfg), encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def _write_status(cfg, st):
    os.makedirs(backup_dir(cfg), exist_ok=True)
    tmp = status_path(cfg) + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(st, f, ensure_ascii=False, indent=1)
    os.replace(tmp, status_path(cfg))


def list_backups(folder):
    """[(tên, kích thước byte, ngày)] mới nhất trước."""
    out = []
    try:
        names = os.listdir(folder)
    except OSError:
        return out
    for n in names:
        m = NAME_RE.match(n)
        if m:
            out.append((n, os.path.getsize(os.path.join(folder, n)), m.group(1)))
    return sorted(out, key=lambda x: x[0], reverse=True)


# ---------------------------------------------------------------- tạo bản sao lưu
def _sqlite_path(url):
    p = url.split("///", 1)[1] if "///" in url else ""
    return os.path.abspath(unquote(p.split("?", 1)[0]))


def _gzip(src, dst):
    with open(src, "rb") as fi, gzip.open(dst, "wb", compresslevel=6) as fo:
        shutil.copyfileobj(fi, fo, 1024 * 1024)


def _dump_sqlite(url, dst_gz, tmpdir):
    src = _sqlite_path(url)
    if not os.path.isfile(src):
        raise RuntimeError(f"không thấy file CSDL {src}")
    raw = os.path.join(tmpdir, "copy.db")
    # closing(): phải đóng hẳn kết nối, nếu không Windows khóa file (WinError 32) khi xóa thư mục tạm
    with closing(sqlite3.connect(src, timeout=30)) as a, closing(sqlite3.connect(raw)) as b:
        a.backup(b, pages=2000, sleep=0.05)
    with closing(sqlite3.connect(raw)) as b:
        ok = b.execute("PRAGMA quick_check").fetchone()[0]
    if ok != "ok":
        raise RuntimeError(f"bản sao kiểm tra lỗi: {ok}")
    _gzip(raw, dst_gz)


def _mysqldump_bin():
    cand = config.MYSQLDUMP or shutil.which("mysqldump") or ""
    if not cand or not (os.path.isfile(cand) or shutil.which(cand)):
        raise RuntimeError("không tìm thấy mysqldump (đặt SMARTLAB_MYSQLDUMP trong .env)")
    return cand


def _dump_mysql(url, dst_gz, tmpdir):
    u = urlparse(url.replace("mysql+pymysql://", "mysql://", 1))
    raw = os.path.join(tmpdir, "dump.sql")
    args = [_mysqldump_bin(), "--single-transaction", "--quick", "--routines", "--default-character-set=utf8mb4",
            "-h", u.hostname or "localhost", "-P", str(u.port or 3306), "-u", unquote(u.username or ""),
            f"--result-file={raw}", u.path.lstrip("/")]
    env = {**os.environ, "MYSQL_PWD": unquote(u.password or "")}
    r = subprocess.run(args, env=env, capture_output=True, text=True, timeout=1800)
    if r.returncode != 0 or not os.path.isfile(raw) or os.path.getsize(raw) == 0:
        raise RuntimeError("mysqldump lỗi: " + (r.stderr or "").strip()[-300:])
    _gzip(raw, dst_gz)


def prune(folder, keep_days, today):
    """Xóa bản cũ hơn keep_days ngày; luôn giữ ít nhất 3 bản mới nhất."""
    cutoff = (today - timedelta(days=max(1, int(keep_days)) - 1)).isoformat()
    removed = 0
    for i, (n, _, day) in enumerate(list_backups(folder)):
        if i >= 3 and day < cutoff:
            try:
                os.remove(os.path.join(folder, n))
                removed += 1
            except OSError:
                log.warning("Không xóa được bản cũ %s", n)
    return removed


def make_backup(cfg, now_utc=None, url=None, suffix=""):
    """Tạo một bản sao lưu ngay. -> dict trạng thái. Lỗi -> RuntimeError/OSError."""
    now_utc = now_utc or _utcnow()
    url = url or config.DATABASE_URL
    day = _local(now_utc).date()
    folder = backup_dir(cfg)
    os.makedirs(folder, exist_ok=True)
    ext = "db" if url.startswith("sqlite") else "sql"
    name = f"smartlab-{day.isoformat()}{suffix}.{ext}.gz"
    dst = os.path.join(folder, name)
    for old in os.listdir(folder):                    # thư mục tạm sót lại từ lần lỗi trước
        if old.startswith(".dang-sao-luu-"):
            shutil.rmtree(os.path.join(folder, old), ignore_errors=True)
    with tempfile.TemporaryDirectory(dir=folder, prefix=".dang-sao-luu-", ignore_cleanup_errors=True) as tmp:
        part = os.path.join(tmp, name)
        if ext == "db":
            _dump_sqlite(url, part, tmp)
        else:
            _dump_mysql(url, part, tmp)
        os.replace(part, dst)
    size = os.path.getsize(dst)
    copied, copy_err = "", ""
    second = (cfg.get("copy_dir") or "").strip()
    if second:
        try:
            _copy_out(cfg, second, dst, name)
            prune(second, cfg.get("keep_days", 30), day)
            copied = second
        except (OSError, RuntimeError) as e:
            copy_err = f"không chép được ra {second}: {e}"
    prune(folder, cfg.get("keep_days", 30), day)
    return {"file": name, "size": size, "copied_to": copied, "copy_error": copy_err}


def share_root(path):
    r"""\\máy\thư-mục\con -> \\máy\thư-mục ('' nếu không phải ổ mạng)."""
    parts = [p for p in path.replace("/", "\\").split("\\") if p]
    return "\\\\" + "\\".join(parts[:2]) if path.startswith(("\\\\", "//")) and len(parts) >= 2 else ""


def _users_to_try(root, user):
    """'Administrator' -> thử '10.0.0.20\\Administrator' trước: tài khoản không ghi tên máy bị Windows hiểu
    là tài khoản của máy chủ SmartLab / tài khoản hệ thống (lỗi 1312 khi chạy trong dịch vụ)."""
    if "\\" in user or "@" in user:
        return [user]
    host = root.lstrip("\\").split("\\")[0]
    return [f"{host}\\{user}", user]


def _net_use(root, user, password):
    """Đăng nhập ổ mạng bằng tài khoản riêng (dịch vụ chạy LocalSystem không có quyền vào máy khác)."""
    err = ""
    for u in _users_to_try(root, user):
        subprocess.run(["net", "use", root, "/delete", "/y"], capture_output=True, timeout=30)
        r = subprocess.run(["net", "use", root, password, f"/user:{u}", "/persistent:no"],
                           capture_output=True, text=True, timeout=60)
        if r.returncode == 0:
            return
        err = f"{u}: " + ((r.stderr or r.stdout or "").strip()[-200:] or "không rõ")
    raise RuntimeError("đăng nhập ổ mạng lỗi (" + err + ")")


def _copy_out(cfg, second, src, name):
    def attempt():
        os.makedirs(second, exist_ok=True)
        shutil.copy2(src, os.path.join(second, name))
    try:
        attempt()
    except OSError:
        root, user = share_root(second), (cfg.get("copy_user") or "").strip()
        if not (root and user):
            raise
        _net_use(root, user, cfg.get("copy_password") or "")
        attempt()


# ---------------------------------------------------------------- lịch hằng ngày
def _due(cfg, st, now_utc):
    if not cfg.get("enabled", True):
        return False
    loc = _local(now_utc)
    today = loc.date().isoformat()
    if st.get("last_ok_day") == today:
        return False
    try:
        hh, mm = (int(x) for x in (cfg.get("time") or "02:30").split(":"))
    except ValueError:
        hh, mm = 2, 30
    if (loc.hour, loc.minute) < (hh, mm):
        return False
    tried = st.get("last_try_utc")
    if tried and st.get("last_error"):
        try:
            if now_utc - datetime.fromisoformat(tried) < timedelta(minutes=RETRY_MIN):
                return False
        except ValueError:
            pass
    return True


def run(cfg, now_utc=None, url=None, manual=False):
    """Sao lưu (theo lịch hoặc bấm tay), ghi trạng thái. -> (ok, trạng thái, lỗi để báo Zalo hay '')."""
    now_utc = now_utc or _utcnow()
    st = read_status(cfg)
    st["last_try_utc"] = now_utc.isoformat(timespec="seconds")
    alert = ""
    try:
        suffix = _local(now_utc).strftime("-%H%M") if manual else ""
        res = make_backup(cfg, now_utc, url, suffix=suffix)
        st.update(res)
        st.update({"last_ok_utc": st["last_try_utc"], "last_error": "",
                   "last_ok_day": st.get("last_ok_day") if manual else _local(now_utc).date().isoformat()})
        if res["copy_error"]:
            log.warning("Sao lưu: %s", res["copy_error"])
        log.info("Đã sao lưu CSDL: %s (%.1f MB)", res["file"], res["size"] / 1e6)
        ok = True
    except Exception as e:      # noqa: BLE001 – mọi lỗi đều ghi trạng thái để hiện trên trang Cài đặt
        st["last_error"] = str(e) or e.__class__.__name__
        log.exception("Sao lưu CSDL lỗi")
        today = _local(now_utc).date().isoformat()
        if not manual and st.get("alerted_day") != today:
            st["alerted_day"] = today
            alert = "Sao lưu dữ liệu SmartLab lỗi: " + st["last_error"]
        ok = False
    try:
        _write_status(cfg, st)
    except OSError:
        log.exception("Không ghi được trạng thái sao lưu")
    return ok, st, alert


def run_if_due(cfg, now_utc=None, url=None):
    now_utc = now_utc or _utcnow()
    if not _due(cfg, read_status(cfg), now_utc):
        return None
    return run(cfg, now_utc, url)
