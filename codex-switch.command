#!/usr/bin/env bash
# codex-switch.command - Codex multi-provider switcher for macOS (DeepSeek / Qwen / GLM / Kimi / OpenAI).
# Double-click in Finder to open the menu, or run: ./codex-switch.command [args]  (--help for usage)
# Requires python3 (macOS Command Line Tools). No other dependencies.
if ! command -v python3 >/dev/null 2>&1; then
  echo "[X] 未找到 python3。请先安装 macOS 命令行工具: xcode-select --install" >&2
  exit 1
fi
CODEX_SWITCH_SELF="$0"
export CODEX_SWITCH_SELF
exec python3 -c 'import os, sys
path = os.environ["CODEX_SWITCH_SELF"]
if not os.path.isabs(path):
    path = os.path.abspath(path)
with open(path, "r", encoding="utf-8-sig") as f:
    text = f.read()
marker = "\n# >>> CODEX_SWITCH_PY >>>"
idx = text.rfind(marker)
if idx < 0:
    sys.stderr.write("embedded script missing\n")
    sys.exit(2)
sys.argv = [path] + sys.argv[1:]
exec(compile(text[idx + 1:], path, "exec"), {"__name__": "__main__", "__file__": path})' "$@"


: <<'CODEX_SWITCH_PAYLOAD'
# >>> CODEX_SWITCH_PY >>>
# Codex switch engine (macOS): DeepSeek / Qwen (Bailian) / GLM / Kimi <-> OpenAI official.
# Port of codex-switch.bat (Windows). Python 3 standard library only.
import base64
import datetime
import getpass
import gzip
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

IS_DARWIN = sys.platform == "darwin"
MANAGED_TOP = ["model", "model_provider", "preferred_auth_method", "forced_login_method",
               "model_reasoning_effort", "model_catalog_json"]
PROVIDER_ORDER = ["deepseek", "qwen", "glm", "kimi"]
PROVIDERS = {
    "deepseek": dict(id="deepseek", label="DeepSeek", env_key="DEEPSEEK_API_KEY", alt_env=[],
                     base_url="https://api.deepseek.com/", models_url="https://api.deepseek.com/models",
                     base_url_env=["DEEPSEEK_BASE_URL"], catalog="deepseek-models.json", default_model="deepseek-flash",
                     effort="high", key_prefix="sk-", keep=r"^deepseek",
                     defaults=[("deepseek-flash", "DeepSeek-Flash", 1048576),
                               ("deepseek-v4-pro", "DeepSeek-V4-Pro", 1048576)]),
    "qwen": dict(id="qwen", label="千问 / 阿里百炼 (Qwen)", env_key="DASHSCOPE_API_KEY", alt_env=[],
                 base_url="https://dashscope.aliyuncs.com/compatible-mode/v1",
                 models_url="https://dashscope.aliyuncs.com/compatible-mode/v1/models",
                 base_url_env=["DASHSCOPE_BASE_URL", "QWEN_BASE_URL"], catalog="qwen-models.json",
                 default_model="qwen4-max", effort="high", key_prefix="sk-", keep="",
                 defaults=[("qwen4-max", "qwen4-max", 0), ("qwen3.8-max", "qwen3.8-max", 0),
                           ("qwen3.8-flash", "qwen3.8-flash", 0), ("qwen3.7-plus", "qwen3.7-plus", 0),
                           ("qwen3.7-flash", "qwen3.7-flash", 0)]),
    "glm": dict(id="glm", label="智谱 GLM", env_key="ZHIPU_API_KEY", alt_env=["ZAI_API_KEY", "GLM_API_KEY"],
                base_url="https://open.bigmodel.cn/api/v1", models_url="https://open.bigmodel.cn/api/v1/models",
                base_url_env=["GLM_BASE_URL", "ZHIPU_BASE_URL"], catalog="glm-models.json", default_model="glm-5.4",
                effort="max", key_prefix="", keep=r"^glm",
                defaults=[("glm-5.4", "glm-5.4", 1048576), ("glm-5-turbo", "glm-5-turbo", 204800)]),
    "kimi": dict(id="kimi", label="月之暗面 Kimi", env_key="MOONSHOT_API_KEY", alt_env=["KIMI_API_KEY"],
                 base_url="https://api.moonshot.cn/v1", models_url="https://api.moonshot.cn/v1/models",
                 base_url_env=["KIMI_BASE_URL", "MOONSHOT_BASE_URL"], catalog="kimi-models.json", default_model="kimi-k3.1-pro",
                 effort="high", key_prefix="sk-", keep=r"^(kimi|moonshot)",
                 defaults=[("kimi-k3.1-pro", "kimi-k3.1-pro", 1048576),
                           ("kimi-k3.1-pro-highspeed", "kimi-k3.1-pro-highspeed", 1048576),
                           ("kimi-k3", "kimi-k3", 1048576)]),
}
NON_CHAT = re.compile(r"(embedding|embed|rerank|tts|asr|speech|voice|audio|realtime|image|video|ocr|wanx|wan[0-9]|cogview|cogvideo|livetranslate|captioner|moderation)")
SCRIPT_NAME = "codex-switch.command"
RC_BEGIN = "# >>> codex-switch >>>"
RC_END = "# <<< codex-switch <<<"
KEEP_BACKUPS = 30

_COLORS = sys.stdout.isatty() and os.environ.get("NO_COLOR") is None
_COLOR_CODES = {"red": "31", "green": "32", "yellow": "33", "cyan": "36"}


def say(msg="", color=None):
    if color and _COLORS:
        msg = "\033[%sm%s\033[0m" % (_COLOR_CODES[color], msg)
    print(msg)
    sys.stdout.flush()


class UserError(Exception):
    pass


def _expand(p):
    return os.path.expanduser(os.path.expandvars(p))


def get_codex_home():
    v = os.environ.get("CODEX_HOME", "")
    if v and v.strip():
        return os.path.abspath(_expand(v.strip().strip('"')))
    return os.path.join(os.path.expanduser("~"), ".codex")


CODEX_HOME = get_codex_home()
CONFIG_PATH = os.path.join(CODEX_HOME, "config.toml")
BACKUP_DIR = os.path.join(CODEX_HOME, "backups")
STATE_PATH = os.path.join(CODEX_HOME, ".codex-switch-state.json")
ENV_FILE = os.path.join(CODEX_HOME, "codex-switch.env")
# Shell rc files live in the user's home. When CODEX_HOME is overridden (tests),
# use its parent directory so the real home is never touched.
if os.environ.get("CODEX_HOME", "").strip():
    RC_HOME = os.path.dirname(CODEX_HOME)
else:
    RC_HOME = os.path.expanduser("~")


def display_path(p):
    home = os.path.expanduser("~")
    if not os.environ.get("CODEX_HOME", "").strip() and p.startswith(home + os.sep):
        return "~" + p[len(home):]
    return p


# ---------------------------------------------------------------- files

def read_config_text(path):
    info = {"exists": False, "text": "", "bom": False, "newline": "\n"}
    if not os.path.isfile(path):
        return info
    with open(path, "rb") as f:
        data = f.read()
    info["exists"] = True
    if data.startswith(b"\xef\xbb\xbf"):
        info["bom"] = True
        data = data[3:]
    text = data.decode("utf-8")
    info["text"] = text
    crlf = text.count("\r\n")
    lf = text.count("\n")
    if crlf > 0 and crlf == lf:
        info["newline"] = "\r\n"
    return info


def write_bytes_atomic(path, data, mode=None):
    d = os.path.dirname(path) or "."
    os.makedirs(d, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix="." + os.path.basename(path) + ".", suffix=".codex-switch-tmp", dir=d)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        if mode is not None:
            os.chmod(tmp, mode)
        elif os.path.exists(path):
            try:
                os.chmod(tmp, os.stat(path).st_mode & 0o777)
            except OSError:
                pass
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def write_text_atomic(path, text, mode=None):
    if isinstance(text, bytes):
        write_bytes_atomic(path, text, mode)
    else:
        write_bytes_atomic(path, text.encode("utf-8"), mode)


def _stamp():
    return datetime.datetime.now().strftime("%Y%m%d-%H%M%S")


BACKUP_RE = re.compile(r"^config\.toml\.bak-(\d{8}-\d{6})(?:-(\d+))?(?:\.absent)?$")
WIN_BACKUP_RE = re.compile(r"^config\.toml\.(\d{8})_(\d{6})(?:-(\d+))?\.(bak|absent)$")


def backup_config():
    os.makedirs(BACKUP_DIR, exist_ok=True)
    stamp = _stamp()
    exists = os.path.isfile(CONFIG_PATH)
    n = 0
    while True:
        key = stamp if n == 0 else "%s-%d" % (stamp, n)
        cand = os.path.join(BACKUP_DIR, "config.toml.bak-" + key + ("" if exists else ".absent"))
        other = os.path.join(BACKUP_DIR, "config.toml.bak-" + key + (".absent" if exists else ""))
        if not os.path.exists(cand) and not os.path.exists(other):
            break
        n += 1
    if exists:
        shutil.copy2(CONFIG_PATH, cand)
    else:
        write_text_atomic(cand, "config.toml did not exist before this change.\n")
    prune_backups()
    return cand


def prune_backups():
    b = get_backups()
    if len(b) > KEEP_BACKUPS:
        for item in b[:-KEEP_BACKUPS]:
            try:
                os.remove(item[1])
            except OSError:
                pass


def get_backups():
    """Return sorted list of (sortkey, path, is_absent)."""
    if not os.path.isdir(BACKUP_DIR):
        return []
    items = []
    for name in os.listdir(BACKUP_DIR):
        full = os.path.join(BACKUP_DIR, name)
        if not os.path.isfile(full):
            continue
        m = BACKUP_RE.match(name)
        if m:
            stamp = m.group(1)
            seq = int(m.group(2) or 0)
            items.append(((stamp, seq, os.stat(full).st_mtime, name), full, name.endswith(".absent")))
            continue
        m = WIN_BACKUP_RE.match(name)
        if m:
            d = m.group(1)
            stamp = d[:4] + "-" + d[4:6] + "-" + d[6:] + "-" + m.group(2)
            seq = int(m.group(3) or 0)
            items.append(((stamp, seq, os.stat(full).st_mtime, name), full, m.group(4) == "absent"))
    items.sort(key=lambda x: x[0])
    return items


# ---------------------------------------------------------------- saved previous values

def read_state():
    if not os.path.isfile(STATE_PATH):
        return None
    try:
        with open(STATE_PATH, "r", encoding="utf-8-sig") as f:
            obj = json.load(f)
        if isinstance(obj, dict) and obj.get("saved"):
            return obj
    except Exception:
        pass
    return None


def write_state(state):
    if state is None:
        if os.path.exists(STATE_PATH):
            os.remove(STATE_PATH)
        return
    o = {"saved": True}
    for k in ["model", "model_reasoning_effort", "model_catalog_json", "model_provider"]:
        v = state.get("prev_" + k)
        o["prev_" + k] = None if v is None else str(v)
    write_text_atomic(STATE_PATH, json.dumps(o, ensure_ascii=False, separators=(",", ":")) + "\n")


# ---------------------------------------------------------------- TOML scanning

class ScanState:
    __slots__ = ("ml", "depth")

    def __init__(self):
        self.ml = ""
        self.depth = 0


def update_scan_state(line, st):
    i, n = 0, len(line)
    while i < n:
        c = line[i]
        three = line[i:i + 3]
        if st.ml == "b":
            if c == "\\":
                i += 2
                continue
            if three == '"""':
                st.ml = ""
                i += 3
                continue
            i += 1
            continue
        if st.ml == "l":
            if three == "'''":
                st.ml = ""
                i += 3
                continue
            i += 1
            continue
        if c == "#":
            break
        if three == '"""':
            st.ml = "b"
            i += 3
            continue
        if three == "'''":
            st.ml = "l"
            i += 3
            continue
        if c == '"':
            i += 1
            while i < n:
                if line[i] == "\\":
                    i += 2
                    continue
                if line[i] == '"':
                    i += 1
                    break
                i += 1
            continue
        if c == "'":
            i += 1
            while i < n and line[i] != "'":
                i += 1
            i += 1
            continue
        if c in "[{":
            st.depth += 1
        elif c in "]}":
            if st.depth > 0:
                st.depth -= 1
        i += 1


_BARE = re.compile(r"[A-Za-z0-9_-]")


def split_key_path(s):
    parts = []
    cur = []
    i, n = 0, len(s)
    expect = True
    while i < n:
        c = s[i]
        if c in " \t":
            i += 1
            continue
        if c == ".":
            if expect:
                return None
            parts.append("".join(cur))
            cur = []
            expect = True
            i += 1
            continue
        if not expect:
            return None
        if c == '"':
            i += 1
            while i < n and s[i] != '"':
                if s[i] == "\\" and i + 1 < n:
                    cur.append(s[i + 1])
                    i += 2
                    continue
                cur.append(s[i])
                i += 1
            if i >= n:
                return None
            i += 1
        elif c == "'":
            i += 1
            while i < n and s[i] != "'":
                cur.append(s[i])
                i += 1
            if i >= n:
                return None
            i += 1
        else:
            start = i
            while i < n and _BARE.match(s[i]):
                i += 1
            if i == start:
                return None
            cur.append(s[start:i])
        expect = False
    if expect:
        return None
    parts.append("".join(cur))
    return parts


def find_top_equals(line):
    i, n = 0, len(line)
    while i < n:
        c = line[i]
        if c == "=":
            return i
        if c == '"':
            i += 1
            while i < n and line[i] != '"':
                if line[i] == "\\":
                    i += 1
                i += 1
        elif c == "'":
            i += 1
            while i < n and line[i] != "'":
                i += 1
        i += 1
    return -1


def header_info(line):
    t = line.strip()
    if not t.startswith("["):
        return None
    arr = t.startswith("[[")
    s = t[2:] if arr else t[1:]
    i, n, close = 0, len(s), -1
    while i < n:
        c = s[i]
        if c == '"':
            i += 1
            while i < n and s[i] != '"':
                if s[i] == "\\":
                    i += 1
                i += 1
        elif c == "'":
            i += 1
            while i < n and s[i] != "'":
                i += 1
        elif c == "]":
            close = i
            break
        i += 1
    if close < 0:
        return None
    inner = s[:close]
    after = s[close + 1:].strip()
    if arr:
        if not after.startswith("]"):
            return None
        after = after[1:].strip()
    if after != "" and not after.startswith("#"):
        return None
    parts = split_key_path(inner)
    if parts is None:
        return None
    return {"parts": parts, "array": arr, "path": ".".join(parts)}


def raw_value(block):
    first = block[0]
    eq = find_top_equals(first)
    if eq < 0:
        return ""
    v = first[eq + 1:]
    if len(block) > 1:
        v = v + "\n" + "\n".join(block[1:])
    v = v.strip()
    if len(block) == 1:
        q = ""
        j = 0
        while j < len(v):
            c = v[j]
            if q == "":
                if c in "\"'":
                    q = c
                elif c == "#":
                    v = v[:j].strip()
                    break
            elif q == '"':
                if c == "\\":
                    j += 1
                elif c == '"':
                    q = ""
            else:
                if c == "'":
                    q = ""
            j += 1
    return v


def plain_string(raw):
    if len(raw) >= 2 and raw.startswith('"') and raw.endswith('"') and not raw.startswith('"""'):
        s = raw[1:-1]

        def rep(m):
            ch = m.group(1)
            return {"n": "\n", "t": "\t"}.get(ch, ch)
        return re.sub(r"\\(.)", rep, s)
    if len(raw) >= 2 and raw.startswith("'") and raw.endswith("'") and not raw.startswith("'''"):
        return raw[1:-1]
    return raw


def toml_string(value):
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


def split_lines(text):
    if not text:
        return []
    t = text.replace("\r\n", "\n").replace("\r", "\n").rstrip("\n")
    if t == "":
        return []
    return t.split("\n")


class Rec:
    __slots__ = ("kind", "lines", "section", "header", "key_parts")

    def __init__(self, kind, lines, section, header, key_parts):
        self.kind = kind
        self.lines = lines
        self.section = section
        self.header = header
        self.key_parts = key_parts


def read_toml_records(lines):
    records = []
    st = ScanState()
    section = ""
    i = 0
    while i < len(lines):
        start = i
        line = lines[i]
        kind, hdr, kp = "text", None, None
        structural = st.ml == "" and st.depth == 0
        if structural:
            t = line.strip()
            if t.startswith("["):
                hdr = header_info(line)
                if hdr:
                    kind = "header"
            elif t != "" and not t.startswith("#"):
                eq = find_top_equals(line)
                if eq > 0:
                    kp = split_key_path(line[:eq])
                    if kp is not None:
                        kind = "kv"
        update_scan_state(line, st)
        i += 1
        if kind == "kv":
            while i < len(lines) and (st.ml != "" or st.depth > 0):
                update_scan_state(lines[i], st)
                i += 1
        block = lines[start:i]
        rec_section = section
        if kind == "header":
            section = hdr["path"] + ("[]" if hdr["array"] else "")
        records.append(Rec(kind, block, rec_section, hdr, kp))
    return records


def simple_key(r):
    if r.kind != "kv" or len(r.key_parts) != 1:
        return None
    return r.key_parts[0]


def root_values(records):
    h = {}
    for r in records:
        k = simple_key(r)
        if k and r.section == "" and k not in h:
            h[k] = plain_string(raw_value(r.lines))
    return h


def get_mode(top):
    prov = top.get("model_provider", "")
    if prov == "deepseek":
        m = top.get("model", "")
        if m == "deepseek-v4-pro":
            return "ds-pro"
        if m == "deepseek-flash":
            return "ds-flash"
        return "ds-other"
    if prov != "" and prov != "openai":
        return "other:" + prov
    pref = top.get("preferred_auth_method", "")
    forced = top.get("forced_login_method", "")
    if pref == "apikey" or forced == "api":
        return "official-api"
    return "official"


# ---------------------------------------------------------------- validation

def test_config_text(text):
    errors = []
    records = read_toml_records(split_lines(text))
    tables = {}
    keys_in = {}
    seen_header = False
    defined_by_value = {}
    for r in records:
        if r.kind == "header":
            seen_header = True
            p = r.header["path"]
            if r.header["array"]:
                tables[p + "[]"] = True
                continue
            if p in tables:
                errors.append("重复的表 [%s]" % p)
            tables[p] = True
            if p in defined_by_value:
                errors.append("[%s] 与已有的值定义冲突" % p)
            continue
        if r.kind != "kv":
            continue
        full = []
        if r.section != "":
            full.append(re.sub(r"\[\]$", "", r.section))
        full += r.key_parts
        fk = ".".join(full)
        ident = r.section + "|" + ".".join(r.key_parts)
        if ident in keys_in:
            errors.append("重复的键 %s" % fk)
        else:
            keys_in[ident] = True
        defined_by_value[fk] = True
        if r.section == "":
            if seen_header and len(r.key_parts) == 1 and r.key_parts[0] in MANAGED_TOP:
                errors.append("顶层键 %s 出现在 [table] 之后" % r.key_parts[0])
            if r.key_parts[0] == "model_providers":
                errors.append("顶层以值方式定义了 model_providers，会与 [model_providers.*] 冲突")
    return errors


def test_root_conflict(records):
    for r in records:
        if r.kind == "kv" and r.section == "" and r.key_parts[0] == "model_providers":
            return True
    return False


# ---------------------------------------------------------------- keys / env file

_ENV_LINE = re.compile(r"^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)$")


def _parse_shell_value(v):
    v = v.strip()
    out = []
    i, n = 0, len(v)
    while i < n:
        c = v[i]
        if c == "'":
            j = v.find("'", i + 1)
            if j < 0:
                out.append(v[i + 1:])
                break
            out.append(v[i + 1:j])
            i = j + 1
        elif c == '"':
            j = i + 1
            buf = []
            while j < n and v[j] != '"':
                if v[j] == "\\" and j + 1 < n and v[j + 1] in '"\\$`':
                    buf.append(v[j + 1])
                    j += 2
                    continue
                buf.append(v[j])
                j += 1
            out.append("".join(buf))
            i = j + 1
        elif c == "\\" and i + 1 < n:
            out.append(v[i + 1])
            i += 2
        elif c in " \t":
            break
        else:
            out.append(c)
            i += 1
    return "".join(out)


def read_env_file():
    vals = {}
    if not os.path.isfile(ENV_FILE):
        return vals
    try:
        with open(ENV_FILE, "r", encoding="utf-8-sig") as f:
            for line in f:
                if line.lstrip().startswith("#"):
                    continue
                m = _ENV_LINE.match(line.rstrip("\r\n"))
                if m:
                    vals[m.group(1)] = _parse_shell_value(m.group(2))
    except OSError:
        pass
    return vals


def sh_quote(v):
    return "'" + v.replace("'", "'\\''") + "'"


def get_key_value(name):
    v = os.environ.get(name)
    if v:
        return v
    v = read_env_file().get(name)
    if v:
        return v
    return None


def all_key_env_names():
    names = []
    for pid in PROVIDER_ORDER:
        p = PROVIDERS[pid]
        for n in [p["env_key"]] + p["alt_env"]:
            if n not in names:
                names.append(n)
    names.append("OPENAI_API_KEY")
    return names


def write_env_file_value(name, value):
    if os.path.isfile(ENV_FILE):
        with open(ENV_FILE, "r", encoding="utf-8-sig") as f:
            lines = f.read().replace("\r\n", "\n").split("\n")
        while lines and lines[-1] == "":
            lines.pop()
    else:
        lines = ["# codex-switch: API keys for Codex providers (managed file, chmod 600)."]
    new_line = "export %s=%s" % (name, sh_quote(value))
    replaced = False
    out = []
    for l in lines:
        m = _ENV_LINE.match(l)
        if m and m.group(1) == name and not l.lstrip().startswith("#"):
            if not replaced:
                out.append(new_line)
                replaced = True
            continue
        out.append(l)
    if not replaced:
        out.append(new_line)
    os.makedirs(CODEX_HOME, exist_ok=True)
    write_text_atomic(ENV_FILE, "\n".join(out) + "\n", mode=0o600)
    os.chmod(ENV_FILE, 0o600)


def ensure_rc_block():
    env_ref = ENV_FILE
    home = os.path.expanduser("~")
    if env_ref.startswith(home + os.sep):
        env_ref_q = '"$HOME' + env_ref[len(home):].replace('"', '\\"') + '"'
    else:
        env_ref_q = '"' + env_ref.replace("\\", "\\\\").replace('"', '\\"').replace("$", "\\$").replace("`", "\\`") + '"'
    block = [RC_BEGIN,
             "# Added by codex-switch: load API keys saved for Codex providers.",
             "[ -f %s ] && . %s" % (env_ref_q, env_ref_q),
             RC_END]
    changed = []
    for rc_name in (".zshrc", ".zprofile"):
        path = os.path.join(RC_HOME, rc_name)
        text = ""
        if os.path.isfile(path):
            with open(path, "rb") as f:
                text = f.read().decode("utf-8", "surrogateescape")
        lines = text.split("\n")
        if text.endswith("\n") and lines and lines[-1] == "":
            lines.pop()
        bi = next((i for i, l in enumerate(lines) if l.strip() == RC_BEGIN), None)
        if bi is not None:
            ei = next((i for i in range(bi + 1, len(lines)) if lines[i].strip() == RC_END), None)
            if ei is None:
                ei = len(lines) - 1
            new_lines = lines[:bi] + block + lines[ei + 1:]
        else:
            new_lines = list(lines) + ([""] if lines and lines[-1].strip() != "" else []) + block
        new_text = "\n".join(new_lines) + "\n"
        if new_text != text:
            os.makedirs(RC_HOME, exist_ok=True)
            mode = None
            write_bytes_atomic(path, new_text.encode("utf-8", "surrogateescape"), mode)
            changed.append(path)
    return changed


def launchctl_setenv(name, value):
    if not IS_DARWIN or os.environ.get("CODEX_SWITCH_SKIP_LAUNCHCTL") == "1":
        return False
    try:
        r = subprocess.run(["launchctl", "setenv", name, value], capture_output=True, timeout=10)
        return r.returncode == 0
    except Exception:
        return False


def save_provider_key(p, key):
    if key is None:
        key = ""
    key = key.strip().strip('"').strip("'")
    if key == "":
        say("[!] Key 为空，未保存。", "yellow")
        return False
    if not re.match(r"^[A-Za-z0-9_\-\.]+$", key):
        say("[X] Key 含有非法字符（空格、引号等），未保存。", "red")
        return False
    if p["key_prefix"] and not key.startswith(p["key_prefix"]):
        say("[!] 注意：%s 的 API Key 通常以 %s 开头，请确认没有粘贴错。" % (p["label"], p["key_prefix"]), "yellow")
    name = p["env_key"]
    os.environ[name] = key
    write_env_file_value(name, key)
    rc_changed = ensure_rc_block()
    say("[OK] %s 已保存到 %s（权限 600）。" % (name, display_path(ENV_FILE)), "green")
    if rc_changed:
        say("     已在 %s 中加入自动加载配置。" % "、".join(display_path(x) for x in rc_changed))
    if launchctl_setenv(name, key):
        say("     已同步到 macOS 图形界面环境 (launchctl setenv)，重启 Codex 桌面端即可生效。")
    else:
        say("     新打开的终端会读到新值；已经打开的 Codex 桌面端需要完全退出后重新打开。")
    return True


def propagate_provider_key(p):
    """Make sure GUI apps can see the provider key (macOS launchctl)."""
    ki = get_provider_key_info(p)
    if ki["value"] and ki["name"]:
        launchctl_setenv(ki["name"], ki["value"])
    for n in p["base_url_env"]:
        v = get_key_value(n)
        if v:
            launchctl_setenv(n, v)


def stdin_is_tty():
    try:
        return sys.stdin.isatty()
    except Exception:
        return False


def read_secret_line(prompt):
    if not stdin_is_tty():
        line = sys.stdin.readline()
        if line == "":
            return None
        return line.rstrip("\r\n")
    return getpass.getpass(prompt + ": ")


def read_line(prompt):
    if stdin_is_tty():
        return input(prompt + ": ")
    line = sys.stdin.readline()
    if line == "":
        return None
    return line.rstrip("\r\n")


def is_interactive():
    return stdin_is_tty() and os.environ.get("CODEX_SWITCH_NONINTERACTIVE") != "1"


# ---------------------------------------------------------------- providers

def is_third_party(pid):
    return bool(pid) and pid in PROVIDERS


def provider_catalog_path(p):
    return os.path.join(CODEX_HOME, p["catalog"])


def provider_base_url(p):
    for n in p["base_url_env"]:
        v = get_key_value(n)
        if v and v.strip():
            return v.strip().strip('"').rstrip("/")
    return p["base_url"]


def provider_models_url(p):
    b = provider_base_url(p)
    if b == p["base_url"]:
        return p["models_url"]
    return b.rstrip("/") + "/models"


def provider_file_token(p):
    info = read_config_text(CONFIG_PATH)
    if not info["exists"]:
        return None
    sec = "model_providers." + p["id"]
    for r in read_toml_records(split_lines(info["text"])):
        if r.kind == "kv" and r.section == sec and simple_key(r) == "experimental_bearer_token":
            v = plain_string(raw_value(r.lines))
            if v:
                return v
    return None


def get_provider_key_info(p):
    for n in [p["env_key"]] + p["alt_env"]:
        v = get_key_value(n)
        if v:
            return {"value": v, "name": n}
    tok = provider_file_token(p)
    if tok:
        return {"value": tok, "name": None}
    return {"value": None, "name": None}


def resolve_provider_alias(a):
    if a is None or a.strip() == "":
        return None
    return {
        "deepseek": "deepseek", "ds": "deepseek", "ds-flash": "deepseek", "flash": "deepseek",
        "qwen": "qwen", "bailian": "qwen", "dashscope": "qwen", "aliyun": "qwen",
        "glm": "glm", "zhipu": "glm", "bigmodel": "glm", "zai": "glm",
        "kimi": "kimi", "moonshot": "kimi",
    }.get(a.strip().lower())


# ---------------------------------------------------------------- catalog

PROTO_B64 = """
H4sIAAAAAAAC/+1925Ij15Xd+3xFRlER7FIAaFIiOTPVshzNm9QzbLLNy0gKNQOVQB6gkpXIhPJS1RgGHfoIvzjCfvWH6Uu819r7
XBJANSlKGst26kHsqsrMc9v3yzrf/kOWXeyawlXdxVX2e/kpy77l/8vvu2rYym8vCuf2nXO3802VdzcXM//3fes2rl3eu1XXrG9d
j09s8qpz4Ylu2O+btl/euXbVdGV/kCf6dogPFG6TD9X4gYuquY+D5Pt9dVju8359s+ybplr2h73DU5vWuU3T7uKjMpFl5/L2+Mne
verjU2W9H/qlrDmvyr50cd386+hZPL3Lt+7Cfv76eGHdkn9fFq7Py2rZtOW2rPPqeJXyQ73O+7Kpl/umKtdY5bdxDOw/59ncurpL
R6/KXdnLn95+S/5nv/7udBL7vM2rylW67LX8uzuZAv7iB1rLf/nDsqmrQ9yanRxFuZQF1TyRTiaMx+9+Fh8ZOrdsXbdv6s51S9lB
d3LoZb2uBvl2d1vKRJZDhx0q607ms8YenJJJPvSNfPWudPecluykDN+WnG09VFV4ct3UOKHlfVkXQiXYmXf+6d1/fC8uIX+1/N6H
3GbjZCp37ujR5d61a1m8vPLP745nt252+3zdL3lGS38uR3Pb7Zc34BDZs5/LgcVda13eNXVZb5fdsNvl7WEJys3xiQv3SkYtdzKs
EM4JY5y8iVfqpnbJo2W3r/LDss53PN0PhV2/ALt+PGbXwnXrttz3dqqf5L3r+mzTyhaUrs147OU6E+KQ4TKeQ3Zf9jcZaTwj3yxe
N8PK3TnQ/sVNuU3GNTJ1xfGjY9aLDKEnJK8cC4Nzy/g4l0UEitQJVzJ+L0sK412ED3w3+74BR5M/N+JHr/o2z/BYHCAr3F4Glm9k
IIPKvcr2bbOq3K77c8YW6n3t0M/zV+Vu2J0dt79x2U3eFjjUM2OfirAbV0UZqT/J3Hd5XcSzuyu7clVWXjCXXSJId2UtlCEvVeWR
wHhr8fZ77yzeOkcCZb3M9+WxdMrvRHzmOtCyHl4ds9aw37b5qTTYt6WIXM7t7TgtCpCd6yB3urGkTaXQsndyUDkF2MXvmiHLW5d9
IC+/mmV5reyQrfLOFVlTZ7968eX8vUXG5+qCmy2isM26G7wm/JjdN+1tJzLCzfjEoRna7JtmlZVd1jdCFZUssGllPKVR+cIuG4Tj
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
YHwRlI+RibTfEx1Qyaf8JnUBCMsbM7HB9yuV62WrfnR1iCpkFvc0kEYEO2PuWeV8EkbghNTcuMo+DCAh7DeLRJJrC5euj+p+7K3t
NNzL3JU3BvTdebI7D8+y07geMClS81Q7QvzOPVfD9jGDxaj6Ss8s1pjGM0+7DAx1w2w88K42K6QHGYoI1WxFfXsTXKBRN0PQSMyN
beRr0H6LEdBzCg0aAscj+FAgjkbsjqV5NoAPHYO2pg9tZDoiEg6vf2oPTAGkkfnYOcDYi5BnMhDUEzToFEd4GQFXeXAA2j0DXp2A
ZT8EzM0SeghE4e1j+NXwnWOQYkXVHn0PpvQxCPSEujqhrk6oqxPq6oS6OqGuTqirE+rqhLo6oa5OqKsT6uqEujqhrk6oqxPq6oS6
OqGuTqirE+rqhLo6oa5OqKsT6uqEujqhrk6oqxPq6oS6OqGuTqirE+rqhLo6oa5OqKsT6uqEujqhrk6oqxPq6oS6OqGuTqirE+rq
hLo6oa5OqKsT6uqEujqhrk6oqxPq6oS6OqGuTqirE+rqhLo6oa5OqKsT6uqEujqhrk6oqxPq6oS6OqGuTqirE+rqhLo6oa5OqKsT
6uqEujqhrk6oqxPq6oS6OqGuTqirE+rqhLo6oa5OqKt/O9TVi1rE4xI1s0sAgMhIxQVgHmRxZx5B8fBSm6SWPg518rjFQShylxTn
x6Cj5583Nn34jX9IwFa/DQCo8hZwTAthzc652/ndO+DcuEBlhOW9W3UNq3lOJmDtOkv0QqPJ7vAQEGv6wIWY1nEQWubLPYwucvyy
P+wdnvJdNfFRmUgK+hqehBq8SDYF3VO7psj1yIEeG4Fo+az9eAZTttxhCzVku/SV1yfLliXWajkv94gvH0ZAuxfAvuC8CKyUwvSy
E1b+9PZb8r8TDNwwC5/u02UyQ3K8sfyLDTSCtWWSaUkk2iWjvE2Nudz9LO6QMNPS1/p0S8T1H6QsZecfQospgRP8YwlTvS1PZ2iG
y/JeTHKhBOzGO//07j++F5eQv1p+70MBt+7o0aU4Waj1l1f++d3x7KyWe8lzWfqzOJrbbr+8ybsb7NnP5ZDirh3DBB+WauThyRS9
+OKE+E/exCt1U7vk0bIT2+FATYu/fig8+QV48t/emb9IeTKJjOK55+xNg4BjHxpkF1KFOP1yjewQq95xHIvXzQt4GSDzi5tye3Nx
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
"""


def proto_catalog_bytes():
    return gzip.decompress(base64.b64decode(re.sub(r"\s", "", PROTO_B64)))


def proto_catalog():
    return json.loads(proto_catalog_bytes().decode("utf-8"))


def catalog_slugs(path):
    if not os.path.isfile(path):
        return []
    try:
        with open(path, "r", encoding="utf-8-sig") as f:
            c = json.load(f)
        return [str(m.get("slug")) for m in c.get("models", []) if isinstance(m, dict)]
    except Exception:
        return []


def dump_catalog(models):
    return json.dumps({"models": models}, ensure_ascii=False, indent=2) + "\n"


def write_catalog_if_changed(path, data):
    if isinstance(data, str):
        data = data.encode("utf-8")
    if os.path.isfile(path):
        with open(path, "rb") as f:
            if f.read() == data:
                return False
    os.makedirs(CODEX_HOME, exist_ok=True)
    write_bytes_atomic(path, data)
    return True


def builtin_catalog_json(p, proto):
    lst = []
    for idx, (mid, name, ctx) in enumerate(p["defaults"], start=1):
        e = json.loads(json.dumps(proto))
        e["slug"] = mid
        e["display_name"] = name
        e["description"] = "%s model: %s" % (p["label"], mid)
        e["visibility"] = "list"
        e["supported_in_api"] = True
        e["priority"] = idx
        if ctx > 0:
            e["context_window"] = ctx
            if "max_context_window" in e:
                e["max_context_window"] = ctx
        if p["effort"]:
            e["default_reasoning_level"] = p["effort"]
        lst.append(e)
    return dump_catalog(lst)


def keep_model(p, mid):
    l = mid.lower()
    if NON_CHAT.search(l):
        return False
    if p["keep"] and not re.search(p["keep"], l):
        return False
    return True


def api_model_list(payload):
    if payload is None:
        return []
    if isinstance(payload, list):
        return payload
    if isinstance(payload, dict):
        for n in ("data", "models"):
            if payload.get(n):
                return list(payload[n])
        out = payload.get("output")
        if isinstance(out, dict):
            for n in ("models", "data"):
                if out.get(n):
                    return list(out[n])
    return []


def http_get_json(url, key, timeout):
    req = urllib.request.Request(url, headers={"Authorization": "Bearer " + key, "Accept": "application/json",
                                               "User-Agent": "codex-switch/1.0"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        body = resp.read().decode("utf-8", "replace")
        return resp.status, body


def sync_provider_catalog(p, verbose_fail=False):
    os.makedirs(CODEX_HOME, exist_ok=True)
    path = provider_catalog_path(p)
    base_cat = proto_catalog()
    by_slug = {}
    proto = None
    for bm in base_cat["models"]:
        if proto is None:
            proto = bm
        by_slug[str(bm["slug"])] = bm
    existing = catalog_slugs(path)

    def fallback():
        if existing:
            return {"synced": False, "slugs": existing, "wrote": False, "path": path, "kept": True}
        if p["id"] == "deepseek":
            write_bytes_atomic(path, proto_catalog_bytes())
            return {"synced": False, "slugs": [str(m["slug"]) for m in base_cat["models"]], "wrote": True,
                    "path": path, "kept": False}
        w = write_catalog_if_changed(path, builtin_catalog_json(p, proto))
        return {"synced": False, "slugs": [d[0] for d in p["defaults"]], "wrote": w, "path": path, "kept": False}

    ki = get_provider_key_info(p)
    key = ki["value"]
    if not key:
        res = fallback()
        src = "已有" if res["kept"] else "内置"
        if verbose_fail or res["wrote"]:
            say("[!] 未检测到 %s，%s 使用%s模型列表（设置 Key 后可自动同步最新模型）。" % (p["env_key"], p["label"], src), "yellow")
        return res
    url = provider_models_url(p)
    try:
        try:
            status, body = http_get_json(url, key, 10)
        except urllib.error.HTTPError as e:
            raise UserError("HTTP %s" % e.code)
        except urllib.error.URLError as e:
            raise UserError("网络错误: %s" % e.reason)
        payload = json.loads(body)
        if isinstance(payload, dict) and payload.get("success") is False:
            raise UserError("API 返回错误: %s" % payload.get("msg"))
        api_models = api_model_list(payload)
        if not api_models:
            raise UserError("API 返回的模型列表为空")
        new_models, slugs, seen = [], [], set()
        idx = 1

        def mid_of(am):
            if isinstance(am, str):
                return am
            if isinstance(am, dict):
                return str(am.get("id") or am.get("model") or "")
            return ""

        ordered = [m for m in api_models if mid_of(m) == p["default_model"]] + \
                  [m for m in api_models if mid_of(m) != p["default_model"]]
        for am in ordered:
            if am is None:
                continue
            mid = mid_of(am)
            if not mid or mid in seen:
                continue
            if not keep_model(p, mid):
                continue
            seen.add(mid)
            known = mid in by_slug
            tpl = by_slug[mid] if known else proto
            entry = json.loads(json.dumps(tpl))
            entry["slug"] = mid
            nm = None
            if isinstance(am, dict) and am.get("name"):
                nm = str(am["name"])
            if nm:
                entry["display_name"] = nm
            elif not known:
                entry["display_name"] = mid
            if not known:
                entry["description"] = "%s model: %s" % (p["label"], mid)
            entry["visibility"] = "list"
            entry["supported_in_api"] = True
            entry["priority"] = idx
            ctx = None
            if isinstance(am, dict):
                ctx = am.get("context_window") or am.get("context_length")
            if ctx:
                try:
                    entry["context_window"] = int(ctx)
                    if "max_context_window" in entry:
                        entry["max_context_window"] = int(ctx)
                except (TypeError, ValueError):
                    pass
            if isinstance(am, dict) and am.get("input_modalities"):
                entry["input_modalities"] = list(am["input_modalities"])
            if isinstance(am, dict) and isinstance(am.get("effort"), dict) and am["effort"].get("supported_levels"):
                desc_map = {}
                for rl in tpl.get("supported_reasoning_levels") or []:
                    desc_map[str(rl.get("effort"))] = str(rl.get("description"))
                rlist = []
                for lv in am["effort"]["supported_levels"]:
                    lvs = str(lv)
                    rlist.append({"effort": lvs, "description": desc_map.get(lvs, "Reasoning effort: %s" % lvs)})
                if rlist:
                    entry["supported_reasoning_levels"] = rlist
                if am["effort"].get("default_level"):
                    entry["default_reasoning_level"] = str(am["effort"]["default_level"])
            new_models.append(entry)
            slugs.append(mid)
            idx += 1
        if not new_models:
            raise UserError("没有解析到可用的对话模型")
        write_catalog_if_changed(path, dump_catalog(new_models))
        say("[OK] 已从 %s 同步最新 %s 模型 (%d 个): %s" % (url, p["label"], len(slugs), ", ".join(slugs)), "green")
        return {"synced": True, "slugs": slugs, "wrote": True, "path": path, "kept": False}
    except Exception as e:
        msg = str(e) or e.__class__.__name__
        res = fallback()
        src = "已有" if res["kept"] else "内置"
        say("[!] %s 模型列表同步失败 (%s)，已回退使用%s模型目录。" % (p["label"], msg, src), "yellow")
        return res


# ---------------------------------------------------------------- desktop restart (macOS)

def find_codex_app():
    home = os.path.expanduser("~")
    targets = [("Codex", "Codex.app"), ("ChatGPT", "ChatGPT.app")]
    for app_name, bundle in targets:
        for cand in ("/Applications/" + bundle, os.path.join(home, "Applications", bundle)):
            if os.path.isdir(cand):
                return (app_name, cand)
    if shutil.which("mdfind"):
        for app_name, bundle in targets:
            try:
                r = subprocess.run(
                    ["mdfind", "kMDItemFSName == '%s' && kMDItemContentType == 'com.apple.application-bundle'" % bundle],
                    capture_output=True, text=True, timeout=15
                )
                for line in r.stdout.splitlines():
                    line = line.strip()
                    if line.endswith("/" + bundle) and os.path.isdir(line):
                        return (app_name, line)
            except Exception:
                pass
    return (None, None)


def codex_app_running(app_name="Codex"):
    try:
        r = subprocess.run(["pgrep", "-x", app_name], capture_output=True, timeout=10)
        return r.returncode == 0
    except Exception:
        return False


def restart_codex_desktop():
    if not IS_DARWIN and os.environ.get("CODEX_SWITCH_FAKE_DARWIN") != "1":
        say("[!] 一键重启仅支持 macOS。", "yellow")
        return 1
    app_name, app = find_codex_app()
    if not app:
        say("[!] 未找到 Codex / ChatGPT 桌面端 (/Applications/Codex.app 或 /Applications/ChatGPT.app)，请手动重新打开应用。", "yellow")
        return 1
    if codex_app_running(app_name):
        say("正在退出 %s 桌面端..." % app_name)
        try:
            subprocess.run(["osascript", "-e", 'tell application "%s" to quit' % app_name], capture_output=True, timeout=10)
        except Exception:
            pass
        deadline = time.time() + 4
        while time.time() < deadline and codex_app_running(app_name):
            time.sleep(0.25)
        if codex_app_running(app_name):
            subprocess.run(["pkill", "-x", app_name], capture_output=True)
            deadline = time.time() + 3
            while time.time() < deadline and codex_app_running(app_name):
                time.sleep(0.25)
        time.sleep(0.5)
    envvals = read_env_file()
    for n in all_key_env_names():
        v = os.environ.get(n) or envvals.get(n)
        if v:
            launchctl_setenv(n, v)
    try:
        r = subprocess.run(["open", "-a", app], capture_output=True, timeout=20)
    except Exception as e:
        say("[X] 启动 %s 桌面端失败: %s" % (app_name, e), "red")
        return 1
    if r.returncode != 0:
        say("[X] 启动 %s 桌面端失败: %s" % (app_name, r.stderr.decode("utf-8", "replace").strip()), "red")
        return 1
    say("[OK] 已重新启动 %s 桌面端 (%s)。" % (app_name, app), "green")
    return 0


def prompt_restart():
    if not is_interactive():
        return
    ans = read_line("是否现在一键重启 Codex 桌面端使配置立即生效? [Y/n]")
    if ans is None:
        return
    ans = ans.strip().lower()
    if ans in ("", "y", "yes"):
        restart_codex_desktop()


# ---------------------------------------------------------------- transform

def provider_wanted(p):
    ki = get_provider_key_info(p)
    env_name = ki["name"] if ki["name"] else p["env_key"]
    return [("name", toml_string(p["id"])),
            ("base_url", toml_string(provider_base_url(p))),
            ("wire_api", '"responses"'),
            ("env_key", toml_string(env_name)),
            ("requires_openai_auth", "false")]


def is_our_catalog(value):
    if value is None:
        return False
    v = value.replace("\\", "/").rstrip("/")
    for pid in PROVIDER_ORDER:
        cn = PROVIDERS[pid]["catalog"]
        if v.endswith("/" + cn) or v == cn:
            return True
    return False


def known_third_party_models():
    s = set()
    for pid in PROVIDER_ORDER:
        p = PROVIDERS[pid]
        for d in p["defaults"]:
            s.add(d[0])
        for slug in catalog_slugs(provider_catalog_path(p)):
            s.add(slug)
    return s


def build_config(text, target):
    records = read_toml_records(split_lines(text))
    if test_root_conflict(records):
        raise UserError("config.toml 以值的方式定义了 model_providers（例如 model_providers = {...} 或 model_providers.deepseek = {...}），无法安全加入 [model_providers.*]，请先手动调整。原文件未改动。")
    top = root_values(records)
    cur_prov = top.get("model_provider", "")
    cur_mode = get_mode(top)
    cur_is_third = is_third_party(cur_prov)
    target_prov = "deepseek" if target == "deepseek-pro" else target
    to_third = is_third_party(target_prov)
    state = read_state()
    notes = []
    desired = {}
    new_state = state

    if to_third:
        p = PROVIDERS[target_prov]
        if not cur_is_third:
            new_state = {"saved": True}
            for k in ["model", "model_reasoning_effort", "model_catalog_json", "model_provider"]:
                new_state["prev_" + k] = top[k] if k in top else None
        slug = p["default_model"]
        if target == "deepseek-pro":
            slug = "deepseek-v4-pro"
        elif cur_prov == p["id"] and top.get("model", "") != "":
            slug = top["model"]
        desired["model"] = toml_string(slug)
        desired["model_provider"] = toml_string(p["id"])
        if "preferred_auth_method" in top:
            desired["preferred_auth_method"] = None
        if "forced_login_method" in top:
            desired["forced_login_method"] = None
        desired["model_reasoning_effort"] = toml_string(p["effort"])
        desired["model_catalog_json"] = toml_string(provider_catalog_path(p).replace("\\", "/"))
        if "profile" in top:
            notes.append("顶层存在 profile，它可能覆盖 model / model_provider，如切换未生效请检查。")
        if "openai_base_url" in top:
            notes.append("顶层存在 openai_base_url（只影响官方 openai provider，已保留）。")
        if cur_prov != "" and cur_prov != "openai" and not cur_is_third:
            notes.append("原来的 model_provider = %s 不是本脚本管理的渠道，其配置段已保留，切回官方时会恢复。" % cur_prov)
    else:
        known = known_third_party_models()
        can_restore = cur_is_third and state is not None
        if cur_is_third:
            cur_p = PROVIDERS[cur_prov]
            for k in ["model", "model_reasoning_effort", "model_catalog_json"]:
                if can_restore:
                    pv = state.get("prev_" + k)
                    if pv is not None and str(pv) != "":
                        desired[k] = toml_string(str(pv))
                    elif k in top:
                        cv = top[k]
                        if ((k == "model" and cv in known) or
                                (k == "model_catalog_json" and is_our_catalog(cv)) or
                                (k == "model_reasoning_effort" and (cv == "high" or cv == cur_p["effort"]))):
                            desired[k] = None
                elif k in top:
                    cv = top[k]
                    if k == "model" and cv in known:
                        desired[k] = None
                    if k == "model_catalog_json" and is_our_catalog(cv):
                        desired[k] = None
                    if k == "model_reasoning_effort" and cv == cur_p["effort"] and cur_p["effort"] != "high":
                        desired[k] = None
            pp = state.get("prev_model_provider") if can_restore else None
            if pp and not is_third_party(str(pp)):
                desired["model_provider"] = toml_string(str(pp))
            else:
                desired["model_provider"] = None
        # Never write deprecated preferred_auth_method / forced_login_method (they can wipe ChatGPT auth.json).
        if "preferred_auth_method" in top:
            desired["preferred_auth_method"] = None
        if "forced_login_method" in top:
            desired["forced_login_method"] = None
        if (not cur_is_third and "model" in top and top["model"] in known and
                "model_catalog_json" in top and is_our_catalog(top["model_catalog_json"])):
            desired["model"] = None
        new_state = None

    root_recs, body_recs, prov_recs = [], [], []
    seen_header = False
    prov_insert_index = -1
    sec = ("model_providers." + target_prov) if to_third else ""
    for r in records:
        is_hdr = sec != "" and r.kind == "header" and not r.header["array"] and r.header["path"] == sec
        is_in = sec != "" and r.kind != "header" and r.section == sec
        if is_hdr or is_in:
            seen_header = True
            if prov_insert_index < 0:
                prov_insert_index = len(body_recs)
            prov_recs.append(r)
            continue
        if r.kind == "header":
            seen_header = True
            body_recs.append(r)
            continue
        if not seen_header:
            root_recs.append(r)
        else:
            body_recs.append(r)

    root_lines = []
    placed = {}
    last_root_key_end = -1
    for r in root_recs:
        k = simple_key(r)
        if k and k in desired:
            if k in placed:
                continue
            placed[k] = True
            if desired[k] is not None:
                root_lines.append("%s = %s" % (k, desired[k]))
                last_root_key_end = len(root_lines)
            continue
        root_lines.extend(r.lines)
        if r.kind == "kv":
            last_root_key_end = len(root_lines)
    missing = ["%s = %s" % (k, v) for k, v in desired.items() if k not in placed and v is not None]
    if missing:
        at = last_root_key_end
        if at < 0:
            at = 0
            while at < len(root_lines) and (root_lines[at].strip() == "" or root_lines[at].strip().startswith("#")):
                at += 1
        root_lines[at:at] = missing
    while root_lines and root_lines[-1].strip() == "":
        root_lines.pop()

    prov_lines = []
    prov_exists = len(prov_recs) > 0
    if to_third:
        wanted = provider_wanted(PROVIDERS[target_prov])
        wkeys = {k for k, _ in wanted}
        header_written = False
        for r in prov_recs:
            if r.kind == "header":
                if not header_written:
                    prov_lines.extend(r.lines)
                    header_written = True
                    for pk, pv in wanted:
                        prov_lines.append("%s = %s" % (pk, pv))
                continue
            k = simple_key(r)
            if k and k in wkeys:
                continue
            if r.kind == "text":
                prov_lines.extend([l for l in r.lines if l.strip() != ""])
                continue
            prov_lines.extend(r.lines)
        if not header_written:
            prov_lines.append("[model_providers.%s]" % target_prov)
            for pk, pv in wanted:
                prov_lines.append("%s = %s" % (pk, pv))

    out = list(root_lines)
    body_count = len(body_recs)
    prov_placed = False
    if prov_lines and not prov_exists:
        prov_insert_index = body_count
    for bi in range(body_count + 1):
        if prov_lines and not prov_placed and bi == prov_insert_index:
            if out and out[-1].strip() != "":
                out.append("")
            out.extend(prov_lines)
            prov_placed = True
        if bi == body_count:
            break
        r = body_recs[bi]
        if bi == 0 and out and out[-1].strip() != "" and r.lines[0].strip() != "":
            out.append("")
        out.extend(r.lines)
    while out and out[-1].strip() == "":
        out.pop()
    new_text = ("\n".join(out) + "\n") if out else ""
    return {"text": new_text, "state": new_state, "from_mode": cur_mode, "notes": notes,
            "provider": target_prov if to_third else ""}


# ---------------------------------------------------------------- actions

OFFICIAL_API_MARK = os.path.join(CODEX_HOME, ".codex-switch-official-api")


def apply_official_api_mark(top):
    """official-api leaves no trace in config.toml (deprecated forced_login_method is never written),
    so remember it in a sidecar marker while the config still looks like plain official."""
    if os.path.exists(OFFICIAL_API_MARK):
        prov = top.get("model_provider", "")
        if prov in ("", "openai") and get_mode(top) == "official":
            return "official-api"
    return None


def current_provider_id():
    info = read_config_text(CONFIG_PATH)
    if not info["exists"]:
        return ""
    top = root_values(read_toml_records(split_lines(info["text"])))
    return top.get("model_provider", "")


def mode_name(mode):
    if mode == "official":
        return "OpenAI 官方默认 (ChatGPT 登录)"
    if mode == "official-api":
        return "OpenAI 官方 API Key 模式 (OPENAI_API_KEY)"
    if mode == "deepseek-pro":
        return "DeepSeek (deepseek-v4-pro)"
    if mode.startswith("ds"):
        return "DeepSeek"
    if mode in PROVIDERS:
        return PROVIDERS[mode]["label"]
    if mode.startswith("other:"):
        return "其他自定义 provider: " + mode[6:]
    return mode


MODEL_LINE = re.compile(r'(?m)^model\s*=\s*"([^"]*)"')


def do_switch(target):
    info = read_config_text(CONFIG_PATH)
    built = build_config(info["text"], target)
    errs = test_config_text(built["text"])
    if errs:
        say("[X] 生成的配置未通过校验，已放弃写入（原文件未改动）：", "red")
        for e in errs:
            say("    - " + e)
        return 3
    new_text = built["text"]
    os.makedirs(CODEX_HOME, exist_ok=True)
    bak = backup_config()
    prov_id = built["provider"]
    if prov_id:
        p = PROVIDERS[prov_id]
        ki = get_provider_key_info(p)
        if not ki["value"]:
            say("[!] 尚未检测到 %s。" % p["env_key"], "yellow")
            if is_interactive():
                k = read_secret_line("    现在输入 %s API Key 并保存（输入不显示，直接回车跳过；稍后也可用菜单 [2] 设置）" % p["label"])
                if k and k.strip():
                    save_provider_key(p, k)
                else:
                    say("    已跳过。之后可在菜单选 [2] 或运行 %s setkey %s 设置。" % (SCRIPT_NAME, p["id"]))
            else:
                say("    请运行 %s setkey %s 设置，否则 Codex 无法调用 %s。" % (SCRIPT_NAME, p["id"], p["label"]))
        elif not ki["name"]:
            say("[i] %s 使用配置文件 [model_providers.%s] 中的 experimental_bearer_token。" % (p["label"], p["id"]))
        propagate_provider_key(p)
        sync_res = sync_provider_catalog(p)
        if not sync_res["synced"] and sync_res["wrote"]:
            say("[OK] 已写入内置 %s 模型目录: %s" % (p["label"], sync_res["path"]), "green")
        slugs = catalog_slugs(provider_catalog_path(p))
        if slugs and target != "deepseek-pro":
            m = MODEL_LINE.search(new_text)
            if m and m.group(1) not in slugs:
                pick = p["default_model"] if p["default_model"] in slugs else slugs[0]
                new_text = new_text[:m.start()] + "model = " + toml_string(pick) + new_text[m.end():]
                say("[!] 模型 %s 不在 %s 中，已改用 %s。" % (m.group(1), p["catalog"], pick), "yellow")
    if info["exists"] and info["newline"] == "\r\n":
        new_text = new_text.replace("\n", "\r\n")
    write_text_atomic(CONFIG_PATH, new_text)
    write_state(built["state"])
    try:
        if target == "official-api":
            with open(OFFICIAL_API_MARK, "w", encoding="utf-8") as f:
                f.write("official-api\n")
        elif os.path.exists(OFFICIAL_API_MARK):
            os.remove(OFFICIAL_API_MARK)
    except OSError:
        pass
    shown = prov_id if prov_id else target
    say("[OK] 已切换到 %s" % mode_name(shown), "green")
    if prov_id:
        mm = MODEL_LINE.search(new_text)
        if mm:
            say("     当前模型: %s（可在 Codex 桌面端输入框左下角的模型下拉框切换该渠道的其他模型）" % mm.group(1))
    say("     配置文件: %s" % CONFIG_PATH)
    say("     修改前备份: %s" % bak)
    for n in built["notes"]:
        say("[!] " + n, "yellow")
    if target == "official-api" and not get_key_value("OPENAI_API_KEY"):
        say("[!] 尚未检测到 OPENAI_API_KEY 环境变量，官方 API Key 模式需要它。", "yellow")
    if is_interactive():
        prompt_restart()
    else:
        say("     提示: 重启 Codex 桌面端后生效（可运行 %s restart 一键重启）。" % SCRIPT_NAME)
    return 0


def select_provider_interactive(prompt):
    say(prompt)
    for i, pid in enumerate(PROVIDER_ORDER, start=1):
        say("  [%d] %s  (%s)" % (i, PROVIDERS[pid]["label"], PROVIDERS[pid]["env_key"]))
    c = read_line("请选择渠道 (1-4，直接回车取消)")
    if c is None:
        return None
    c = c.strip().lower()
    if re.match(r"^[1-4]$", c):
        return PROVIDERS[PROVIDER_ORDER[int(c) - 1]]
    r = resolve_provider_alias(c)
    if r:
        return PROVIDERS[r]
    return None


def do_setkey(prov_id):
    p = None
    if prov_id:
        alias = resolve_provider_alias(prov_id)
        if alias:
            p = PROVIDERS[alias]
        if not p:
            say("[X] 未知渠道: %s（可用: deepseek | qwen | glm | kimi）" % prov_id, "red")
            return 2
    elif is_interactive():
        p = select_provider_interactive("要设置哪个渠道的 API Key？")
        if not p:
            say("已取消。")
            return 1
    else:
        cur = current_provider_id()
        p = PROVIDERS[cur] if is_third_party(cur) else PROVIDERS["deepseek"]
    k = read_secret_line("请输入 %s API Key（输入时不显示）" % p["label"])
    if save_provider_key(p, k):
        return 0
    return 1


def show_status():
    info = read_config_text(CONFIG_PATH)
    say("================ Codex 当前配置状态 ================")
    src = "(来自 CODEX_HOME)" if os.environ.get("CODEX_HOME", "").strip() else "(默认)"
    say("CODEX_HOME   : %s %s" % (CODEX_HOME, src))
    if info["exists"]:
        say("config.toml  : %s" % CONFIG_PATH)
        records = read_toml_records(split_lines(info["text"]))
        top = root_values(records)
        say("当前模式     : %s" % mode_name(apply_official_api_mark(top) or get_mode(top)))
        for k in MANAGED_TOP:
            v = top[k] if k in top else "(未设置)"
            say("  %-24s = %s" % (k, v))
        errs = test_config_text(info["text"])
        if not errs:
            say("结构校验     : 通过")
        else:
            say("结构校验     : 发现问题", "yellow")
            for e in errs:
                say("    - " + e)
        if "profile" in top:
            say("[!] 顶层存在 profile，可能覆盖 model / model_provider。", "yellow")
    else:
        say("config.toml  : %s (不存在)" % CONFIG_PATH)
        say("当前模式     : OpenAI 官方默认 (尚无配置文件)")
    say("渠道模型目录 :")
    for pid in PROVIDER_ORDER:
        p = PROVIDERS[pid]
        cp = provider_catalog_path(p)
        sl = catalog_slugs(cp)
        if sl:
            say("    %-9s %s (%d 个: %s)" % (p["id"], cp, len(sl), ", ".join(sl)))
        else:
            say("    %-9s %s (不存在)" % (p["id"], cp))
    envvals = read_env_file()
    for n in all_key_env_names():
        e = bool(os.environ.get(n))
        f = bool(envvals.get(n))
        s = "已设置" if (e or f) else "未设置"
        yn = lambda b: "有" if b else "无"
        say("%-17s: %s (环境变量: %s, codex-switch.env: %s)" % (n, s, yn(e), yn(f)))
    say("密钥文件     : %s%s" % (ENV_FILE, "" if os.path.isfile(ENV_FILE) else " (不存在)"))
    b = get_backups()
    say("备份目录     : %s (共 %d 个)" % (BACKUP_DIR, len(b)))
    for item in b[-5:]:
        say("    " + os.path.basename(item[1]))
    say("====================================================")
    return 0


def do_restore():
    b = get_backups()
    if not b:
        say("[!] 没有找到备份 (%s)，无法恢复。" % BACKUP_DIR, "yellow")
        return 1
    latest = b[-1]
    os.makedirs(CODEX_HOME, exist_ok=True)
    safety = None
    if os.path.isfile(CONFIG_PATH):
        os.makedirs(BACKUP_DIR, exist_ok=True)
        safety = os.path.join(BACKUP_DIR, "prerestore-" + _stamp() + ".bak")
        n = 1
        while os.path.exists(safety):
            safety = os.path.join(BACKUP_DIR, "prerestore-%s-%d.bak" % (_stamp(), n))
            n += 1
        shutil.copy2(CONFIG_PATH, safety)
    if latest[2]:
        if os.path.exists(CONFIG_PATH):
            os.remove(CONFIG_PATH)
        say("[OK] 最近一次修改前 config.toml 不存在，已删除当前 config.toml（恢复为不存在）。", "green")
    else:
        shutil.copyfile(latest[1], CONFIG_PATH)
        say("[OK] 已从最近备份恢复 config.toml: %s" % os.path.basename(latest[1]), "green")
    os.remove(latest[1])
    if safety:
        say("     恢复前的版本另存为: %s" % safety)
    info = read_config_text(CONFIG_PATH)
    if info["exists"]:
        if not is_third_party(current_provider_id()):
            write_state(None)
    else:
        write_state(None)
    return 0


def do_test():
    info = read_config_text(CONFIG_PATH)
    top = {}
    if info["exists"]:
        top = root_values(read_toml_records(split_lines(info["text"])))
    mode = apply_official_api_mark(top) or get_mode(top)
    prov = top.get("model_provider", "")
    key = None
    if is_third_party(prov):
        p = PROVIDERS[prov]
        url, who = provider_models_url(p), p["label"]
        ki = get_provider_key_info(p)
        key = ki["value"]
        if key and not ki["name"]:
            say("使用配置文件中的 experimental_bearer_token 进行测试。")
    elif mode == "official-api":
        url, who = "https://api.openai.com/v1/models", "OpenAI API"
        key = get_key_value("OPENAI_API_KEY")
    elif mode.startswith("other:"):
        say("[!] 当前使用自定义 provider '%s'，本脚本不测试它。" % mode[6:], "yellow")
        return 1
    else:
        auth = os.path.join(CODEX_HOME, "auth.json")
        say("当前为 OpenAI 官方默认 (ChatGPT 登录) 模式，登录凭据无法用 API Key 方式检测。")
        if os.path.exists(auth):
            say("[OK] 找到登录凭据文件 %s（内容不显示）。请直接运行 codex 验证。" % auth, "green")
            return 0
        say("[!] 未找到 %s，可能尚未登录 ChatGPT。请运行 codex 并选择登录。" % auth, "yellow")
        return 1
    say("测试 %s 连通性: GET %s" % (who, url))
    if not key:
        say("[X] 未找到对应的 API Key，无法做鉴权测试。", "red")
        return 1
    try:
        status, body = http_get_json(url, key, 20)
        try:
            payload = json.loads(body)
            if isinstance(payload, dict) and payload.get("success") is False:
                say("[X] 服务端返回错误: %s（通常是 API Key 无效）" % payload.get("msg"), "red")
                return 1
        except ValueError:
            pass
        say("[OK] HTTP %d：鉴权成功，%s 可用。" % (status, who), "green")
        return 0
    except urllib.error.HTTPError as e:
        if e.code in (401, 403):
            say("[X] HTTP %d：鉴权失败，API Key 无效或无权限。" % e.code, "red")
        else:
            say("[X] HTTP %d：请求失败。" % e.code, "red")
        return 1
    except Exception as e:
        reason = getattr(e, "reason", e)
        say("[X] 网络请求失败: %s" % reason, "red")
        return 1


def do_sync():
    cur = current_provider_id()
    targets = []
    if is_third_party(cur):
        targets = [cur]
    else:
        say("当前不是第三方渠道，将尝试刷新所有已设置 Key 的渠道模型列表。")
        for pid in PROVIDER_ORDER:
            if get_provider_key_info(PROVIDERS[pid])["value"]:
                targets.append(pid)
        if not targets:
            say("[!] 没有任何第三方渠道设置了 API Key。", "yellow")
            return 1
    ok = False
    for pid in targets:
        res = sync_provider_catalog(PROVIDERS[pid], verbose_fail=True)
        if res["synced"]:
            ok = True
    if ok:
        prompt_restart()
        return 0
    return 1


def current_mode_summary():
    info = read_config_text(CONFIG_PATH)
    if not info["exists"]:
        return "OpenAI 官方 - ChatGPT 订阅账号登录 (尚无配置文件)"
    try:
        top = root_values(read_toml_records(split_lines(info["text"])))
        label = mode_name(apply_official_api_mark(top) or get_mode(top))
        if top.get("model", "") != "" and top["model"] not in label:
            return "%s (%s)" % (label, top["model"])
        return label
    except Exception:
        return "(读取配置失败)"


def show_menu():
    say("")
    say("================ Codex 多渠道模型切换工具 ================")
    say("当前模式: %s" % current_mode_summary(), "cyan")
    say("配置文件: %s" % display_path(CONFIG_PATH))
    say("  [1] 刷新当前渠道模型列表 (同步官网 /models)")
    say("  [2] 设置 / 更新 API Key")
    say("  [3] 切换渠道 / 模型   (DeepSeek / 千问 / GLM / Kimi / OpenAI 官方)")
    say("  [4] 查看当前配置状态")
    say("  [5] 测试当前配置连通性")
    say("  [6] 从最近一次备份恢复 config.toml")
    say("  [7] 一键重启 Codex / ChatGPT 桌面端")
    say("  [0] 退出")
    say("==========================================================")


def switch_menu():
    while True:
        say("")
        say("---------------- 选择要切换的渠道 ----------------")
        say("  [1] DeepSeek            (deepseek-flash 等，自动同步 /models)")
        say("  [2] 千问 / 阿里百炼     (qwen4-max 等，自动同步 /models)")
        say("  [3] 智谱 GLM            (glm-5.4 等，自动同步 /models)")
        say("  [4] 月之暗面 Kimi       (kimi-k3.1-pro 等，自动同步 /models)")
        say("  [5] OpenAI 官方         (ChatGPT 订阅账号登录，无需 API Key)")
        say("  [6] OpenAI 官方 API Key (使用 OPENAI_API_KEY 按量计费)")
        say("  [0] 返回主菜单")
        say("--------------------------------------------------")
        sub = read_line("请选择渠道")
        if sub is None:
            return 0
        sub = sub.strip().lower()
        if sub in ("0", "", "q", "b"):
            return 0
        table = {"1": "deepseek", "ds": "deepseek", "deepseek": "deepseek",
                 "2": "qwen", "qwen": "qwen", "3": "glm", "glm": "glm",
                 "4": "kimi", "kimi": "kimi", "5": "official", "official": "official",
                 "6": "official-api", "official-api": "official-api"}
        if sub in table:
            return do_switch(table[sub])
        say("[!] 无效选择，请输入 0-6。", "yellow")


def do_action(action, arg2):
    return {
        "switch-menu": lambda: switch_menu(),
        "deepseek": lambda: do_switch("deepseek"),
        "deepseek-pro": lambda: do_switch("deepseek-pro"),
        "qwen": lambda: do_switch("qwen"),
        "glm": lambda: do_switch("glm"),
        "kimi": lambda: do_switch("kimi"),
        "official": lambda: do_switch("official"),
        "official-api": lambda: do_switch("official-api"),
        "sync": do_sync,
        "status": show_status,
        "restore": do_restore,
        "setkey": lambda: do_setkey(arg2),
        "test": do_test,
        "restart": restart_codex_desktop,
    }.get(action, lambda: 2)()


def resolve_arg(a):
    return {
        "ds": "deepseek", "ds-flash": "deepseek", "flash": "deepseek", "deepseek": "deepseek",
        "ds-pro": "deepseek-pro", "pro": "deepseek-pro", "deepseek-pro": "deepseek-pro",
        "qwen": "qwen", "bailian": "qwen", "dashscope": "qwen",
        "glm": "glm", "zhipu": "glm", "bigmodel": "glm",
        "kimi": "kimi", "moonshot": "kimi",
        "official": "official", "openai": "official", "official-api": "official-api",
        "sync": "sync", "refresh": "sync", "models": "sync",
        "status": "status", "restore": "restore", "setkey": "setkey", "test": "test", "restart": "restart",
        "1": "sync", "2": "setkey", "3": "switch-menu", "4": "status", "5": "test", "6": "restore",
        "7": "restart", "0": "exit",
    }.get(a.strip().lower())


USAGE = "ds | ds-pro | qwen | glm | kimi | official | official-api | sync | setkey [deepseek|qwen|glm|kimi] | status | test | restore | restart"


def main(argv):
    argv = [a for a in argv if not a.startswith("-psn_")]
    arg = argv[0].strip().strip('"') if len(argv) >= 1 else ""
    arg2 = argv[1].strip().strip('"') if len(argv) >= 2 else ""
    if arg:
        if arg.lower() in ("/?", "-h", "--help", "help"):
            show_menu()
            say("命令行: %s [%s]" % (SCRIPT_NAME, USAGE))
            return 0
        act = resolve_arg(arg)
        if act is None or act == "exit":
            say("[X] 未知参数: %s" % arg, "red")
            say("可用参数: %s" % USAGE)
            return 2
        return do_action(act, arg2)
    while True:
        show_menu()
        choice = read_line("请选择")
        if choice is None:
            break
        choice = choice.strip()
        if choice == "0":
            break
        if choice == "":
            continue
        act = resolve_arg(choice)
        if act is None or act == "exit":
            say("[!] 无效选择，请输入 0-7。", "yellow")
            continue
        try:
            do_action(act, "")
        except Exception as e:
            say("[X] 出错: %s" % e, "red")
    say("再见。")
    return 0


if __name__ == "__main__":
    rc = 0
    try:
        rc = main(sys.argv[1:])
    except KeyboardInterrupt:
        say("")
        say("已取消 (Ctrl+C)。")
        rc = 130
    except EOFError:
        rc = 0
    except UserError as e:
        say("[X] 出错: %s" % e, "red")
        rc = 1
    except Exception as e:
        say("[X] 出错: %s" % e, "red")
        rc = 1
    sys.exit(rc or 0)
CODEX_SWITCH_PAYLOAD
