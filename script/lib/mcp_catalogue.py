#!/usr/bin/env python3
"""The reading half of script/mcp: list the catalogue, compare registrations, repin.

script/agent-policy owns validation and the renders (it embeds its own copy of the rules and
is the only thing that writes /etc). This helper never installs or renders a policy. It
reads the catalogue and the machine-local file for `list`, `install` and `versions`, reads
the agents' own configuration to say whether a server is registered exactly as declared,
and rewrites a pin for `repin`. The shell side validates by running tests/agent-policy.sh
after a repin, and `install` only registers what the installed policy already allows.

Standard library only; Python 3.11 or newer (tomllib), as script/agent-policy needs.

    mcp_catalogue.py rows FILE [--local [--reserved CATALOGUE]]
    mcp_catalogue.py set-version FILE NAME VERSION [--also GOLDEN...]
    mcp_catalogue.py registration claude|codex CONFIG FILE NAME [--local]   (yes|differs|no)
    mcp_catalogue.py command-args FILE NAME [--local]   (one argument per NUL-terminated record)
    mcp_catalogue.py latest-version npm|pypi             (registry JSON on stdin)
    mcp_catalogue.py in-policy claude|codex INSTALLED FILE NAME [--local]
"""

import argparse
import json
import os
import re
import stat
import sys
import tempfile

if sys.version_info < (3, 11):
    sys.exit("python3 3.11 or newer is required (tomllib); found " + sys.version.split()[0])
import tomllib

# Used with fullmatch: `$` in a match would accept a trailing newline.
NAME_RE = re.compile(r"[a-z0-9][a-z0-9-]*")
SOURCES = ("user", "plugin", "connector", "project")
RESOLVERS = {"npx", "uvx", "pipx", "bunx", "pnpm", "dlx"}
REGISTRY = {"npx": "npm", "uvx": "pypi"}
# A concrete version starts with a digit: it cannot be a tag such as latest or next.
VERSION_RE = re.compile(r"^[0-9][0-9A-Za-z.+!_-]*$")
CONTROL = re.compile(r"[\x00-\x1f\x7f]")
# The flags a resolver command may carry before its package spec; the same rule as
# script/agent-policy. A value flag names a package too.
VALUE_FLAGS = ("--package", "-p", "--from")
NO_VALUE_FLAGS = ("-y", "--yes", "-q", "--quiet")


def program(command):
    return command[0].rsplit("/", 1)[-1]


def package_spec_index(command):
    """Index of the package spec in a resolver command, or None."""
    if not command or program(command) not in RESOLVERS:
        return None
    index = 1
    while index < len(command):
        arg = command[index]
        flag, equals, _ = arg.partition("=")
        if flag in VALUE_FLAGS:
            if not equals:
                index += 1
        elif arg in NO_VALUE_FLAGS:
            pass
        elif arg.startswith("-"):
            return None
        else:
            return index
        index += 1
    return None


def split_spec(spec):
    """'@scope/name@1.2' -> ('@scope/name', '1.2'). The version is after the LAST '@' that
    is not the scope's; an unpinned spec ('foo', '@scope/foo') has the version ''."""
    body = spec[1:] if spec.startswith("@") else spec
    if "@" not in body:
        return spec, ""
    package, _, version = spec.rpartition("@")
    return package, version


def load(path):
    with open(path) as handle:
        return json.load(handle)


def read_local(path):
    """The machine-local entries, read ONCE: (entries, problems). Absent or empty is none.

    Its entries become a drop-in that root installs, so script/agent-policy requires the file
    to be the invoking user's alone; the same is required here, from the open descriptor.
    """
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
    except FileNotFoundError:
        return [], []
    except OSError as error:
        return None, [f"cannot be read: {error}"]
    info = os.fstat(fd)
    if not stat.S_ISREG(info.st_mode):
        os.close(fd)
        return None, ["must be a regular file"]
    with os.fdopen(fd, "rb") as handle:
        problems = []
        if info.st_uid != os.getuid():
            problems.append(f"must be owned by you (uid {os.getuid()}); it is owned by uid {info.st_uid}")
        if info.st_mode & 0o022:
            problems.append(f"is writable by group or others (mode {info.st_mode & 0o777:o}); run chmod go-w")
        if problems:
            return None, problems
        raw = handle.read()
    if not raw.strip():
        return [], []
    try:
        return json.loads(raw.decode("utf-8")), []
    except (UnicodeDecodeError, ValueError) as error:
        return None, [f"cannot be read as JSON: {error}"]


def shape_problems(data, reserved=frozenset()):
    """Enough structure to build rows. The rules proper are script/agent-policy's."""
    if not isinstance(data, list):
        return ["top level must be a list"]
    problems = []
    seen = set()
    for index, entry in enumerate(data):
        label = entry.get("name") if isinstance(entry, dict) and isinstance(entry.get("name"), str) else f"[{index}]"
        if not isinstance(entry, dict):
            problems.append(f"{label}: each entry must be an object")
            continue
        name = entry.get("name")
        if not isinstance(name, str) or not NAME_RE.fullmatch(name):
            problems.append(f"{label}: name {name!r} must match ^{NAME_RE.pattern}$")
        elif name in seen:
            problems.append(f"{label}: duplicate name {name!r}")
        elif name in reserved:
            problems.append(f"{label}: name {name!r} is already in the catalogue")
        seen.add(name)
        if entry.get("source", "user") not in SOURCES:
            problems.append(f"{label}: source must be one of {', '.join(SOURCES)}")
        command, url = entry.get("command"), entry.get("url")
        if ("command" in entry) == ("url" in entry):
            problems.append(f"{label}: exactly one of command or url")
        elif "url" in entry and not (isinstance(url, str) and url and not CONTROL.search(url)):
            problems.append(f"{label}: url must be a non-empty string without control characters")
        elif "command" in entry and not (
            isinstance(command, list)
            and command
            and all(isinstance(a, str) and a and not CONTROL.search(a) for a in command)
        ):
            problems.append(f"{label}: command must be a non-empty list of strings without control characters")
    return problems


def entries_of(path, local):
    """(entries, problems) for the catalogue or, with local, the machine-local file."""
    if local:
        data, problems = read_local(path)
        if problems:
            return None, problems
    else:
        try:
            data = load(path)
        except (OSError, ValueError) as error:
            return None, [f"cannot be read as JSON: {error}"]
    return data, []


def row(entry, origin):
    source = entry.get("source", "user")
    if "url" in entry:
        return [entry["name"], source, "url", entry["url"], "-", "-", "-", origin]
    command = entry["command"]
    registry, package, version = "-", "-", "-"
    index = package_spec_index(command)
    if index is not None and program(command) in REGISTRY:
        registry = REGISTRY[program(command)]
        package, version = split_spec(command[index])
    # '-' for anything empty: bash's read collapses adjacent tabs, so an empty field (an
    # unpinned local entry has no version) would shift every field after it.
    fields = [entry["name"], source, "command", " ".join(command), registry, package, version, origin]
    return [field or "-" for field in fields]


def write_atomically(path, text):
    """Replace path with text via a temporary file in the same directory."""
    directory = os.path.dirname(os.path.abspath(path))
    handle, temporary = tempfile.mkstemp(dir=directory, prefix=".mcp-catalogue-")
    try:
        with os.fdopen(handle, "w") as out:
            out.write(text)
        os.chmod(temporary, os.stat(path).st_mode & 0o777)
        os.replace(temporary, path)
    except BaseException:
        if os.path.exists(temporary):
            os.unlink(temporary)
        raise


def line(entry):
    """One catalogue entry, in the catalogue's formatting."""
    parts = [f'"name": {json.dumps(entry["name"])}']
    if "source" in entry:
        parts.append(f'"source": {json.dumps(entry["source"])}')
    for key in ("command", "url"):
        if key in entry:
            parts.append(f'"{key}": {json.dumps(entry[key])}')
    return "  { " + ", ".join(parts) + " }"


def canonical(data):
    if not data:
        return "[]\n"
    return "[\n" + ",\n".join(line(e) for e in data) + "\n]\n"


def set_version(path, data, name, version, also):
    """Return an error message, or None after rewriting path (and the golden files in ALSO).

    Everything is built and checked first; nothing is written until all of it is sound, so a
    refusal never truncates or half-writes a file. A golden file carries the pin as a quoted
    string (a JSON string is a TOML basic string here), so the old quoted spec is replaced by
    the new one, and a file that does not carry it stops the whole change.
    """
    # fullmatch: `$` in a match would accept a trailing newline.
    if not isinstance(version, str) or not VERSION_RE.fullmatch(version):
        return f"{version!r} is not a concrete version (it must start with a digit; no tags, spaces or '@')"
    problems = shape_problems(data)
    if problems:
        return f"{path}: " + "; ".join(problems)
    for entry in data:
        if entry["name"] == name:
            break
    else:
        return f"{name} is not in {path}"
    command = entry.get("command")
    index = package_spec_index(command) if isinstance(command, list) else None
    if index is None:
        return f"{name} has no version to pin"
    old_spec = command[index]
    package, _ = split_spec(old_spec)
    new_spec = f"{package}@{version}"
    command[index] = new_spec
    texts = [(path, canonical(data))]
    for golden in also:
        try:
            with open(golden) as handle:
                text = handle.read()
        except OSError as error:
            return f"{golden}: cannot be read: {error}"
        quoted = json.dumps(old_spec)
        if quoted not in text:
            return f"{golden} does not carry {name}'s pin {old_spec}; nothing was written"
        texts.append((golden, text.replace(quoted, json.dumps(new_spec))))
    for target, text in texts:
        write_atomically(target, text)
    return None


def find(data, name):
    for entry in data:
        if isinstance(entry, dict) and entry.get("name") == name:
            return entry
    return None


def command_list(server):
    """[command, *args] from a registration, or None."""
    if isinstance(server.get("command"), str):
        args = server.get("args") or []
        if isinstance(args, list):
            return [server["command"], *args]
    return None


def registration_state(agent, config, entry):
    """yes | differs | no: is the entry registered with the agent exactly as declared?

    Commands are compared as argument lists, so "a b" is not ["a", "b"].
    """
    if not isinstance(config, dict):
        return "no"
    servers = config.get("mcpServers" if agent == "claude" else "mcp_servers")
    server = servers.get(entry["name"]) if isinstance(servers, dict) else None
    if not isinstance(server, dict):
        return "no"
    if "url" in entry:
        return "yes" if server.get("url") == entry["url"] else "differs"
    return "yes" if command_list(server) == entry["command"] else "differs"


def in_policy(agent, installed, entry):
    """Is the entry allowed, by content, in the installed policy file?"""
    if not isinstance(installed, dict):
        return False
    if agent == "claude":
        allowed = installed.get("allowedMcpServers")
        wanted = {"serverUrl": entry["url"]} if "url" in entry else {"serverCommand": entry["command"]}
        return isinstance(allowed, list) and wanted in allowed
    servers = installed.get("mcp_servers")
    server = servers.get(entry["name"]) if isinstance(servers, dict) else None
    if "url" in entry:
        wanted = {"identity": {"url": entry["url"]}}
    else:
        wanted = {
            "identity": {
                "command": {
                    "executable": entry["command"][0],
                    "args": [{"match": "exact", "value": a} for a in entry["command"][1:]],
                }
            }
        }
    return server == wanted


def load_agent_config(agent, path):
    """The agent's configuration, or {} when it is absent or unreadable."""
    try:
        if agent == "claude":
            return load(path)
        with open(path, "rb") as handle:
            return tomllib.load(handle)
    except (OSError, ValueError):
        return {}


def fail(message):
    print(message, file=sys.stderr)
    return 1


def main(argv=None):
    parser = argparse.ArgumentParser(prog="mcp_catalogue.py")
    sub = parser.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("rows")
    p.add_argument("file")
    p.add_argument("--local", action="store_true")
    p.add_argument("--reserved")
    p = sub.add_parser("set-version")
    p.add_argument("file")
    p.add_argument("name")
    p.add_argument("version")
    p.add_argument("--also", nargs="*", default=[])
    p = sub.add_parser("registration")
    p.add_argument("agent", choices=("claude", "codex"))
    p.add_argument("config")
    p.add_argument("file")
    p.add_argument("name")
    p.add_argument("--local", action="store_true")
    p = sub.add_parser("command-args")
    p.add_argument("file")
    p.add_argument("name")
    p.add_argument("--local", action="store_true")
    p = sub.add_parser("latest-version")
    p.add_argument("registry", choices=("npm", "pypi"))
    p = sub.add_parser("in-policy")
    p.add_argument("agent", choices=("claude", "codex"))
    p.add_argument("installed")
    p.add_argument("file")
    p.add_argument("name")
    p.add_argument("--local", action="store_true")
    args = parser.parse_args(argv)

    if args.cmd == "latest-version":
        try:
            body = json.load(sys.stdin)
            latest = body["dist-tags"]["latest"] if args.registry == "npm" else body["info"]["version"]
        except (ValueError, KeyError, TypeError) as error:
            return fail(f"no version in the registry answer: {error!r}")
        if not isinstance(latest, str) or not VERSION_RE.fullmatch(latest):
            return fail(f"the registry answered {latest!r}, which is not a concrete version")
        print(latest)
        return 0

    local = getattr(args, "local", False)
    data, problems = entries_of(args.file, local)
    reserved = frozenset()
    if args.cmd == "rows" and local and args.reserved and not problems:
        try:
            reserved = frozenset(e.get("name") for e in load(args.reserved) if isinstance(e, dict))
        except (OSError, ValueError, TypeError) as error:
            problems = [f"the catalogue cannot be read: {error}"]
    if not problems and args.cmd in ("rows", "command-args", "registration", "in-policy"):
        problems = shape_problems(data, reserved)
    if problems:
        print(f"{args.file}:", file=sys.stderr)
        for problem in problems:
            print(f"  - {problem}", file=sys.stderr)
        return 1

    if args.cmd == "rows":
        for entry in data:
            print("\t".join(row(entry, "local" if local else "catalogue")))
        return 0
    if args.cmd == "set-version":
        error = set_version(args.file, data, args.name, args.version, args.also)
        return fail(error) if error else 0

    entry = find(data, args.name)
    if entry is None:
        return fail(f"{args.name} is not in {args.file}")
    if args.cmd == "registration":
        print(registration_state(args.agent, load_agent_config(args.agent, args.config), entry))
    elif args.cmd == "command-args":
        if "command" not in entry:
            return fail(f"{args.name} has no command")
        for arg in entry["command"]:
            sys.stdout.write(arg + "\0")
    elif args.cmd == "in-policy":
        return 0 if in_policy(args.agent, load_agent_config(args.agent, args.installed), entry) else 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
