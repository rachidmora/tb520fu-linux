#!/bin/bash
# Second row of boot markers inside arm64 setup_arch(). Run after apply-dbgfb.sh.
# Usage: apply-dbgfb2.sh /path/to/linux-tree
set -eu
T="${1:?usage: $0 /path/to/linux-tree}"
S="$T/arch/arm64/kernel/setup.c"
[ -f "$S" ] || { echo "no $S"; exit 1; }
grep -q dbg_mark_early "$S" && { echo "already applied"; exit 0; }
[ -f "$T/init/dbgfb.c" ] || { echo "run apply-dbgfb.sh first"; exit 1; }

cat > "$T/init/dbgfb.c" <<'EOF'
// SPDX-License-Identifier: GPL-2.0
/* TB520FU boot debug: draw a white block per boot milestone into the splash framebuffer.
 * n < 100: first row (rows 0-19). n >= 100: second row (rows 24-43), block n-100. */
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
#define ROW2	(24UL * STRIDE)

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
	unsigned long off = 0;
	void *b;

	if (n >= 100) {
		n -= 100;
		off = ROW2;
	}
	b = early_memremap_prot(FB_PHYS + off, MAPSZ, PROT_NORMAL_NC);
	if (!b)
		return;
	paint(b, n);
	early_memunmap(b, MAPSZ);
}

void dbg_mark_late(int n)
{
	unsigned long off = 0;
	void __iomem *b;

	if (n >= 100) {
		n -= 100;
		off = ROW2;
	}
	b = ioremap_wc(FB_PHYS + off, MAPSZ);
	if (!b)
		return;
	paint((volatile u32 *)b, n);
	iounmap(b);
}
EOF

python3 - "$S" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p).read()
done, missing = [], []
for call, n in [("setup_machine_fdt(__fdt_pointer)", 100), ("arm64_memblock_init()", 101),
                ("paging_init()", 102), ("smp_init_cpus()", 103), ("smp_build_mpidr_hash()", 104)]:
    pat = re.compile(r'^(\t)%s;[ \t]*$' % re.escape(call), re.M)
    if len(pat.findall(s)) == 1:
        s = pat.sub(lambda m: m.group(0) + "\n\tdbg_mark_early(%d);" % n, s, count=1)
        done.append(n)
    else:
        missing.append(call)
m = re.search(r'^#include <linux/', s, re.M)
s = s[:m.start()] + "extern void dbg_mark_early(int n);\n" + s[m.start():]
open(p, "w").write(s)
print("second row markers placed:", done, "missing:", missing)
PY
