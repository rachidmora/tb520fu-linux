#!/bin/bash
# Boot-progress markers: paints white blocks into the splash framebuffer at early boot milestones.
# Usage: apply-dbgfb.sh /path/to/linux-tree   (run once; safe to re-run, it refuses if already applied)
set -eu
T="${1:?usage: $0 /path/to/linux-tree}"
[ -f "$T/init/main.c" ] || { echo "no init/main.c in $T"; exit 1; }
grep -q dbg_mark_early "$T/init/main.c" && { echo "already applied"; exit 0; }

cat > "$T/init/dbgfb.c" <<'EOF'
// SPDX-License-Identifier: GPL-2.0
/* TB520FU boot debug: draw a white block per boot milestone into the splash framebuffer. */
#include <linux/init.h>
#include <linux/io.h>
#include <linux/types.h>
#include <asm/early_ioremap.h>
#include <asm/pgtable-prot.h>

#define FB_PHYS	0xd5100000UL
#define STRIDE	(2944 * 4)
#define ROWS	20
#define BLK_W	32
#define PITCH	40
#define MAPSZ	(STRIDE * ROWS)

static void __init_or_module_paint(volatile u32 *b, int n) {}

static void paint(volatile u32 *b, int n)
{
	int r, c;

	for (r = 0; r < ROWS; r++)
		for (c = 0; c < BLK_W; c++)
			b[r * (STRIDE / 4) + n * PITCH + c] = 0xffffffff;
	wmb();
}

void __init dbg_mark_early(int n)
{
	void *b = early_memremap_prot(FB_PHYS, MAPSZ, __pgprot(PROT_NORMAL_NC));

	if (!b)
		return;
	paint(b, n);
	early_memunmap(b, MAPSZ);
}

void dbg_mark_late(int n)
{
	void __iomem *b = ioremap_wc(FB_PHYS, MAPSZ);

	if (!b)
		return;
	paint((volatile u32 *)b, n);
	iounmap(b);
}
EOF
sed -i '/__init_or_module_paint/d' "$T/init/dbgfb.c"
grep -q 'dbgfb.o' "$T/init/Makefile" || echo 'obj-y += dbgfb.o' >> "$T/init/Makefile"

python3 - "$T/init/main.c" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p).read()
bad = []

def after(names, stmt):
    """Append stmt after the single line '<indent>name();' (first of names that matches once)."""
    global s
    for name in names:
        pat = re.compile(r'^([ \t]*)%s\(\);[ \t]*$' % re.escape(name), re.M)
        ms = pat.findall(s)
        if len(ms) == 1:
            s = pat.sub(lambda m: m.group(0) + "\n" + m.group(1) + stmt, s, count=1)
            return
    bad.append(names[0])

def before(call_re, stmt_fmt):
    global s
    pat = re.compile(r'^([ \t]*)(%s)[ \t]*$' % call_re, re.M)
    if len(pat.findall(s)) != 1:
        bad.append(call_re)
        return
    s = pat.sub(lambda m: m.group(1) + stmt_fmt + "\n" + m.group(0), s, count=1)

after(["setup_arch"], "dbg_mark_early(1);") if False else None
pat = re.compile(r'^([ \t]*)setup_arch\(&command_line\);[ \t]*$', re.M)
if len(pat.findall(s)) == 1:
    s = pat.sub(lambda m: m.group(0) + "\n" + m.group(1) + "dbg_mark_early(1);", s, count=1)
else:
    bad.append("setup_arch")
after(["trap_init"], "dbg_mark_early(2);")
after(["mm_core_init", "mm_init"], "dbg_mark_late(3);")
after(["sched_init"], "dbg_mark_late(4);")
after(["init_IRQ"], "dbg_mark_late(5);")
after(["time_init"], "dbg_mark_late(6);")
after(["console_init"], "dbg_mark_late(7);")
after(["smp_init"], "dbg_mark_late(8);")
before(r'do_initcall_level\(level, command_line\);', "dbg_mark_late(9 + level);")

if bad:
    sys.exit("could not place markers (anchor missing or not unique): " + ", ".join(bad))

m = re.search(r'^#include <linux/', s, re.M)
s = s[:m.start()] + "extern void dbg_mark_early(int n);\nextern void dbg_mark_late(int n);\n" + s[m.start():]
open(p, "w").write(s)
print("applied: markers 1..16 (white blocks, left to right, top-left of the framebuffer)")
PY
