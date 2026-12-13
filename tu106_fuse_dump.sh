#!/usr/bin/env bash
# =============================================================================
#  tu106_fuse_dump.sh  -  ONE file, read-only fuse dump for ANY NVIDIA TU106 GPU
#  GTX 1660, GTX 1660 Ti, GTX 1660 SUPER, GTX 1650 SUPER, CMP 30HX,
#  and engineering samples. Other GPUs are not touched.
#
#  Usage:   sudo bash tu106_fuse_dump.sh            normal run (asks before acting)
#           sudo bash tu106_fuse_dump.sh --verify   only build + show every write
#           sudo bash tu106_fuse_dump.sh --yes      no questions (for scripted use)
#
#  What it does (every step is printed):
#   1. finds your NVIDIA GPUs            4. builds a tiny kernel module
#   2. checks Secure Boot / tools        5. self-checks the compiled module
#   3. installs missing build tools      6. reads the fuses (once per GPU)
#                                        7. writes ONE file for you to send
#  The module's only GPU register writes: FUSEADDR = row number, FUSECTRL = 1
#  (READ). It never writes the burn-data register and never runs unless that
#  register is zero. Unusual cards (fuse lock differs / no driver) are only
#  touched further after you say yes.
#  License: GPL-2.0
#  Hand-adapted from the TU102 tool lx52534/tu102-fuse-map (the "send to GitHub" steps
#  were replaced with "save locally").
#  STATUS (v4.2): NOT TESTED ON A TU106 CARD. Derived from the TU116 and TU102 versions.
#  Assumed, not confirmed on hardware: BOOT0 = 0x166000a1 (chipset id 0x166), PCI ids
#  10de:1f00-1f7f, and the same fuse-controller registers as TU102/TU116 (the public Turing
#  dev_fuse.h is identical for both). The module refuses any card whose BOOT0 is not 0x166.
#  Unit counts come from the die's own PTOP registers; the TU102 FF-bit map is shown only as
#  an UNVALIDATED comparison. Please compare the first dump against its own status registers.
# =============================================================================
set -euo pipefail
VERSION=4.2
MODE="run"; YES=0
for a in "$@"; do case "$a" in --verify) MODE="--verify";; --yes) YES=1;; *) echo "unknown option $a"; exit 1;; esac; done

b()   { printf '\n\033[1m%s\033[0m\n' "$*"; }
ok()  { printf '   \033[32mOK\033[0m  %s\n' "$*"; }
warn(){ printf '   \033[33m!!\033[0m  %s\n' "$*"; }
die() { printf '\n\033[31mSTOPPED: %s\033[0m\n\n' "$*"; exit 1; }
ask() { [[ $YES -eq 1 ]] && { echo "   $1 yes (--yes)"; return 0; }
        local a; read -r -p "   $1 [y/N] " a </dev/tty || true; [[ "$a" =~ ^[Yy] ]]; }

[[ $EUID -eq 0 ]] || die "please run it with sudo:   sudo bash $0"
[[ "$(uname -m)" == "x86_64" ]] || die "only x86_64 PCs are supported."
grep -qi microsoft /proc/version 2>/dev/null && die "this is WSL (Windows). WSL cannot load kernel modules.
   This adapted single-file version has no USB-stick fallback; it only runs via sudo bash on a native Linux install."
WORK="$(mktemp -d /tmp/tu106fuse.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

# ---------------------------------------------------------------- 1. GPUs
b "1/7  Looking for NVIDIA GPUs"
command -v lspci >/dev/null 2>&1 || die "the 'lspci' command is missing. Install the package 'pciutils' and run again."
mapfile -t ALL < <(lspci -D -n -d 10de: 2>/dev/null | awk '$2 ~ /^030[0-2]/ {print $1}')
GPUS=(); OTHER=()
for g in ${ALL[@]+"${ALL[@]}"}; do
  id=$((16#$(cat "/sys/bus/pci/devices/$g/device" | sed 's/^0x//')))
  if (( (id & 0xff80) == 0x1f00 )); then   # TU106 = 10de:1f00-1f7f (pre-filter only: the module
                        # checks the chip ID in BOOT0 before it touches anything else)
    GPUS+=("$g"); ok "$(lspci -D -s "$g" | cut -c1-90)"
  else
    OTHER+=("$g"); echo "   --  $(lspci -D -s "$g" | cut -c1-80)"
    echo "         not a TU106 - this card will not be touched"
  fi
done
if [[ ${#GPUS[@]} -eq 0 ]]; then
  echo
  echo "   No TU106 GPU was found in this PC, so there is nothing to read."
  echo "   Nothing was installed or changed."
  echo "   This tool is for TU106 cards: RTX 2070, RTX 2060, RTX 2060 SUPER, CMP 40HX and other TU106 boards."
  echo "   Thank you for wanting to help anyway!"
  echo
  echo "   Cards are pre-selected by PCI id (10de:1f00-1f7f). If your card IS a TU106 but"
  echo "   was not detected, check 'lspci -nn' for its id and widen the id test in step 1."
  echo
  exit 0
fi

# ---------------------------------------------------------------- 2. Secure Boot
b "2/7  Checking Secure Boot"
SB=0
if command -v mokutil >/dev/null 2>&1 && mokutil --sb-state 2>/dev/null | grep -qi 'SecureBoot enabled'; then SB=1; fi
if [[ $SB -eq 0 ]]; then
  f="$(ls /sys/firmware/efi/efivars/SecureBoot-* 2>/dev/null | head -1 || true)"
  if [[ -n "$f" ]] && [[ "$(od -An -t u1 -j4 -N1 "$f" 2>/dev/null | tr -d ' ')" == "1" ]]; then SB=1; fi
fi
SIGN_KEY=""; SIGN_CERT=""
if [[ $SB -eq 1 ]]; then
  # Secure Boot is on. Many systems that use the NVIDIA driver already have their own enrolled
  # signing key (DKMS / Ubuntu shim-signed / Fedora akmods). If so, we can sign our module with it.
  for pair in "/var/lib/dkms/mok.key /var/lib/dkms/mok.pub" \
              "/var/lib/shim-signed/mok/MOK.priv /var/lib/shim-signed/mok/MOK.der" \
              "/etc/pki/akmods/private/private_key.priv /etc/pki/akmods/certs/public_key.der"; do
    set -- $pair
    if [[ -r $1 && -r $2 ]] && command -v mokutil >/dev/null 2>&1 \
       && mokutil --test-key "$2" 2>/dev/null | grep -qi "already enrolled"; then
      SIGN_KEY=$1; SIGN_CERT=$2; break
    fi
  done
  if [[ -n "$SIGN_KEY" ]]; then
    warn "Secure Boot is ON, but this PC already trusts its own driver-signing key:"
    echo "      $SIGN_CERT  (used e.g. for the NVIDIA driver)"
    echo "      The tool can sign its small module with that key, so you don't need to change the BIOS."
    echo "      The key stays on this PC; it is only used to sign this one module."
    ask "Sign the module with your existing key?" || { SIGN_KEY=""; SIGN_CERT=""; }
  fi
  [[ -n "$SIGN_KEY" ]] || die "Secure Boot is ON, so Linux will refuse the module.
   Turn Secure Boot OFF in your BIOS/UEFI setup for this run (you can turn it back on afterwards),
   then run this script again."
  ok "Secure Boot is on - the module will be signed with your enrolled key"
else
  if grep -qE '\[(integrity|confidentiality)\]' /sys/kernel/security/lockdown 2>/dev/null; then
    die "kernel lockdown is active, so Linux will refuse the module.
   Turn Secure Boot off in BIOS/UEFI and run again."
  fi
  ok "Secure Boot is off"
fi

# ---------------------------------------------------------------- 3. tools
b "3/7  Checking build tools"
KREL="$(uname -r)"
need=0
for t in gcc make python3 objdump; do command -v $t >/dev/null 2>&1 || need=1; done
[[ -d /lib/modules/$KREL/build ]] || need=1
if [[ $need -eq 1 ]]; then
  if   command -v apt-get >/dev/null; then CMD="apt-get update && apt-get install -y build-essential linux-headers-$KREL python3"
  elif command -v dnf     >/dev/null; then CMD="dnf install -y gcc make binutils python3 kernel-devel-$KREL"
  elif command -v pacman  >/dev/null; then CMD="pacman -S --needed --noconfirm base-devel linux-headers python"
  elif command -v zypper  >/dev/null; then CMD="zypper -n install gcc make binutils python3 kernel-default-devel"
  else die "please install: gcc, make, python3, binutils and the kernel headers for $KREL"; fi
  warn "missing tools. This will run:  $CMD"
  ask "Install them now?" || die "cancelled."
  bash -c "$CMD" || die "installing failed (no internet?)."
  [[ -d /lib/modules/$KREL/build ]] || die "kernel headers for $KREL are still missing. Try a reboot, then run again."
fi
ok "gcc, make, python3, objdump and kernel headers present"

# ---------------------------------------------------------------- 4. build
b "4/7  Building the module"
cat > "$WORK/tu106_fuse_read.c" <<'EOF_C'
// SPDX-License-Identifier: GPL-2.0
/*
 * tu106_fuse_read.ko - read-only dump of the NVIDIA TU106 (Turing) fuse array.
 * Works on TU106 boards: RTX 2070, RTX 2060, RTX 2060 SUPER, CMP 40HX and other TU106 boards,
 * engineering samples.
 *
 * WHAT IT DOES
 *   1. Finds the GPU at bdf=DDDD:BB:DD.F (must be NVIDIA).
 *   2. Maps the first 0x101000 bytes of BAR0 (fuse block, PTOP, and the one
 *      framebuffer register that reports the VRAM size).
 *   3. Reads ONLY the chip ID register (BOOT0) and stops right there unless
 *      the chip is a TU106. Then reads status registers and sweeps 0x021000-0x021FFC / 0x022400-0x0225FC
 *      (plain 32-bit reads; only non-zero, non-0xbadfxxxx values are printed).
 *   4. Reads the 256 fuse rows with the fuse controller's READ command, twice:
 *      pass 1 ascending, pass 2 descending (exposes any read lag).
 *   5. Reads the VRAM size/ECC register (0x100ce0, a plain read).
 *   6. Prints everything to the kernel log, restores FUSEADDR and unmaps.
 *      All work happens at load time; the scripts unload it right afterwards.
 *
 * THE ONLY GPU REGISTER WRITES IN THIS FILE (search iowrite32 - there are 2):
 *   set_addr(): FUSEADDR (0x021004) = row number 0..255, or its saved value
 *   cmd_read(): FUSECTRL (0x021000) = 0x00000001 (READ), a compile-time constant
 *
 * THE ONLY OTHER WRITE (search pci_write_config_word - there are 2):
 *   Only if NO driver is bound to the GPU, its PCI ID is in the TU106 range
 *   (1f00-1f7f) and you pass enable_mem=1: the
 *   "memory space enable" bit of the PCI command register is set for the
 *   duration of the read and the original value is restored afterwards.
 *
 * A fuse burn needs FUSECTRL command 2 (WRITE) *and* data in FUSEWDATA.
 * This module never writes FUSEWDATA, cannot issue any command other than 1,
 * and never issues even that unless FUSEWDATA is 0 and the controller is idle.
 * On cards whose fuse write-lock differs from production cards, it reads the
 * status registers only, unless you explicitly pass allow_unlocked=1.
 */
#include <linux/module.h>
#include <linux/pci.h>
#include <linux/io.h>
#include <linux/delay.h>

static char *bdf = "";
module_param(bdf, charp, 0444);
MODULE_PARM_DESC(bdf, "PCI address of the GPU, e.g. 0000:01:00.0");
static char *tag = "0";
module_param(tag, charp, 0444);
MODULE_PARM_DESC(tag, "run tag printed on every line");
static int allow_unlocked;
module_param(allow_unlocked, int, 0444);
MODULE_PARM_DESC(allow_unlocked, "1 = also read rows if the fuse write-lock differs from production cards");
static int enable_mem;
module_param(enable_mem, int, 0444);
MODULE_PARM_DESC(enable_mem, "1 = if no driver is bound, temporarily enable PCI memory decoding");

#define MAP_LEN          0x101000
#define MEM_RANGE        0x100ce0    /* VRAM size + ECC mode, read only */
#define BOOT0            0x000000
#define FUSECTRL         0x021000
#define FUSEADDR         0x021004
#define FUSERDATA        0x021008
#define FUSEWDATA        0x02100C
#define FUSEWDATA_PLM    0x0210F4
#define WDATA_WR_SECURE  0x02148C

/* BOOT0 bits 28:20 are the chipset id: TU102 0x162, TU104 0x164, TU106 0x166,
 * TU117 0x167, TU106 0x168. TU106 = 0x166 is NOT yet confirmed on a real TU106 card. */
#define CHIP_BOOT0_ID    0x16600000
#define CHIP_PCI_ID_OK(d) (((d) & 0xff80) == 0x1f00)

#define CMD_READ         0x00000001u /* the only value ever written to FUSECTRL */
#define CMD(v)           ((v) & 0x3)
#define STATE(v)         (((v) >> 16) & 0x1f)
#define STATE_IDLE       4
#define NROWS            256
#define POLL_MAX         100         /* x ~1 ms */

static void __iomem *bar;
static u32 rows1[NROWS], rows2[NROWS];

#define P(fmt, ...) pr_info("tu106fuse[%s]: " fmt "\n", tag, ##__VA_ARGS__)

static inline u32 rd(u32 off) { return ioread32(bar + off); }

/* ---- the two GPU register writes ---------------------------------------- */
static void set_addr(u32 row) { iowrite32(row, bar + FUSEADDR); }
static void cmd_read(void)    { iowrite32(CMD_READ, bar + FUSECTRL); }
/* -------------------------------------------------------------------------- */

static const u32 status_regs[] = {
	0x021c00, 0x021c14, 0x021c1c,                               /* HALF_FBPA, FBIO, GPC */
	0x021c38, 0x021c3c, 0x021c40, 0x021c44, 0x021c48, 0x021c4c, /* TPC per GPC */
	0x021d38,                                                   /* FBP */
	0x021d70, 0x021d74, 0x021d78, 0x021d7c, 0x021d80, 0x021d84, /* ROP_L2 per FBP */
	0x021228, 0x0213f0,
	0x021050,                                                   /* IFF_RECORD: IFF start/last row */
	0x0210f4, 0x0210f8, 0x0210fc, 0x02148c,                     /* write locks */
	0x02241c,                                                   /* PTOP FS4 */
	0x022430, 0x022434, 0x022438, 0x02243c,                     /* PTOP: GPCs, TPC/GPC, FBPs, FBPAs */
	0x022450, 0x022454, 0x022458, 0x02245c,                     /* PTOP: LTC/FBP, LTCs, FBPA/FBP, slices/LTC */
	0x022470,                                                   /* PTOP floorsweep status */
};

static int wait_idle(void)
{
	int i;

	for (i = 0; i < POLL_MAX; i++) {
		if (STATE(rd(FUSECTRL)) == STATE_IDLE)
			return i;
		usleep_range(1000, 1200);
	}
	return -ETIMEDOUT;
}

/* One row: check idle, set address, verify it, READ, wait idle, fetch data. */
static int read_row(u32 row, u32 *out)
{
	if (STATE(rd(FUSECTRL)) != STATE_IDLE)
		return -EBUSY;
	if (rd(FUSEWDATA) != 0)
		return -EPERM;
	set_addr(row);
	if (rd(FUSEADDR) != row)
		return -ERANGE;
	cmd_read();
	udelay(5);
	if (wait_idle() < 0)
		return -ETIMEDOUT;
	*out = rd(FUSERDATA);
	if (rd(FUSEWDATA) != 0)
		return -EPERM;
	return 0;
}

static void dump_regs(void)
{
	u32 off, v;
	unsigned int i, n = 0;

	for (i = 0; i < ARRAY_SIZE(status_regs); i++)
		P("status %06x %08x", status_regs[i], rd(status_regs[i]));
	for (off = 0x021000; off < 0x022600; off += 4) {
		if (off == 0x022000)
			off = 0x022400;
		v = rd(off);
		if (v == 0 || (v >> 16) == 0xbadf)
			continue;
		P("reg %06x %08x", off, v);
		n++;
	}
	P("regs printed=%u", n);
}

static int do_dump(void)
{
	u32 boot0, ctrl, addr0, rdata0, wdata, wplm, wsec;
	int row, err = 0, ndiff = 0;
	bool prod_lock;

	/* First and only read until we know this is a TU106: the chip ID. */
	boot0  = rd(BOOT0);
	if (boot0 == 0xffffffff) {
		P("info boot0=%08x", boot0);
		P("abort gpu-not-responding (powered down or not accessible; nothing else read)");
		return -EIO;
	}
	if ((boot0 & 0x1ff00000) != CHIP_BOOT0_ID) {
		P("info boot0=%08x", boot0);
		P("abort not-TU106 (only the chip ID was read)");
		return -ENODEV;
	}
	ctrl   = rd(FUSECTRL);
	addr0  = rd(FUSEADDR);
	rdata0 = rd(FUSERDATA);
	wdata  = rd(FUSEWDATA);
	wplm   = rd(FUSEWDATA_PLM);
	wsec   = rd(WDATA_WR_SECURE);
	P("info boot0=%08x ctrl=%08x addr=%08x rdata=%08x wdata=%08x wplm=%08x wsec=%08x",
	  boot0, ctrl, addr0, rdata0, wdata, wplm, wsec);

	dump_regs();                           /* reads only */

	/* Pre-flight for the row reads: anything unexpected -> no write at all. */
	if (STATE(ctrl) != STATE_IDLE || CMD(ctrl) != 0) { P("abort ctrl-not-idle"); return -EBUSY; }
	if (wdata != 0) { P("abort fusewdata-not-zero"); return -EPERM; }
	prod_lock = (wplm == 0xffffff8f && wsec == 1);
	P("lock %s", prod_lock ? "production" : "DIFFERENT");
	if (!prod_lock && !allow_unlocked) {
		P("mem range=%08x", rd(MEM_RANGE));
		P("abort lock-differs (status registers recorded, no writes made)");
		return -EPERM;
	}

	for (row = 0; row < NROWS && !err; row++)
		err = read_row(row, &rows1[row]);
	for (row = NROWS - 1; row >= 0 && !err; row--)
		err = read_row(row, &rows2[row]);

	set_addr(addr0);                       /* restore */
	wait_idle();

	if (err) {
		P("abort row-read-error err=%d (FUSEADDR restored)", err);
		return err;
	}
	for (row = 0; row < NROWS; row++) {
		P("row %3d %08x %08x", row, rows1[row], rows2[row]);
		if (rows1[row] != rows2[row])
			ndiff++;
	}
	P("end ctrl=%08x addr=%08x wdata=%08x rows=%d pass_diff=%d",
	  rd(FUSECTRL), rd(FUSEADDR), rd(FUSEWDATA), NROWS, ndiff);
	P("mem range=%08x", rd(MEM_RANGE));
	return 0;
}

static int __init tu106fuse_init(void)
{
	unsigned int dom, bus, dev, fn;
	struct pci_dev *pdev;
	u16 cmd;
	bool mem_enabled_by_us = false;
	int ret = -ENODEV;

	if (sscanf(bdf, "%x:%x:%x.%x", &dom, &bus, &dev, &fn) != 4) {
		P("abort bad-bdf (use bdf=DDDD:BB:DD.F)");
		return -EINVAL;
	}
	pdev = pci_get_domain_bus_and_slot(dom, bus, PCI_DEVFN(dev, fn));
	if (!pdev) {
		P("abort no-device");
		return -ENODEV;
	}
	P("start bdf=%s device=%04x:%04x subsys=%04x:%04x driver=%s", bdf,
	  pdev->vendor, pdev->device, pdev->subsystem_vendor, pdev->subsystem_device,
	  pdev->dev.driver ? pdev->dev.driver->name : "none");
	if (pdev->vendor != PCI_VENDOR_ID_NVIDIA) {
		P("abort not-nvidia");
		goto out_put;
	}
	if (pci_resource_len(pdev, 0) < MAP_LEN) {
		P("abort bar0-too-small");
		goto out_put;
	}
	pci_read_config_word(pdev, PCI_COMMAND, &cmd);
	if (!(cmd & PCI_COMMAND_MEMORY)) {
		if (pdev->dev.driver || !enable_mem) {
			P("abort bar0-not-enabled");
			goto out_put;
		}
		/* Never touch a card that is not a TU106 by its PCI ID. */
		if (!CHIP_PCI_ID_OK(pdev->device)) {
			P("abort not-TU106 (by PCI ID; registers switched off, nothing touched)");
			goto out_put;
		}
		pci_write_config_word(pdev, PCI_COMMAND, cmd | PCI_COMMAND_MEMORY);
		mem_enabled_by_us = true;
		P("note memory-decoding-enabled-temporarily");
	}

	bar = pci_iomap(pdev, 0, MAP_LEN);
	if (!bar) {
		P("abort iomap-failed");
	} else {
		ret = do_dump();
		pci_iounmap(pdev, bar);
	}
	if (mem_enabled_by_us) {
		pci_write_config_word(pdev, PCI_COMMAND, cmd);  /* restore original */
		P("note memory-decoding-restored");
	}
out_put:
	pci_dev_put(pdev);
	P("done ret=%d", ret);
	/* Always 0: the result is in the log. (An error return would make some
	 * insmod implementations retry, i.e. run the whole read twice.) */
	return 0;
}

static void __exit tu106fuse_exit(void) { }

module_init(tu106fuse_init);
module_exit(tu106fuse_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("Read-only TU106 fuse array dump (FUSECTRL READ command only)");
EOF_C
cat > "$WORK/analyze.py" <<'EOF_PY'
#!/usr/bin/env python3
"""
analyze.py - turn the kernel-log output of tu106_fuse_read.ko into
  1) a FULL report (keep it private), and
  2) a SHARE report with per-die unique data removed, safe to post publicly.
Each SHARE report ends with one 'SUMMARY-JSON:' line (kept for format compatibility
with the original TU102 tool).

Usage: python3 analyze.py <dmesg_log.txt> [--full] [--info FILE] [--pciids FILE]
  --full     do not redact anything in the SHARE report (only if you want to)
  --info     optional key=value file with card details collected by the script
  --pciids   optional pci.ids database, used to name the card
Pure Python 3, no dependencies, no network access.
"""
import hashlib
import json
import re
import sys

VERSION = 4
LINE = re.compile(r"tu106fuse\[[^\]]*\]: (\w+) ?(.*)$")

# Rows that differ per die and look like a die ID or key material.
# Carried over from the TU102 tool as a conservative default (better to hide too much
# than too little). Treat the SHARE file as "probably safe", not certain.
REDACT_ROWS = set(range(8, 16)) | set(range(42, 96))
# Sweep registers that mirror those rows or look like per-die random data.
REDACT_REGS = ({0x021264, 0x021344, 0x021348, 0x0216bc}
               | set(range(0x0213cc, 0x0213ec, 4))
               | set(range(0x0216e0, 0x0216ec, 4))
               | set(range(0x021b00, 0x021b80, 4)))

# FF rows start at row 96 and end just before the IFF area. NV_FUSE_IFF_RECORD
# (0x021050) says where the IFF area starts (bits 7:0) and ends (bits 23:16):
# TU102 = rows 177-255, TU106 = rows 185-255. If the register is missing we fall back
# to DEFAULT_FF_LAST.
FF_FIRST_ROW = 96
DEFAULT_FF_LAST = 176

# (GPCs, TPCs per GPC, FBPs, LTCs per FBP). The real numbers are read from the die's own
# PTOP registers (0x022430, 0x022434, 0x022438, 0x022450). These defaults are only used if
# those registers are missing from the log, and the report says so.
DEFAULT_GEOMETRY = (3, 6, 4, 2)

# Working map (FF chain 1 as one bit string, block N = bits 16N..16N+15).
# TU102 positions, kept as an UNVALIDATED comparison for TU106 (it did not hold on TU116).
HAVE_TU102_MAP = True
TPC_BASE, L2_BASE, FBPL2_BASE = 134, 220, 236
FIELDS = (set(range(TPC_BASE, TPC_BASE + 36)) | set(range(L2_BASE, L2_BASE + 12))
          | set(range(FBPL2_BASE, FBPL2_BASE + 12)))

PTOP_FS_BITS = ("TPC", "GPC", "FBP", "ROP", "FBIO", "PES")    # NV_PTOP_FLOORSWEEP_STATUS 0x022470


def parse(path):
    d = {"info": {}, "status": {}, "reg": {}, "rows1": {}, "rows2": {}, "start": {},
         "end": "", "abort": [], "notes": [], "lock": None, "regs_printed": None, "done": None,
         "memrange": None}
    for line in open(path, errors="replace"):
        m = LINE.search(line)
        if not m:
            continue
        kind, rest = m.group(1), m.group(2).split()
        if kind == "info":
            d["info"] = {k: int(v, 16) for k, v in (kv.split("=") for kv in rest)}
        elif kind == "start":
            d["start"] = dict(kv.split("=", 1) for kv in rest if "=" in kv)
        elif kind == "status":
            d["status"][int(rest[0], 16)] = int(rest[1], 16)
        elif kind == "reg":
            d["reg"][int(rest[0], 16)] = int(rest[1], 16)
        elif kind == "regs":
            d["regs_printed"] = int(rest[0].split("=")[1])
        elif kind == "row":
            r = int(rest[0])
            d["rows1"][r], d["rows2"][r] = int(rest[1], 16), int(rest[2], 16)
        elif kind == "mem":
            d["memrange"] = int(rest[0].split("=")[1], 16)
        elif kind == "lock":
            d["lock"] = rest[0]
        elif kind == "note":
            d["notes"].append(rest[0])
        elif kind == "end":
            d["end"] = " ".join(rest)
        elif kind == "abort":
            d["abort"].append(" ".join(rest))
        elif kind == "done":
            d["done"] = int(rest[0].split("=")[1])
    return d


def pci_names(path, dev, subsys):
    """Look up 'vvvv:dddd' and subsystem 'ssss:ssss' in a pci.ids file."""
    if not path or not dev:
        return None, None, None
    v, d = dev.lower().split(":")
    sv, sd = (subsys or "0:0").lower().split(":")
    sv, sd = sv.zfill(4), sd.zfill(4)
    dev_name = sub_name = vendor_name = None
    cur_v = cur_d = None
    try:
        for line in open(path, errors="replace"):
            if not line.strip() or line.startswith("#"):
                continue
            if not line.startswith("\t"):
                cur_v, cur_d = line[:4].lower(), None
                if cur_v == sv:
                    vendor_name = line[4:].strip()
            elif not line.startswith("\t\t"):
                cur_d = line[1:5].lower()
                if cur_v == v and cur_d == d:
                    dev_name = line[5:].strip()
            elif cur_v == v and cur_d == d and line[2:11].lower() == f"{sv} {sd}":
                sub_name = line[11:].strip()
    except OSError:
        pass
    return dev_name, vendor_name, sub_name


def vram(memrange):
    """NV_PFB_PRI_MMU_LOCAL_MEMORY_RANGE: size = mag << scale MiB, ECC bit 30 (15/16 usable)."""
    if not memrange or memrange >> 16 == 0xbadf or memrange == 0xffffffff:
        return None, None
    scale, mag, ecc = memrange & 0xf, (memrange >> 4) & 0x3f, (memrange >> 30) & 1
    mib = mag << scale
    return (mib if mib else None), bool(ecc)


def ff_bounds(d):
    """(first FF row, last FF row, IFF start, IFF last, found_in_log)."""
    v = d["status"].get(0x021050, d["reg"].get(0x021050))
    if v:
        start, last = v & 0xff, (v >> 16) & 0xff
        if FF_FIRST_ROW < start <= last <= 255:
            return FF_FIRST_ROW, start - 1, start, last, True
    return FF_FIRST_ROW, DEFAULT_FF_LAST, None, None, False


def ff_records(rows, first, last):
    recs, chains = [], {}
    for r in range(first, last + 1):
        v = rows.get(r, 0)
        if v == 0 or (v >> 5) & 1:
            continue
        c, b, val = v & 0x1F, (v >> 6) & 0x3FF, v >> 16
        recs.append((r, v, c, b, val))
        chains.setdefault(c, {})[b] = val          # later record wins
    return recs, chains


def chain_bits(blockmap):
    return {16 * b + i for b, val in blockmap.items() for i in range(16) if (val >> i) & 1}


def geometry(d):
    """Unit counts from the die's own PTOP SCAL registers -> ((gpcs, tpc/gpc, fbps, ltc/fbp), from_registers)."""
    s = dict(d["reg"])
    s.update(d["status"])
    got = [s.get(a, 0) & 0x1f for a in (0x022430, 0x022434, 0x022438, 0x022450)]
    if all(got):
        return tuple(got), True
    return DEFAULT_GEOMETRY, False


def bits(v, lo, hi):
    return [i for i in range(lo, hi) if v >> i & 1]


def floorsweep(st, geo):
    ngpc, ntpc, nfbp, nltc = geo
    gpc_dis = st.get(0x021c1c, 0) & 0xff
    fbp_dis = st.get(0x021d38, 0) & 0xff
    fbio_dis = st.get(0x021c14, 0) & 0xff
    tpc = [st.get(0x021c38 + 4 * g, 0) & 0x3f for g in range(6)]
    rop = [st.get(0x021d70 + 4 * f, 0) & 0x3 for f in range(6)]
    tmask, lmask = (1 << ntpc) - 1, (1 << nltc) - 1
    tpcs = sum(ntpc - bin(tpc[g] & tmask).count("1") for g in range(ngpc) if not gpc_dis >> g & 1)
    ltcs = sum(nltc - bin(rop[f] & lmask).count("1") for f in range(nfbp) if not fbp_dis >> f & 1)
    ptop = st.get(0x022470, 0)
    return {
        # real disables: only units this die actually has
        "gpc_disabled": bits(gpc_dis, 0, ngpc),
        "fbp_disabled": bits(fbp_dis, 0, nfbp),
        "fbio_disabled": bits(fbio_dis, 0, nfbp),
        "tpc_disabled": [f"GPC{g}.TPC{t}" for g in range(ngpc) for t in range(ntpc) if tpc[g] >> t & 1],
        "l2_disabled": [f"FBP{f}.LTC{l}" for f in range(nfbp) for l in range(nltc) if rop[f] >> l & 1],
        # mask bits set for slots this die does not have (not real disables)
        "gpc_absent_slots": bits(gpc_dis, ngpc, 8),
        "fbp_absent_slots": bits(fbp_dis, nfbp, 8),
        "tpc_absent_slots": [f"GPC{g}.TPC{t}" for g in range(ngpc) for t in range(ntpc, 6) if tpc[g] >> t & 1],
        "sm": 2 * tpcs, "l2_slices": ltcs, "l2_total": nfbp * nltc, "bus_bits_estimate": 32 * ltcs,
        "reg_021c00": st.get(0x021c00, 0), "tpc": tpc, "rop": rop,
        "ptop_floorsweep": [PTOP_FS_BITS[i] for i in range(6) if ptop >> i & 1],
        "ptop_floorsweep_known": 0x022470 in st,
    }


def map_check(fs, chains, geo):
    ngpc, ntpc, nfbp, nltc = geo
    actual = chain_bits(chains.get(1, {}))
    if not HAVE_TU102_MAP:
        return {"pred": [], "actual": [], "outside": sorted(actual),
                "result": "not applicable - the TU102 bit-position map does not hold for TU106 (all chain 1 bits listed as unmapped)"}
    pred = set()
    for g in range(ngpc):
        pred |= {TPC_BASE + 6 * g + t for t in range(ntpc) if fs["tpc"][g] >> t & 1}
    for f in range(nfbp):
        pred |= {L2_BASE + 2 * f + l for l in range(nltc) if fs["rop"][f] >> l & 1}
    pred |= {FBPL2_BASE + i for i in range(12) if fs["reg_021c00"] >> i & 1}
    inside, outside = actual & FIELDS, sorted(actual - FIELDS)
    if pred == inside:
        result = "MATCH with the TU102 positions (UNVALIDATED for TU106 - may be coincidence)"
    else:
        result = "MISMATCH with the TU102 positions (UNVALIDATED for TU106 - the layout may differ)"
    return {"pred": sorted(pred), "actual": sorted(inside), "outside": outside, "result": result}


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    args = sys.argv[1:]
    path, full = args[0], "--full" in args
    info_file = args[args.index("--info") + 1] if "--info" in args else None
    pciids = args[args.index("--pciids") + 1] if "--pciids" in args else None
    d = parse(path)
    card = {}
    if info_file:
        for line in open(info_file, errors="replace"):
            if "=" in line:
                k, v = line.rstrip("\n").split("=", 1)
                if v.strip():
                    card[k.strip()] = v.strip()
    dn, vn, sn = pci_names(pciids, d["start"].get("device"), d["start"].get("subsys"))
    if dn:
        card.setdefault("model_pci_ids", dn)
    if vn:
        card.setdefault("board_vendor", vn)
    if sn:
        card.setdefault("board_name_pci_ids", sn)
    mib, ecc = vram(d["memrange"])
    if mib:
        card["vram_from_gpu_register"] = f"{mib} MiB" + (" (ECC on)" if ecc else "")
    info, st = d["info"], d["status"]
    have_rows = len(d["rows1"]) == 256 and d["done"] == 0
    lock_only = any(a.startswith("lock-differs") for a in d["abort"]) and st
    if not have_rows and not lock_only:
        print("The dump did not complete:", d["abort"] or "missing rows / done line")
        return 1

    geo, geo_ok = geometry(d)
    fs = floorsweep(st, geo)
    ff_first, ff_last, iff_start, iff_last, bounds_ok = ff_bounds(d)
    rows = d["rows1"] if have_rows else {}
    pass_diff = [r for r in range(256) if have_rows and d["rows1"][r] != d["rows2"][r]]
    # FUSERDATA before the run holds the last row the controller read: row 255 after boot,
    # or row 0 if this tool already ran since boot (its last read is row 0).
    if not have_rows:
        consistency, cons_text = False, "n/a"
    elif info.get("rdata") == rows[info.get("addr", 0xff) & 0xff]:
        consistency, cons_text = True, "yes (matches the row it was left at, as after boot)"
    elif info.get("rdata") == rows[0]:
        consistency, cons_text = True, "yes (matches row 0, left by an earlier run of this tool)"
    else:
        consistency, cons_text = False, "NO - please report"
    regs_ok = d["regs_printed"] is not None and d["regs_printed"] == len(d["reg"])
    recs, chains = ff_records(rows, ff_first, ff_last) if have_rows else ([], {})
    mc = map_check(fs, chains, geo) if have_rows else None
    fp = (hashlib.sha256(b"".join(rows[r].to_bytes(4, "little") for r in range(256))).hexdigest()[:16]
          if have_rows else "n/a")
    lock = "production" if (info.get("wplm") == 0xffffff8f and info.get("wsec") == 1) else "DIFFERENT"

    summary = {
        "v": VERSION, "fingerprint": fp, "card": card, "device": d["start"].get("device"),
        "subsys": d["start"].get("subsys"), "driver": d["start"].get("driver"),
        "boot0": f"{info.get('boot0', 0):08x}", "lock": lock,
        "wplm": f"{info.get('wplm', 0):08x}", "wsec": info.get("wsec"),
        "rows_read": have_rows, "pass_diff": len(pass_diff), "consistent": bool(consistency),
        "geometry": list(geo), "geometry_from_registers": geo_ok,
        "ff_rows": [ff_first, ff_last], "iff_rows": [iff_start, iff_last], "ff_bounds_from_register": bounds_ok,
        "gpc_disabled": fs["gpc_disabled"], "fbp_disabled": fs["fbp_disabled"],
        "fbio_disabled": fs["fbio_disabled"], "tpc_disabled": fs["tpc_disabled"],
        "l2_disabled": fs["l2_disabled"], "gpc_absent_slots": fs["gpc_absent_slots"],
        "fbp_absent_slots": fs["fbp_absent_slots"], "tpc_absent_slots": fs["tpc_absent_slots"],
        "sm": fs["sm"], "l2_slices": fs["l2_slices"], "l2_total": fs["l2_total"],
        "bus_bits_estimate": fs["bus_bits_estimate"], "reg_021c00": f"{fs['reg_021c00']:#05x}",
        "ptop_floorsweep": fs["ptop_floorsweep"],
        "chain1_bits": (mc["actual"] + mc["outside"]) if mc else None,
        "map": mc["result"] if mc else "not run (rows not read)",
    }

    def report(redact):
        out = []
        o = out.append
        o("# TU106 fuse dump report" + (" (SHARE version, per-die data redacted)" if redact else " (FULL, keep private)"))
        o(f"tool v{VERSION}   die fingerprint (truncated sha256 of all rows): {fp}")
        o("device: " + " ".join(f"{k}={v}" for k, v in d["start"].items()))
        for k, v in card.items():
            o(f"card.{k}: {v}")
        o(f"boot0={info.get('boot0', 0):08x}   burn lock: FUSEWDATA_PLM={info.get('wplm', 0):08x} "
          f"WDATA_WR_SECURE={info.get('wsec', 0):08x}  -> {lock}")
        if lock == "DIFFERENT":
            o("   *** The fuse write-lock differs from production cards. This is rare and very valuable data. ***")
        if d["notes"]:
            o("notes: " + ", ".join(d["notes"]))
        if have_rows:
            o(f"end: {d['end']}")
            o(f"checks: two passes (ascending/descending) differ in {len(pass_diff)} rows; "
              f"FUSERDATA before run matches a row: {cons_text}; register list complete: {regs_ok}")
        else:
            o("rows: NOT read (lock differs and the user did not allow row reads). Status registers only.")
        o("")
        o("## Floorsweep state (status registers; unit counts from the die's own PTOP registers)")
        o(f"geometry      : {geo[0]} GPCs x {geo[1]} TPCs, {geo[2]} FBPs x {geo[3]} LTCs"
          + ("" if geo_ok else "   *** ASSUMED: PTOP registers missing from the log, labels may be wrong ***"))
        o(f"disabled GPCs : {fs['gpc_disabled'] or 'none'}   disabled FBPs: {fs['fbp_disabled'] or 'none'}"
          f"   disabled FBIO: {fs['fbio_disabled'] or 'none'}")
        absent = []
        if fs["gpc_absent_slots"]:
            absent.append(f"GPC slots {fs['gpc_absent_slots']}")
        if fs["fbp_absent_slots"]:
            absent.append(f"FBP slots {fs['fbp_absent_slots']}")
        if fs["tpc_absent_slots"]:
            absent.append("TPC slots " + ", ".join(fs["tpc_absent_slots"]))
        if absent:
            o("mask bits set for units this die does not have (not real disables): " + "; ".join(absent))
        o(f"disabled TPCs : {', '.join(fs['tpc_disabled']) or 'none'}  -> {fs['sm']} SM")
        o(f"disabled L2   : {', '.join(fs['l2_disabled']) or 'none'}  -> {fs['l2_slices']} of {fs['l2_total']} L2 slices"
          f" (bus estimate {fs['bus_bits_estimate']}-bit)")
        o(f"0x021c00      : {fs['reg_021c00']:#06x}")
        if fs["ptop_floorsweep_known"]:
            o("PTOP floorsweep status (0x022470): " + (", ".join(fs["ptop_floorsweep"]) or "none"))
        if have_rows:
            o("")
            o("## Fuse layout")
            o(f"FF rows {ff_first}-{ff_last}" + ("" if bounds_ok else " (assumed: NV_FUSE_IFF_RECORD 0x021050 not in the log)")
              + (f", IFF rows {iff_start}-{iff_last}" if bounds_ok else ""))
        if mc:
            o("")
            o("## Map check (FF chain 1)")
            o(f"predicted bits : {mc['pred']}")
            o(f"actual bits    : {mc['actual']}")
            o(f"chain 1 bits outside the TU102 position map: {mc['outside']}")
            o(f"RESULT: {mc['result']}")
        o("")
        o("## Status registers")
        for k in sorted(st):
            o(f"  {k:06x} {st[k]:08x}")
        if have_rows:
            o("")
            o(f"## FF records (rows {ff_first}-{ff_last}, bit5 = 0): row raw chain block value")
            for r, v, c, b, val in recs:
                o(f"  {r:3d} {v:08x} chain={c:2d} block={b:4d} value={val:04x}")
            o("")
            o("## Fuse rows (row value)" + ("  [rows 8-15 and 42-95 redacted]" if redact else ""))
            for r in range(256):
                o(f"  {r:3d} " + ("REDACTED" if redact and r in REDACT_ROWS else f"{rows[r]:08x}"))
        o("")
        o("## Register sweep 0x021000-0x021FFC, 0x022400-0x0225FC (non-zero, non-0xbadfxxxx)"
          + ("  [per-die registers redacted]" if redact else ""))
        # A register is hidden if it mirrors a redacted row. Only large values count: a small
        # value (a mask such as 0x31) can equal a redacted row by pure coincidence.
        hidden = {rows[r] for r in REDACT_ROWS if have_rows and 0xffff < rows[r] != 0xffffffff}
        for k in sorted(d["reg"]):
            v = d["reg"][k]
            if redact and (k in REDACT_REGS or v in hidden):
                o(f"  {k:06x} REDACTED")
            else:
                o(f"  {k:06x} {v:08x}")
        o("")
        o("SUMMARY-JSON: " + json.dumps(summary, separators=(",", ":")))
        return "\n".join(out) + "\n"

    base = path.rsplit("/", 1)[-1].replace("dmesg_", "").rsplit(".", 1)[0]
    outdir = path.rsplit("/", 1)[0] if "/" in path else "."
    open(f"{outdir}/report_FULL_{base}.txt", "w").write(report(False))
    open(f"{outdir}/SHARE_{base}.txt", "w").write(report(not full))

    print(f"Fuse rows read: {'yes, passes differ in %d rows (should be 0)' % len(pass_diff) if have_rows else 'NO (lock differs)'}")
    if card:
        print("Card: " + ", ".join(f"{v}" for k, v in card.items() if k in ("name", "model_pci_ids", "board_vendor", "vram_from_gpu_register", "memory_total")))
    print(f"Geometry: {geo[0]} GPCs x {geo[1]} TPCs, {geo[2]} FBPs x {geo[3]} LTCs" + ("" if geo_ok else " (ASSUMED)"))
    print(f"Disabled units: TPC {', '.join(fs['tpc_disabled']) or 'none'} ({fs['sm']} SM); "
          f"L2 {', '.join(fs['l2_disabled']) or 'none'} ({fs['l2_slices']}/{fs['l2_total']})")
    print(f"Fuse lock: {lock}" + ("   <- rare, very interesting!" if lock == "DIFFERENT" else ""))
    print(f"Map check: {summary['map']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
EOF_PY
cat > "$WORK/Makefile" <<'EOF_MK'
obj-m += tu106_fuse_read.o
all:
	$(MAKE) -C /lib/modules/$(shell uname -r)/build M=$(CURDIR) modules
EOF_MK
LLVM_FLAG=""; grep -qi clang /proc/version && LLVM_FLAG="LLVM=1"   # kernels built with clang need clang
( cd "$WORK" && make -s $LLVM_FLAG >build.log 2>&1 ) || { tail -20 "$WORK/build.log"; die "the module did not build (see above)."; }
ok "built. Source sha256: $(sha256sum "$WORK/tu106_fuse_read.c" | cut -c1-16)…  analyzer: $(sha256sum "$WORK/analyze.py" | cut -c1-16)…"

# ---------------------------------------------------------------- 5. self-check
b "5/7  Self-check: every register write the compiled module can make"
objdump -dr "$WORK/tu106_fuse_read.ko" > "$WORK/dis.txt"
mapfile -t CALLS < <(grep -n "iowrite32\|pci_write_config_word" "$WORK/dis.txt" | cut -d: -f1)
good=1; nio=0; ncfg=0; naddr=0; nctrl=0
for l in ${CALLS[@]+"${CALLS[@]}"}; do
  lo=$((l-6)); (( lo >= 1 )) || lo=1
  ctx="$(sed -n "${lo},${l}p" "$WORK/dis.txt")"
  last="$(sed -n "${l}p" "$WORK/dis.txt")"
  if grep -q "pci_write_config_word" <<<"$last"; then
    ncfg=$((ncfg+1))
    if grep -q 'mov    \$0x4,%esi' <<<"$ctx"; then ok "PCI command register (only used if no driver is bound and you agree)"
    else warn "unrecognised config write:"; echo "$ctx"; good=0; fi
  else
    nio=$((nio+1))
    if   grep -q "0x21004" <<<"$ctx"; then naddr=$((naddr+1)); ok "write to 0x021004 FUSEADDR (row number / restore)"
    elif grep -q "0x21000" <<<"$ctx" && grep -q 'mov    \$0x1,%edi' <<<"$ctx"; then nctrl=$((nctrl+1)); ok "write of constant 1 to 0x021000 FUSECTRL (READ command)"
    else warn "unrecognised write site:"; echo "$ctx"; good=0; fi
  fi
done
# The source has 2 register writes (set_addr, cmd_read). The compiler may copy them into
# several places: 3 sites with most kernels, 4 seen with gcc on AlmaLinux 9 (kernel 5.14).
# Extra copies are fine because every site was recognised above. Fewer sites than this
# would mean a write the check cannot see, so that still fails.
if [[ $naddr -ge 2 && $nctrl -ge 1 && $nio -le 8 && $ncfg -eq 2 ]]; then
  ok "write sites: $naddr x FUSEADDR, $nctrl x FUSECTRL, $ncfg x PCI command (copies made by the compiler are normal)"
else
  warn "unexpected number of write sites: FUSEADDR $naddr (want 2 or more), FUSECTRL $nctrl (want 1 or more), total $nio (want 8 or fewer), PCI config $ncfg (want 2)"; good=0
fi
grep -qE "writel|outl|outb|iowrite(8|16)|pci_write_config_(byte|dword)" "$WORK/dis.txt" && { warn "other write calls found"; good=0; }
if [[ $good -eq 1 ]]; then ok "self-check passed: no other writes exist in the module"
else
  warn "the self-check could not confirm the writes (maybe an unusual compiler). Please report this."
  [[ "$MODE" == "--verify" ]] || ask "Continue anyway?" || die "cancelled, nothing was loaded."
fi
[[ "$MODE" == "--verify" ]] && { b "Verify only: nothing was loaded."; exit 0; }
if [[ -n "$SIGN_KEY" ]]; then
  "/lib/modules/$KREL/build/scripts/sign-file" sha256 "$SIGN_KEY" "$SIGN_CERT" "$WORK/tu106_fuse_read.ko" \
    || die "signing the module with your key failed."
  ok "module signed with $SIGN_CERT"
fi

# ---------------------------------------------------------------- 6. run
b "6/7  Reading the fuses"
echo "   For each TU106 GPU the module: reads status registers, reads the 256 fuse rows"
echo "   twice, restores the address register, and is unloaded again (about 1 second)."
[[ ${#OTHER[@]} -eq 0 ]] || echo "   Other NVIDIA GPUs (not TU106) are not touched at all."
echo "   Unusual cards (different fuse lock, or no driver loaded) are only touched further"
echo "   after you say yes."
echo
echo "   What will be saved in the file you send:"
echo "     - card model, board maker, memory size, VBIOS, PCIe link, driver/kernel version"
echo "     - which parts of the chip were switched off at the factory, and the fuse data"
echo "   Removed: the fuse rows unique to your chip (like a serial number)."
echo "   Not included: serial number, computer name, user name, IP address, your files."
echo
ask "Start?" || die "cancelled, nothing was loaded."
OUTDIR="${SUDO_USER:+$(getent passwd "$SUDO_USER" | cut -d: -f6)}"; OUTDIR="${OUTDIR:-$PWD}/tu106_fuse_results"
mkdir -p "$OUTDIR/private"
DONE=()
for g in "${GPUS[@]}"; do
  name="$(echo "$g" | tr ':' '_')"
  if command -v nvidia-smi >/dev/null 2>&1; then
    users="$(nvidia-smi --query-compute-apps=gpu_bus_id,pid,process_name --format=csv,noheader 2>/dev/null \
             | grep -i "${g#*:}" | awk -F', ' '{print $3" (pid "$2")"}' | sed 's#.*/##' | sort -u || true)"
    if [[ -n "$users" ]]; then
      warn "$g: these programs are using this GPU:"
      echo "$users" | sed 's/^/        /'
      echo "      Desktop apps and browsers are fine. The read takes about a second and does not"
      echo "      disturb them. Heavy AI / mining / rendering jobs are better closed first."
      ask "Read this GPU anyway?" || { warn "$g: skipped"; continue; }
    fi
  fi
  log="$OUTDIR/private/dmesg_${name}.txt"
  run_mod() {   # $@ = extra module parameters
    local tag; tag="$(date +%s)$RANDOM"
    insmod "$WORK/tu106_fuse_read.ko" bdf="$g" tag="$tag" "$@" 2>"$WORK/insmod.err" || true
    rmmod tu106_fuse_read 2>/dev/null || true      # all work happens at load time
    dmesg | grep "tu106fuse\[$tag\]" > "$log" || true
  }
  run_mod
  if grep -q "abort lock-differs" "$log"; then
    warn "$g: this card's fuse write-lock is DIFFERENT from normal production cards."
    echo "      That is rare and very valuable. Status registers were saved (reads only)."
    echo "      Reading the fuse rows is still only the READ command, exactly as on other cards."
    if [[ $YES -eq 0 ]] && ask "Also read the fuse rows on this card?"; then cp "$log" "$log.lockonly"; run_mod allow_unlocked=1
    elif [[ $YES -eq 1 && "${ALLOW_UNLOCKED:-0}" == 1 ]]; then cp "$log" "$log.lockonly"; run_mod allow_unlocked=1; fi
  fi
  if grep -q "abort bar0-not-enabled" "$log" && grep -q "driver=none" "$log"; then
    warn "$g: no driver is using this GPU, so its registers are switched off."
    echo "      The tool can switch register access on (PCI memory decoding) just for the read"
    echo "      and switch it back off afterwards."
    if [[ $YES -eq 0 ]] && ask "Do that?"; then run_mod enable_mem=1
    elif [[ $YES -eq 1 && "${ALLOW_ENABLE_MEM:-0}" == 1 ]]; then run_mod enable_mem=1; fi
  fi
  if grep -q "done ret=0" "$log"; then
    ok "$g: done"; DONE+=("$g")
  elif grep -q "abort lock-differs" "$log"; then
    ok "$g: status registers saved (fuse rows not read)"; DONE+=("$g")
  elif grep -q "abort not-TU106" "$log"; then
    ok "$g: not a TU106 after all - skipped (only the chip ID was read)"; rm -f "$log"
  elif grep -q "abort gpu-not-responding" "$log"; then
    warn "$g: the GPU did not answer (it may be powered down). Nothing was changed."
    echo "      Please run the tool again with a program using the GPU (e.g. nvidia-smi -l 1"
    echo "      in another window)."
  elif [[ ! -s "$log" ]]; then
    warn "$g: the module did not run: $(head -c 300 "$WORK/insmod.err")"; dmesg | tail -3 | sed 's/^/      /'
  else
    warn "$g: stopped safely: $(grep -oE 'abort [^ ]+.*' "$log" | head -1)"
  fi
done
[[ ${#DONE[@]} -gt 0 ]] || die "no TU106 GPU could be read - see the messages above. Nothing was changed."

# ---------------------------------------------------------------- 7. results
b "7/7  Writing your results"
SEND="$OUTDIR/SEND_THIS_FILE.txt"; FULL="$OUTDIR/private/FULL_report_keep_private.txt"
{ echo "# tu106_fuse_dump v$VERSION  $(date -u +%F)  kernel $KREL"
  echo "# drivers: $(lsmod | awk '$1=="nvidia"||$1=="nouveau"{print $1}' | tr '\n' ' ')"
  if [[ -r /proc/driver/nvidia/version ]]; then echo "# $(head -1 /proc/driver/nvidia/version | cut -c1-80)"; fi
  for g in ${OTHER[@]+"${OTHER[@]}"}; do echo "# not TU106, not touched: $g 10de:$(sed s/^0x// /sys/bus/pci/devices/$g/device)"; done
} > "$SEND"
cp "$SEND" "$FULL"
for g in "${DONE[@]}"; do
  name="$(echo "$g" | tr ':' '_')"; log="$OUTDIR/private/dmesg_${name}.txt"
  info="$OUTDIR/private/info_${name}.txt"
  { if command -v nvidia-smi >/dev/null 2>&1; then
      nvidia-smi -i "$g" --query-gpu=name,vbios_version,memory.total,ecc.mode.current --format=csv,noheader 2>/dev/null \
        | awk -F', ' 'NF>=3{print "name="$1; print "vbios="$2; print "memory_total="$3; print "ecc_mode="$4}' || true
    fi
    sp="/sys/bus/pci/devices/$g"
    if [[ -r "$sp/current_link_speed" ]]; then
      echo "pcie_link=$(cat "$sp/current_link_speed") x$(cat "$sp/current_link_width") (max $(cat "$sp/max_link_speed") x$(cat "$sp/max_link_width"))"
    fi
    echo "lspci_name=$(lspci -s "$g" 2>/dev/null | sed 's/^[^ ]* [^:]*: //')"
  } > "$info" 2>/dev/null || true
  PCIIDS=""; for f in /usr/share/misc/pci.ids /usr/share/hwdata/pci.ids /usr/share/pci.ids; do if [[ -r $f ]]; then PCIIDS=$f; break; fi; done
  echo "   $g:"; { python3 "$WORK/analyze.py" "$log" --info "$info" ${PCIIDS:+--pciids "$PCIIDS"} || true; } | sed 's/^/     /'
  [[ -f "$OUTDIR/private/SHARE_${name}.txt" ]] || continue
  vb="$(grep -m1 '^name=' "$info" 2>/dev/null | cut -d= -f2- || true)"
  { echo; echo "################ GPU $g  $(lspci -s "$g" | sed 's/^[^ ]* [^:]*: //' | cut -c1-80)  $vb"
    cat "$OUTDIR/private/SHARE_${name}.txt"; } >> "$SEND"
  { echo; echo "################ GPU $g  $vb"; cat "$OUTDIR/private/report_FULL_${name}.txt"; } >> "$FULL"
  rm -f "$OUTDIR/private/SHARE_${name}.txt" "$OUTDIR/private/report_FULL_${name}.txt"
done
[[ -n "${SUDO_USER:-}" ]] && chown -R "$SUDO_USER": "$OUTDIR" || true
b "Finished. Thank you!"
echo "   Please send this ONE file (per-die ID data already removed):"
printf '\n      \033[1;32m%s\033[0m\n\n' "$SEND"
echo "   Keep the 'private' folder to yourself."
echo
echo "   Keep this file for your own records and for comparing against dumps from other"
echo "   TU106 cards. Only post the SEND_THIS_FILE.txt version, never the private folder."
