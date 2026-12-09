"""Maintain the owned portion of each global instruction file."""

import os
import re
import stat
import sys
import tempfile
from pathlib import Path


WORKFLOW = ("D-EPCT-START", "D-EPCT-END")
COMMON = ("SKILLZ-COMMON-START", "SKILLZ-COMMON-END")
PROFILE = ("SKILLZ-PROFILE-START", "SKILLZ-PROFILE-END")
SHARED = (
    ("PROJECT-RULES-START", "PROJECT-RULES-END"),
    ("portly:managed-rule:start", "portly:managed-rule:end"),
    ("RTK-CONSERVATIVE-START", "RTK-CONSERVATIVE-END"),
)


def marker(name):
    return f"<!-- {name} -->".encode()


def section(text, names):
    """Return one complete line-delimited section, or refuse an ambiguous edit."""
    bounds = []
    for name in names:
        pattern = rb"(?m)^" + re.escape(marker(name)) + rb"\r?(?:\n|$)"
        bounds.append(list(re.finditer(pattern, text)))
    starts, ends = bounds
    if not starts and not ends:
        return b""
    if len(starts) != 1 or len(ends) != 1 or ends[0].start() < starts[0].end():
        raise ValueError(f"ambiguous instruction markers: {names[0]} / {names[1]}")
    return text[starts[0].start():ends[0].end()]


def append_block(text, block):
    if not text or text.endswith(b"\n\n"):
        return text + block
    return text + (b"\n" if text.endswith(b"\n") else b"\n\n") + block


def profile_title(provider):
    return b"# Gemini Instructions" if provider == "gemini" else b"# Agent Instructions"


def legacy_header(provider):
    signature = (
        profile_title(provider) + b"\n\n<!-- Auto-generated from ~/.claude/CLAUDE.md by Skillz-Claude installer. -->\n"
        + f"<!-- Edit ~/.claude/CLAUDE.md and re-run `./install.sh update {provider}` to update. -->\n\n".encode()
    )
    return re.compile(rb"(?m)^" + re.escape(signature).replace(re.escape(b"\n"), rb"\r?\n"))


def migrate_legacy(text, provider, personal):
    match = legacy_header(provider).search(text)
    if not match:
        return text
    # The old installer dropped the first Claude line, even when it opened a block.
    prefix, body = text[:match.start()], text[match.end():]
    for names in (*SHARED, ("PROJECT-MEMORY-START", "PROJECT-MEMORY-END"), WORKFLOW):
        if marker(names[1]) in body and marker(names[0]) not in body:
            current = section(personal, names)
            missing_first_line = current.partition(b"\n")[2]
            if personal.splitlines()[:1] == [marker(names[0])] or (
                missing_first_line and body.startswith(missing_first_line)
            ):
                body = marker(names[0]) + b"\n" + body
    workflow = section(body, WORKFLOW)
    if workflow:
        body = body.replace(workflow, b"", 1)
    # Identical shared blocks will be refreshed in the owned profile. Divergent
    # copies stay outside that profile as provider-local overrides.
    for names in SHARED:
        inherited = section(personal, names)
        previous = section(body, names)
        if previous and previous == inherited:
            body = body.replace(previous, b"", 1)
        elif previous:
            print(f"{provider}: kept local {names[0]} block; remove it to inherit future updates", file=sys.stderr)
    return prefix + profile_title(provider) + b"\n" + body


def render(provider, existing, template, personal):
    if provider == "claude":
        if not existing:
            return template
        old = section(existing, WORKFLOW)
        new = section(template, WORKFLOW)
        if not new:
            raise ValueError("missing Claude workflow in template")
        return existing.replace(old, new, 1) if old else append_block(existing, new)

    common = section(template, COMMON)
    if not common:
        raise ValueError("missing portable rules in template")
    text = migrate_legacy(existing, provider, personal) if existing else profile_title(provider) + b"\n"
    owned = section(text, PROFILE)
    local = text.replace(owned, b"", 1) if owned else text
    blocks = [b"\n".join(common.splitlines()[1:-1]).strip()]
    for names in SHARED:
        shared = section(personal, names)
        if not shared or section(local, names):
            continue
        # Portly/RTK can be embedded inside PROJECT-RULES. Emit these separately
        # so a provider's local override also wins over an inherited nested rule.
        if names == SHARED[0]:
            for nested in SHARED[1:]:
                nested_block = section(shared, nested)
                if nested_block:
                    shared = shared.replace(nested_block, b"", 1)
        blocks.append(shared.rstrip(b"\r\n"))
    profile = marker(PROFILE[0]) + b"\n" + b"\n\n".join(blocks) + b"\n" + marker(PROFILE[1]) + b"\n"
    return text.replace(owned, profile, 1) if owned else append_block(text, profile)


def install(provider, target, template, claude):
    # Dotfiles managed through links belong to the user's dotfile manager.
    if target.is_symlink():
        print(f"Preserved linked instruction file: {target}", file=sys.stderr)
        return
    old = target.read_bytes() if target.exists() else b""
    personal = claude.read_bytes() if provider != "claude" and claude.is_file() else b""
    new = render(provider, old, template.read_bytes(), personal)
    if new == old:
        return
    if provider != "claude" and legacy_header(provider).search(old):
        # Preserve any edits inside the former generated workflow on migration.
        backup = target.with_name(target.name + ".pre-skillz-profile")
        try:
            os.link(target, backup)
        except FileExistsError:
            if backup.is_symlink() or not target.samefile(backup):
                raise ValueError(f"migration backup already exists: {backup}") from None
    mode = stat.S_IMODE(target.stat().st_mode) if target.exists() else 0o600
    temp = tempfile.NamedTemporaryFile(dir=target.parent, delete=False)
    path = Path(temp.name)
    try:
        with temp:
            temp.write(new)
        os.chmod(path, mode)
        os.replace(path, target)
    finally:
        path.unlink(missing_ok=True)


if __name__ == "__main__":
    try:
        install(sys.argv[1], *map(Path, sys.argv[2:]))
    except (OSError, ValueError) as error:
        sys.exit(f"Could not update {sys.argv[2]}: {error}")
