#!/usr/bin/env python3
# ============================================================================
# merge-dependabot-config.py -- keep a repo's own Dependabot settings across a
# template upgrade.
# ============================================================================
# WHY THIS EXISTS
#
# apply-to-existing.sh reinstalls .github/dependabot.yml from the template's
# dependabot.yml.example on every upgrade. Until v7.7.1 that was a plain copy, so
# a repo's own settings were replaced without a word. On 2026-11-25 the v7.5.0
# upgrade PRs gocorp1/trakcourt-website#51 and gocorp1/trakaqua-website#40 lost
# their npm `ignore:` lists (tailwindcss, next, eslint-config-next, typescript,
# eslint, schema-dts, ...). Those rules existed because Dependabot majors had
# broken every deploy of those sites twice that month. They were restored by
# hand; the weekly fleet-wave runs the same script on 5 repos a week.
#
# WHAT IT DOES
#
#   merge-dependabot-config.py <installed> <previous>
#
# <installed> is the template's config as just installed (edited in place).
# <previous> is the repo's own config from before the upgrade. Per update block,
# matched on (package-ecosystem, directory):
#   - every key the repo set is kept as the repo wrote it, with its comments
#     (cooldown, groups, schedule, open-pull-requests-limit, labels, ...);
#   - `ignore:` is the UNION: the repo's entries, then any template entry the
#     repo does not already have;
#   - a key only the template has is added (so a repo with no `cooldown` gains
#     the template's, which tests/security-pipeline-test.sh requires);
#   - a block only the template has is added; a block only the repo has is kept.
# Top-level keys the repo has and the template lacks (`registries:`) are kept.
# The template's header comment and `version:` are used. Run the pruner after:
# it still drops any block with no manifest.
#
# Line-based on purpose, like prune-dependabot-ecosystems.sh: stdlib only (the
# fleet-wave image and Git Bash need nothing installed), and comments survive.
# When PyYAML is importable the result is also parsed and checked: every entry,
# cooldown and group the repo had must be in it. If that check fails, or the
# repo's file cannot be read as a Dependabot config, NOTHING is written and the
# exit is 3: the caller keeps the template's copy and parks the repo's for a
# person (an invalid file -- trakaqua-website's was -- is not something to guess
# at).
#
# Exit: 0 merged (or nothing to merge) · 3 cannot merge, <installed> untouched ·
# 2 usage. Prints one line per kept setting, pure ASCII (Git Bash hands Python a
# cp1252 stdout).
# ============================================================================
import pathlib
import re
import sys

PFX = "[dependabot-merge]"
HEAD_RE = re.compile(r"^(\s*)-\s+package-ecosystem:\s*(.+?)\s*(?:#.*)?$")
TOP_RE = re.compile(r"^([A-Za-z0-9_-]+):")
BLANK_OR_COMMENT = re.compile(r"^\s*(#.*)?$")
COMMENT = re.compile(r"^\s*#")


class Unmergeable(Exception):
    pass


def indent(line):
    return len(line) - len(line.lstrip(" "))


def unquote(v):
    v = v.strip()
    if len(v) >= 2 and v[0] == v[-1] and v[0] in "\"'":
        v = v[1:-1]
    return v


def norm_dir(d):
    d = unquote(d or "/")
    d = "/" + d.strip("/")
    return d


def reindent(lines, delta):
    out = []
    for l in lines:
        if not l.strip() or delta == 0:
            out.append(l)
        elif delta > 0:
            out.append(" " * delta + l)
        else:
            cut = min(-delta, indent(l))
            out.append(l[cut:])
    return out


class Block:
    """One `- package-ecosystem:` item: leading comments, then key spans."""

    def __init__(self, lines, head_idx):
        self.lead = lines[:head_idx]          # blank/comment lines above the head
        head = lines[head_idx]
        m = HEAD_RE.match(head)
        self.item_indent = len(m.group(1))
        self.eco = unquote(m.group(2))
        self.col = head.index("package-ecosystem")   # key column inside the item
        body = lines[head_idx:]
        # Trailing blank lines are the separator, not part of the last key.
        n = len(body)
        while n > 1 and not body[n - 1].strip():
            n -= 1
        self.trail = body[n:]
        body = body[:n]
        key_re = re.compile(r"^ {%d}([A-Za-z0-9_-]+):" % self.col)
        starts = []                                    # (name, index of key line)
        for i, l in enumerate(body):
            if i == 0:
                starts.append(("package-ecosystem", 0))
                continue
            km = key_re.match(l)
            if km:
                starts.append((km.group(1), i))
        # A key owns the contiguous comment lines directly above it.
        spans = []
        for k, (name, i) in enumerate(starts):
            s = i
            while k > 0 and s - 1 > starts[k - 1][1] and COMMENT.match(body[s - 1]) \
                    and indent(body[s - 1]) >= self.col:
                s -= 1
            spans.append([name, s])
        self.keys = []                                 # [(name, [lines])]
        for k, (name, s) in enumerate(spans):
            e = spans[k + 1][1] if k + 1 < len(spans) else len(body)
            self.keys.append((name, body[s:e]))
        # Body lines that are not inside any key (impossible after the head) are
        # carried on the head key by construction.

    def key(self, name):
        for n, ls in self.keys:
            if n == name:
                return ls
        return None

    def directory(self):
        ls = self.key("directory")
        if ls is None:
            return "/"
        for l in ls:
            m = re.match(r"^\s*directory:\s*(.*?)\s*(?:#.*)?$", l)
            if m:
                return norm_dir(m.group(1))
        return "/"

    def ident(self):
        return (self.eco, self.directory())

    def shifted(self, delta):
        """The same block, every line moved `delta` columns (a repo that writes
        its list items at column 0 next to the template's at column 2)."""
        return Block(reindent(self.render(), delta), len(self.lead))

    def render(self):
        out = list(self.lead)
        for _, ls in self.keys:
            out.extend(ls)
        out.extend(self.trail)
        return out


def parse(text, what):
    lines = text.splitlines(keepends=True)
    lines = [l if l.endswith("\n") else l + "\n" for l in lines]
    upd = [i for i, l in enumerate(lines) if re.match(r"^updates:\s*(#.*)?$", l)]
    if len(upd) != 1:
        raise Unmergeable("%s has no single top-level `updates:` list" % what)
    u = upd[0]
    # The updates list runs until the next top-level key.
    end = len(lines)
    for i in range(u + 1, len(lines)):
        if TOP_RE.match(lines[i]):
            end = i
            break
    items = lines[u + 1:end]
    heads = [i for i, l in enumerate(items) if HEAD_RE.match(l)]
    if not heads:
        raise Unmergeable("%s declares no `- package-ecosystem:` entry" % what)
    for i, l in enumerate(items[:heads[0]]):
        if not BLANK_OR_COMMENT.match(l):
            raise Unmergeable("%s: unexpected line under `updates:`: %r" % (what, l.strip()))
    if "\t" in "".join(lines):
        raise Unmergeable("%s contains a tab character (invalid YAML indentation)" % what)

    def owned_start(h):
        i = h
        while i > 0 and BLANK_OR_COMMENT.match(items[i - 1]):
            i -= 1
        return i

    starts = [owned_start(h) for h in heads]
    starts[0] = 0
    blocks = []
    for n, h in enumerate(heads):
        e = starts[n + 1] if n + 1 < len(heads) else len(items)
        chunk = items[starts[n]:e]
        blocks.append(Block(chunk, h - starts[n]))
    # Top-level sections other than version/updates, in order, with their body.
    tops = []
    i = 0
    while i < len(lines):
        m = TOP_RE.match(lines[i])
        if m and i != u and m.group(1) not in ("version", "updates"):
            j = i + 1
            while j < len(lines) and not TOP_RE.match(lines[j]):
                j += 1
            # Do not swallow the comment run that belongs to the next section.
            k = j
            while k > i + 1 and BLANK_OR_COMMENT.match(lines[k - 1]):
                k -= 1
            tops.append((m.group(1), lines[i:k], i < u))
            i = j
            continue
        i += 1
    return {"lines": lines, "u": u, "end": end, "blocks": blocks, "tops": tops}


def ignore_items(span, col):
    """Split an `ignore:` span into (preamble, items, item_indent). None when the
    value is not a block list (flow style or something stranger)."""
    first = None
    for i, l in enumerate(span):
        if re.match(r"^ {%d}ignore:" % col, l):
            first = i
            break
    if first is None:
        return None
    if re.sub(r"#.*", "", span[first].split(":", 1)[1]).strip():
        return None                                   # `ignore: [...]`
    pre = span[:first + 1]
    rest = span[first + 1:]
    dash = [i for i, l in enumerate(rest) if re.match(r"^\s*-\s", l)]
    if not dash:
        return (pre, [], None, rest)
    ic = indent(rest[dash[0]])
    item_starts = [i for i in dash if indent(rest[i]) == ic]
    items = []
    for n, s in enumerate(item_starts):
        b = s
        while b > 0 and COMMENT.match(rest[b - 1]) and (n == 0 or b - 1 > item_starts[n - 1]):
            b -= 1
        items.append(b)
    head_extra = rest[:items[0]]
    out = []
    for n, b in enumerate(items):
        e = items[n + 1] if n + 1 < len(items) else len(rest)
        out.append(rest[b:e])
    return (pre + head_extra, out, ic, [])


def item_key(lines):
    body = [re.sub(r"\s+#.*$", "", l) for l in lines if not COMMENT.match(l)]
    t = "".join(body)
    t = t.replace('"', "").replace("'", "")
    t = re.sub(r"\s+", "", t)
    return t


def merge_block(rb, tb, notes):
    """The repo's block, plus what only the template has."""
    tag = "%s %s" % rb.ident()
    for name, ls in rb.keys:
        if name in ("package-ecosystem", "directory"):
            continue
        if name == "ignore":
            if tb.key("ignore") is None:
                r = ignore_items(ls, rb.col)
                n = len(r[1]) if r else 0
                notes.append("%s: kept this repo's `ignore`%s (the template has none here)" % (
                    tag, " (%d entr%s)" % (n, "y" if n == 1 else "ies") if r else ""))
            continue
        if tb.key(name) is None or "".join(tb.key(name)) != "".join(reindent(ls, tb.col - rb.col)):
            notes.append("%s: kept this repo's `%s`" % (tag, name))
    delta = rb.col - tb.col
    new_keys = []
    for name, ls in rb.keys:
        if name != "ignore" or tb.key("ignore") is None:
            new_keys.append((name, ls))
            continue
        r = ignore_items(ls, rb.col)
        t = ignore_items(tb.key("ignore"), tb.col)
        if r is None or t is None:
            new_keys.append((name, ls))
            notes.append("%s: kept this repo's `ignore` as written (not a block list, "
                         "so the template's entries were not added)" % tag)
            continue
        rpre, ritems, ric, rtail = r
        _, titems, tic, _ = t
        have = {item_key(i) for i in ritems}
        added = []
        for it in titems:
            if item_key(it) not in have:
                shift = (ric if ric is not None else rb.col + 2) - tic
                added.append(reindent(it, shift))
                have.add(item_key(it))
        merged = list(rpre)
        for it in ritems:
            merged.extend(it)
        for it in added:
            merged.extend(it)
        merged.extend(rtail)
        new_keys.append((name, merged))
        tkeys = {item_key(i) for i in titems}
        own = sum(1 for i in ritems if item_key(i) not in tkeys)
        if own:
            notes.append("%s: kept %d `ignore` entr%s of this repo's own" % (
                tag, own, "y" if own == 1 else "ies"))
        if added:
            notes.append("%s: added %d `ignore` entr%s from the template" % (
                tag, len(added), "y" if len(added) == 1 else "ies"))
    for name, ls in tb.keys:
        if rb.key(name) is None:
            new_keys.append((name, reindent(ls, delta)))
            if name == "ignore":
                notes.append("%s: added the template's `ignore`" % tag)
    rb.keys = new_keys
    return rb


def indent_check(text, what):
    """Stdlib stand-in for a YAML parse, for where PyYAML is not installed: every
    line must sit at a column some open level is at. Catches the mis-indented key
    that made trakaqua-website's file invalid. A multi-line flow value reads as
    invalid too; that only means `exit 3`, i.e. parked for a person."""
    stack = [0]
    opens = False
    scalar = None
    for n, l in enumerate(text.split("\n"), 1):
        if not l.strip() or l.lstrip().startswith("#"):
            continue
        ind = indent(l)
        if scalar is not None:
            if ind > scalar:
                continue
            scalar = None
        if ind > stack[-1]:
            if not opens:
                raise Unmergeable("%s is not valid YAML: line %d is indented under nothing" % (what, n))
            stack.append(ind)
        else:
            while stack[-1] > ind:
                stack.pop()
            if stack[-1] != ind:
                raise Unmergeable("%s is not valid YAML: line %d is at column %d, which no level above it is at"
                                  % (what, n, ind))
        body = re.sub(r"\s+#.*$", "", l.strip())
        if body.startswith("- ") or body == "-":
            rest = body[1:].lstrip()
            if rest:
                stack.append(ind + len(body) - len(rest))
            body = rest
        opens = body == "" or body.endswith(":")
        if re.search(r":\s*[|>][+-]?\d*$", body):
            scalar = ind
            opens = False


def yaml_check(prev_text, out_text):
    indent_check(prev_text, "this repo's dependabot.yml")
    indent_check(out_text, "the merged dependabot.yml (a bug here)")
    try:
        import yaml  # noqa: PLC0415 -- optional
    except Exception:
        return None
    try:
        prev = yaml.safe_load(prev_text)
    except Exception as e:  # noqa: BLE001
        raise Unmergeable("the repo's file is not valid YAML (%s)" % str(e).splitlines()[0])
    try:
        out = yaml.safe_load(out_text)
    except Exception as e:  # noqa: BLE001
        raise Unmergeable("the merge produced invalid YAML (%s) -- a bug here" % str(e).splitlines()[0])
    if not isinstance(prev, dict) or not isinstance(prev.get("updates"), list):
        raise Unmergeable("the repo's file has no `updates:` list")

    def ident(u):
        return (str(u.get("package-ecosystem")), norm_dir(str(u.get("directory", "/"))))

    got = {ident(u): u for u in out.get("updates", []) if isinstance(u, dict)}
    for u in prev["updates"]:
        if not isinstance(u, dict):
            continue
        o = got.get(ident(u))
        if o is None:
            raise Unmergeable("block %s %s was lost by the merge -- a bug here" % ident(u))
        for k, v in u.items():
            if k == "ignore":
                for entry in v or []:
                    if entry not in (o.get("ignore") or []):
                        raise Unmergeable("ignore entry %r of %s %s was lost -- a bug here" % ((entry,) + ident(u)))
            elif o.get(k) != v:
                raise Unmergeable("`%s` of %s %s changed in the merge -- a bug here" % ((k,) + ident(u)))
    for k, v in prev.items():
        if k not in ("version", "updates") and out.get(k) != v:
            raise Unmergeable("top-level `%s` changed in the merge -- a bug here" % k)
    return True


def main(argv):
    if len(argv) != 3:
        print("usage: merge-dependabot-config.py <installed> <previous>", file=sys.stderr)
        return 2
    inst = pathlib.Path(argv[1])
    prev = pathlib.Path(argv[2])
    if not prev.is_file() or not inst.is_file():
        return 0
    raw_t = inst.read_bytes().decode("utf-8")
    raw_p = prev.read_bytes().decode("utf-8-sig", errors="strict")
    nl = "\r\n" if "\r\n" in raw_t else "\n"
    t_text = raw_t.replace("\r\n", "\n")
    p_text = raw_p.replace("\r\n", "\n")
    if t_text == p_text:
        return 0
    try:
        T = parse(t_text, "the template's dependabot.yml")
        P = parse(p_text, "this repo's dependabot.yml")
        notes = []
        t_ind = T["blocks"][0].item_indent
        P["blocks"] = [b.shifted(t_ind - b.item_indent) if b.item_indent != t_ind else b
                       for b in P["blocks"]]
        tblocks = {b.ident(): b for b in T["blocks"]}
        pblocks = {b.ident(): b for b in P["blocks"]}
        out_blocks = []
        for b in T["blocks"]:
            if b.ident() in pblocks:
                rb = merge_block(pblocks[b.ident()], b, notes)
                # Keep the template's blank-line separator between blocks.
                if out_blocks and b.lead and not b.lead[0].strip() \
                        and not (rb.lead and not rb.lead[0].strip()):
                    rb.lead = ["\n"] + rb.lead
                out_blocks.append(rb)
            else:
                out_blocks.append(b)
        for b in P["blocks"]:
            if b.ident() not in tblocks:
                if out_blocks and not (b.lead and not b.lead[0].strip()):
                    b.lead = ["\n"] + b.lead
                out_blocks.append(b)
                notes.append("%s %s: kept this repo's own update block" % b.ident())
        L = T["lines"]
        u = T["u"]
        t_tops = {name for name, _, _ in T["tops"]}
        before = [ls for name, ls, pre in P["tops"] if pre and name not in t_tops]
        after = [ls for name, ls, pre in P["tops"] if not pre and name not in t_tops]
        for name, _, _ in P["tops"]:
            if name not in t_tops:
                notes.append("kept this repo's top-level `%s`" % name)
        out = list(L[:u])
        for ls in before:
            out.extend(ls)
        out.append(L[u])
        for b in out_blocks:
            out.extend(b.render())
        tail = L[T["end"]:]
        if after:
            if out and out[-1].strip():
                out.append("\n")
            for ls in after:
                out.extend(ls)
        out.extend(tail)
        text = "".join(out).rstrip("\n") + "\n"
        yaml_check(p_text, text)
    except Unmergeable as e:
        print("%s cannot merge: %s" % (PFX, e))
        return 3
    if text != t_text:
        inst.write_bytes(text.replace("\n", nl).encode("utf-8"))
    for n in notes:
        print("%s %s" % (PFX, n))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
