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

def sub1(anchor, repl):
    global s
    n = s.count(anchor)
    if n != 1:
        sys.exit("anchor count %d (need 1): %s" % (n, anchor))
    s = s.replace(anchor, repl, 1)

m = re.search(r'^#include <linux/', s, re.M)
s = s[:m.start()] + "extern void dbg_mark_early(int n);\nextern void dbg_mark_late(int n);\n" + s[m.start():]

sub1("\tsetup_arch(&command_line);\n", "\tsetup_arch(&command_line);\n\tdbg_mark_early(1);\n")
sub1("\ttrap_init();\n", "\ttrap_init();\n\tdbg_mark_early(2);\n")
sub1("\tmm_init();\n", "\tmm_init();\n\tdbg_mark_late(3);\n")
sub1("\tsched_init();\n", "\tsched_init();\n\tdbg_mark_late(4);\n")
sub1("\tinit_IRQ();\n", "\tinit_IRQ();\n\tdbg_mark_late(5);\n")
sub1("\ttime_init();\n", "\ttime_init();\n\tdbg_mark_late(6);\n")
sub1("\tconsole_init();\n", "\tconsole_init();\n\tdbg_mark_late(7);\n")
sub1("\tsmp_init();\n", "\tsmp_init();\n\tdbg_mark_late(8);\n")
sub1("\t\tdo_initcall_level(level, command_line);\n", "\t\tdbg_mark_late(9 + level);\n\t\tdo_initcall_level(level, command_line);\n")
open(p, "w").write(s)
print("applied: markers 1..16 (white blocks, left to right, top-left of the framebuffer)")
PY
