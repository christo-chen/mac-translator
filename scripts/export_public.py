#!/usr/bin/env python3
"""Export committed source into a separate repository; Python standard library only."""
import argparse
import fnmatch
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import subprocess
import sys
import tempfile
import unicodedata

DEFAULT_AUTHOR_NAME = "christo-chen"
DEFAULT_AUTHOR_EMAIL = "christo-chen@users.noreply.github.com"
MAX_BYTES = 10_000_000
MANIFEST = "mac-translator-public-export.json"
POLICY = "scripts/public-export-excludes.txt"
FINGERPRINTS = "scripts/oxford-sample-fingerprints.json"


class ExportError(Exception):
    pass


def git(root, *args, check=True, data=None):
    # Disable external hooks/signers and environment-supplied repository redirects.
    child = dict(os.environ)
    for key in list(child):
        if key.startswith("GIT_") or key in ("DEEPSEEK_API_KEY", "CLOUDFLARE_API_TOKEN", "CLOUDFLARE_API_KEY", "CF_API_TOKEN", "CF_API_KEY"):
            child.pop(key, None)
    command = ["git", "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false", "-C", str(root), *args]
    result = subprocess.run(command, input=data, capture_output=True, env=child)
    if check and result.returncode:
        raise ExportError("Git operation failed; no command output was disclosed.")
    return result


def excluded(path, patterns):
    result = False
    for rule in patterns:
        allow = rule.startswith("!");pattern = rule[1:] if allow else rule
        matches = fnmatch.fnmatchcase(path,pattern) or (pattern.endswith("/**") and path==pattern[:-3])
        if pattern.startswith("**/"): matches = matches or fnmatch.fnmatchcase(path,pattern[3:])
        if matches: result = not allow
    return result


def tokens(text):
    return re.findall(r"[^\W\d_]+(?:['’][^\W\d_]+)?", unicodedata.normalize("NFC", text).lower())


def fingerprints(text):
    words = tokens(text)
    for i in range(len(words)-7):
        yield hashlib.sha256(" ".join(words[i:i+8]).encode()).hexdigest(), words[i]


def private_values(source):
    """Read identities in memory, never print or persist them in the export."""
    values = set()
    history = git(source, "log", "--all", "--format=%ae%n%ce", check=False).stdout.decode("utf-8", "replace")
    history += "\n"+git(source,"config","--get","user.email",check=False).stdout.decode("utf-8","replace")
    for email in history.splitlines():
        if email and not email.lower().endswith("@users.noreply.github.com"):
            values.add(email)
    identities = git(source,"log","--all","--format=%an%n%cn",check=False).stdout.decode("utf-8","replace")
    identities += "\n"+git(source,"config","--get","user.name",check=False).stdout.decode("utf-8","replace")
    for name in identities.splitlines():
        if " " in name.strip() or re.search(r"[\u3400-\u9fff]{2}",name):
            values.add(name.strip())
    config = source / "App/Config/Local.xcconfig"
    if config.is_symlink(): raise ExportError("Local signing configuration cannot be a symbolic link.")
    if config.is_file():
        # Only extract the requested signing identifier, not other local settings.
        for line in config.read_text().splitlines():
            match = re.fullmatch(r'\s*DEVELOPMENT_TEAM\s*=\s*"?([A-Z0-9]{10})"?\s*(?://.*)?', line)
            if match:
                values.add(match[1])
    return values


def scan(root, paths, private=(), known_oxford=()):
    findings = set()
    key = re.compile(r"\b" + "s" + "k-" + r"[A-Za-z0-9_-]{16,}")
    header = re.compile(r"authorization\s*:\s*bearer\b", re.I)
    private_key = re.compile(r"-----BEGIN (?:[A-Z0-9]+ )?PRIVATE KEY-----")
    email = re.compile(r"[A-Za-z0-9_.+%-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
    homes = re.compile(r"/Users/[A-Za-z0-9._-]+(?:/|\b)")
    phones = [re.compile(r"(?<![\w])(?:\+?86[ -]?)?1[3-9]\d{9}(?![\w])"),
              re.compile(r"(?<![\w])0(?:7(?:[ -]?\d){9}|8(?:[ -]?\d){8})(?![\w])"),
              re.compile(r"(?<![\w])\+\d{1,3}[ -]?(?:\d[ -]?){8,13}\d(?!\d)"),
              re.compile(r"(?<!\d)\(?\d{3}\)?[ .-]\d{3}[ .-]\d{4}(?!\d)")]
    old_names = {"Oxford"+"Detail.json", "Oxford"+"Chinese.json"}
    for relative in paths:
        path = root / relative
        if path.is_symlink() or not path.is_file():
            findings.add((relative, 1, "unsupported_file")); continue
        if path.stat().st_size > MAX_BYTES:
            findings.add((relative, 1, "over_10_MB")); continue
        if path.name in old_names:
            findings.add((relative, 1, "original_oxford_filename"))
        text = path.read_bytes().decode("utf-8", "replace")
        for number, line in enumerate(text.splitlines(), 1):
            for pattern, code in [(key,"key_prefix"),(header,"authorization_header"),(private_key,"private_key"),(homes,"personal_home")]:
                if pattern.search(line): findings.add((relative,number,code))
            public_credit = (relative == "LICENSE" and line == "Copyright (c) 2026 "+DEFAULT_AUTHOR_NAME) or (relative == "scripts/export_public.py" and line == 'DEFAULT_AUTHOR_NAME = "'+DEFAULT_AUTHOR_NAME+'"')
            if any(value and value.casefold() in line.casefold() and not (value == DEFAULT_AUTHOR_NAME and public_credit) for value in private):
                findings.add((relative,number,"private_identity"))
            # Preserve upstream licence contacts; private identities above remain blocked.
            if not relative.startswith("App/Resources/Licenses/"):
                for match in email.finditer(line):
                    if not match[0].lower().endswith("@users.noreply.github.com"):
                        findings.add((relative,number,"email"))
            if any(pattern.search(line) for pattern in phones):
                findings.add((relative,number,"phone"))
        if known_oxford:
            # Check across wrapped lines too; retain hashes rather than copyrighted text.
            normalized = unicodedata.normalize("NFC",text).lower()
            matches = list(re.finditer(r"[^\W\d_]+(?:['’][^\W\d_]+)?",normalized))
            words = [match[0] for match in matches]
            for i in range(len(words)-7):
                digest = hashlib.sha256(" ".join(words[i:i+8]).encode()).hexdigest()
                if digest in known_oxford:
                    # Report a location without echoing any matched content.
                    findings.add((relative,normalized.count("\n",0,matches[i].start())+1,"original_oxford_fingerprint")); break
    return sorted(findings)


def safe_path(value):
    p = PurePosixPath(value)
    return bool(value) and not p.is_absolute() and ".." not in p.parts and ".git" not in p.parts and not any(ord(c) < 32 for c in value)


def export(source, destination, name=DEFAULT_AUTHOR_NAME, email=DEFAULT_AUTHOR_EMAIL, message=None):
    source = Path(source).resolve(); destination = Path(destination).expanduser().absolute()
    if destination.is_symlink(): raise ExportError("Output cannot be a symbolic link.")
    destination = destination.resolve()
    if destination == source or source in destination.parents or destination in source.parents:
        raise ExportError("Source and output must be separate, non-nested directories.")
    if not name.strip() or not re.fullmatch(r"[^\s<>@]+@[^\s<>@]+\.[^\s<>@]+",email) or any(c in name+email for c in "\r\n<>"):
        raise ExportError("Invalid public author name or email.")
    head = git(source,"rev-parse","HEAD").stdout.decode().strip()
    policy_result = git(source,"show",head+":"+POLICY,check=False)
    if policy_result.returncode: raise ExportError("Commit export scripts and release configuration before the first export.")
    policy = policy_result.stdout.decode()
    patterns = [line.strip() for line in policy.splitlines() if line.strip() and not line.lstrip().startswith("#")]
    tracked = set(git(source,"ls-files","-z").stdout.decode().split("\0"))
    dirty = git(source,"diff","--name-only","-z",head).stdout.decode().split("\0")
    if any(p and not excluded(p,patterns) for p in dirty):
        raise ExportError("Commit changes to exportable tracked files before exporting.")
    entries = {}
    for row in git(source,"ls-tree","-rz","--full-tree",head).stdout.split(b"\0"):
        if not row: continue
        meta, raw_path = row.split(b"\t",1); mode,kind,oid = meta.decode().split(); path=raw_path.decode()
        if path not in tracked or excluded(path,patterns): continue
        if not safe_path(path) or mode not in ("100644","100755") or kind != "blob":
            raise ExportError("Unsupported tracked path; export stopped.")
        entries[path] = (mode,oid)
    if not entries: raise ExportError("No exportable committed files.")
    version_source = git(source,"show",head+":App/Config/Base.xcconfig").stdout.decode()
    version = re.search(r"^MARKETING_VERSION\s*=\s*([0-9]+\.[0-9]+\.[0-9]+)\s*$",version_source,re.M)
    if not version: raise ExportError("Missing centralized release version.")
    known_oxford = set(json.loads(git(source,"show",head+":"+FINGERPRINTS).stdout))
    previous = set(); initial = True
    if destination.exists() and any(destination.iterdir()):
        if not (destination/".git").is_dir() or (destination/".git").is_symlink():
            raise ExportError("Nonempty output must be an earlier public export.")
        manifest = destination/".git"/MANIFEST
        try: previous = set(json.loads(manifest.read_text())["paths"])
        except (OSError,ValueError,KeyError,TypeError): raise ExportError("Output lacks a valid export manifest.")
        if any(not isinstance(p,str) or not safe_path(p) for p in previous): raise ExportError("Invalid export manifest.")
        if git(destination,"status","--porcelain","--untracked-files=all").stdout:
            raise ExportError("Output has local changes; nothing was overwritten.")
        current = set(filter(None,git(destination,"ls-files","-z").stdout.decode().split("\0")))
        if current != previous: raise ExportError("Output contains files not managed by this exporter.")
        if git(destination,"symbolic-ref","--short","HEAD").stdout.strip() != b"main":
            raise ExportError("Output must be on its main branch.")
        initial = False
    destination.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".public-export-",dir=destination.parent) as temporary:
        staging=Path(temporary);oversized=[]
        for path,(mode,oid) in entries.items():
            size=int(git(source,"cat-file","-s",oid).stdout)
            if size > MAX_BYTES: oversized.append((path,1,"over_10_MB"));continue
            target=staging/path;target.parent.mkdir(parents=True,exist_ok=True)
            target.write_bytes(git(source,"cat-file","blob",oid).stdout);target.chmod(0o755 if mode=="100755" else 0o644)
        findings=sorted(oversized+scan(staging,[p for p in entries if (staging/p).exists()],private_values(source),known_oxford))
        if findings:
            for path,line,code in findings: print(f"{path}:{line}: {code}",file=sys.stderr)
            raise ExportError("Safety check failed; public repository was not changed or committed.")
        destination.mkdir(exist_ok=True)
        # Reject ignored-path collisions and linked parent directories as well.
        for path in entries:
            target=destination/path
            if any(p.is_symlink() for p in [target,*target.parents] if p!=destination.parent):
                raise ExportError("Output contains a symbolic link; nothing was copied.")
            if path not in previous and target.exists(): raise ExportError("Output file collision; nothing was copied.")
        if initial: git(destination,"init","--initial-branch=main")
        for path in previous-set(entries):
            (destination/path).unlink()
        for path in entries:
            target=destination/path;target.parent.mkdir(parents=True,exist_ok=True);shutil.copy2(staging/path,target)
        git(destination,"add","--all","--",*sorted(set(entries)|previous))
        changed=git(destination,"diff","--cached","--quiet",check=False).returncode
        if changed not in (0,1): raise ExportError("Unable to inspect staged export.")
        if changed:
            title="Initial public release v"+version[1] if initial else (message or "Update public release v"+version[1])
            # Command-scoped identity, leaving user/remote configuration intact.
            git(destination,"-c","user.name="+name,"-c","user.email="+email,"commit","--no-verify","-m",title)
        (destination/".git"/MANIFEST).write_text(json.dumps({"paths":sorted(entries)},indent=2)+"\n")
    print(f"Exported {len(entries)} files; "+("created one public commit." if changed else "no changes, no new commit."))
    return bool(changed)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output","-o",type=Path,default=Path.home()/"Desktop/mac-translator-public")
    parser.add_argument("--message","-m")
    parser.add_argument("--author-name",default=DEFAULT_AUTHOR_NAME)
    parser.add_argument("--author-email",default=DEFAULT_AUTHOR_EMAIL)
    args=parser.parse_args()
    try: export(Path(__file__).resolve().parents[1],args.output,args.author_name,args.author_email,args.message)
    except (ExportError,OSError,ValueError) as error:
        # OS/subprocess errors may include private absolute paths; expose only controlled errors.
        print(str(error) if isinstance(error,ExportError) else "Export failed; inspect file permissions and input format.",file=sys.stderr)
        return 1
    return 0


if __name__=="__main__": sys.exit(main())
