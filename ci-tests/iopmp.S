# IOPMP test for spike --isa=rv64gc --iopmp -p2: rule matching, the error
# capture record (also for AMOs and SC), the interrupt, locks, per-hart
# RRIDs, and IOPMP writes taking effect on addresses already held by the TLB or
# the instruction cache of either hart.

#define IOPMP           0x10200000
#define HWCFG0          (IOPMP + 0x08)
#define HWCFG1          (IOPMP + 0x0c)
#define MDLCK           (IOPMP + 0x40)
#define MDCFGLCK        (IOPMP + 0x48)
#define ENTRYLCK        (IOPMP + 0x4c)
#define ERR_CFG         (IOPMP + 0x60)
#define ERR_INFO        (IOPMP + 0x64)
#define ERR_REQADDR     (IOPMP + 0x68)
#define ERR_REQID       (IOPMP + 0x70)
#define MDCFG(m)        (IOPMP + 0x800 + 4 * (m))
#define SRCMD_EN(s)     (IOPMP + 0x1000 + 32 * (s))
#define ENTRY_ADDR(i)   (IOPMP + 0x2000 + 16 * (i))
#define ENTRY_CFG(i)    (IOPMP + 0x2008 + 16 * (i))

#define R               1
#define W               2
#define X               4
#define NA4             (2 << 3)
#define NAPOT           (3 << 3)
#define NAPOT_ADDR(base, size)  (((base) | ((size) / 2 - 1)) >> 2)

#define IOPMP_IRQ       13
#define PLIC_PRIORITY(n) (0x0c000000 + 4 * (n))
#define PLIC_ENABLE0    0x0c002000
#define PLIC_THRESHOLD0 0x0c200000

#define DRAM            0x80000000
#define PAGE_A          0x80100000
#define PAGE_B          0x80101000
#define WORD_C          0x80102000
#define PAGE_D          0x80103000
#define PAGE_E          0x80104000
#define UNMATCHED       0x90000000

# ERR_INFO: v, ttype and etype
#define INFO(ttype, etype)  (1 | ((ttype) << 1) | ((etype) << 4))

.macro wr addr, val
  li t0, \addr
  li t1, \val
  sw t1, 0(t0)
.endm

.macro rd reg, addr
  li t0, \addr
  lwu \reg, 0(t0)
.endm

# fail with \code unless \reg == \val
.macro expect reg, val, code
  li t2, \val
  li a7, \code
  bne \reg, t2, fail
.endm

# the last access trapped with \cause (0: did not trap)
.macro expect_trap cause, code
  expect s10, \cause, \code
  li s10, 0
.endm

# the captured violation, then acknowledge it; \reqid < 0 skips ERR_REQID
.macro expect_err info, addr, reqid, code
  rd t3, ERR_INFO
  expect t3, \info, \code
  rd t3, ERR_REQADDR
  expect t3, (\addr) >> 2, \code
  .if \reqid >= 0
  rd t3, ERR_REQID
  expect t3, \reqid, \code
  .endif
  wr ERR_INFO, 1
.endm

.macro expect_meip val, code
  csrr t3, mip
  srli t3, t3, 11
  andi t3, t3, 1
  expect t3, \val, \code
.endm

.option norvc
.option norelax
.section .text.init
.globl _start
_start:
  la t0, trap
  csrw mtvec, t0
  li s10, 0
  csrr a0, mhartid
  bnez a0, hart1

  rd t3, HWCFG1
  expect t3, (512 << 16) | 32, 1

  # MD 0 (RRID 0): entries 0-3, MD 1 (RRID 1): entries 4-5
  wr ENTRY_ADDR(0), NAPOT_ADDR(PAGE_A, 0x1000)
  wr ENTRY_CFG(0), NAPOT | R
  wr ENTRY_ADDR(1), NAPOT_ADDR(PAGE_B, 0x1000)
  wr ENTRY_CFG(1), NAPOT
  wr ENTRY_ADDR(2), WORD_C >> 2
  wr ENTRY_CFG(2), NA4 | R | W
  wr ENTRY_ADDR(3), NAPOT_ADDR(DRAM, 0x2000000)
  wr ENTRY_CFG(3), NAPOT | R | W | X
  wr ENTRY_ADDR(4), NAPOT_ADDR(PAGE_A, 0x1000)
  wr ENTRY_CFG(4), NAPOT | R | W
  wr ENTRY_ADDR(5), NAPOT_ADDR(DRAM, 0x2000000)
  wr ENTRY_CFG(5), NAPOT | R | W | X
  wr MDCFG(0), 4
  li t3, 1
1:
  slli t0, t3, 2
  li t1, MDCFG(0)
  add t0, t0, t1
  li t1, 6
  sw t1, 0(t0)
  addi t3, t3, 1
  li t1, 8
  bltu t3, t1, 1b
  wr SRCMD_EN(0), 1 << 1
  wr SRCMD_EN(1), 1 << 2

  # the IOPMP interrupt is PLIC source 13, routed to hart 0 M-mode
  wr PLIC_PRIORITY(IOPMP_IRQ), 1
  wr PLIC_ENABLE0, 1 << IOPMP_IRQ
  wr PLIC_THRESHOLD0, 0

  wr ERR_CFG, 2
  wr HWCFG0, 1
  rd t3, HWCFG0
  andi t3, t3, 1
  expect t3, 1, 2

  la t0, go
  li t1, 1
  sw t1, 0(t0)

  # read-only page
  li t0, PAGE_A
  lw t3, 0(t0)
  expect_trap 0, 3
  sw zero, 0(t0)
  expect_trap 7, 4
  expect_meip 1, 5
  expect_err INFO(2, 2), PAGE_A, 0, 6
  expect_meip 0, 7
  li t0, PAGE_A
  jalr ra, 0(t0)
  expect_trap 1, 8
  expect_err INFO(3, 3), PAGE_A, 0, 9

  # no permission
  li t0, PAGE_B
  lw t3, 0(t0)
  expect_trap 5, 10
  expect_err INFO(1, 1), PAGE_B, 1 << 16, 11

  # partial hit on the NA4 entry
  li t0, WORD_C
  lw t3, 0(t0)
  sw t3, 0(t0)
  expect_trap 0, 12
  ld t3, 0(t0)
  expect_trap 5, 13
  expect_err INFO(1, 4), WORD_C, 2 << 16, 14

  # an AMO needs read and write permission and is reported as a write
  wr ENTRY_CFG(1), NAPOT | W
  li t0, PAGE_B
  amoadd.w t3, zero, (t0)
  expect_trap 7, 40
  expect_err INFO(2, 2), PAGE_B, 1 << 16, 41
  wr ENTRY_CFG(1), NAPOT

  # an SC without a reservation writes nothing, so the IOPMP sees nothing
  li t0, PAGE_A
  sc.w t3, zero, (t0)
  expect_trap 0, 42
  expect t3, 1, 43
  rd t3, ERR_INFO
  andi t3, t3, 1
  expect t3, 0, 44

  # no rule
  li t0, UNMATCHED
  lw t3, 0(t0)
  expect_trap 5, 15
  expect_err INFO(1, 5), UNMATCHED, -1, 16

  # only the first violation is captured, and no interrupt without ERR_CFG.ie
  wr ERR_CFG, 0
  li t0, PAGE_A
  sw zero, 0(t0)
  expect_trap 7, 17
  li t0, PAGE_B
  lw t3, 0(t0)
  expect_trap 5, 18
  expect_meip 0, 19
  expect_err INFO(2, 2), PAGE_A, 0, 20
  wr ERR_CFG, 2

  # a page in the TLB loses its permission
  li t0, PAGE_D
  lw t3, 0(t0)
  expect_trap 0, 21
  wr ENTRY_ADDR(2), NAPOT_ADDR(PAGE_D, 0x1000)
  wr ENTRY_CFG(2), NAPOT
  li t0, PAGE_D
  lw t3, 0(t0)
  expect_trap 5, 22
  expect_err INFO(1, 1), PAGE_D, 2 << 16, 23

  # code in the instruction cache loses its execute permission
  li t0, PAGE_E
  li t1, 0x00008067       # ret
  sw t1, 0(t0)
  fence.i
  jalr ra, 0(t0)
  expect_trap 0, 24
  wr ENTRY_ADDR(1), NAPOT_ADDR(PAGE_E, 0x1000)
  wr ENTRY_CFG(1), NAPOT | R
  li t0, PAGE_E
  jalr ra, 0(t0)
  expect_trap 1, 25
  expect_err INFO(3, 3), PAGE_E, 1 << 16, 26

  # locks
  wr ENTRYLCK, 1 << 1
  wr ENTRYLCK, 0
  rd t3, ENTRYLCK
  expect t3, 1 << 1, 27
  wr ENTRY_CFG(0), NAPOT | R | W
  rd t3, ENTRY_CFG(0)
  expect t3, NAPOT | R, 28
  wr MDCFGLCK, (1 << 1) | 1
  wr MDCFGLCK, 4 << 1
  rd t3, MDCFGLCK
  expect t3, (1 << 1) | 1, 29
  wr MDCFG(0), 5
  rd t3, MDCFG(0)
  expect t3, 4, 30
  wr MDLCK, 1 << 2
  wr SRCMD_EN(1), 0
  rd t3, SRCMD_EN(1)
  expect t3, 1 << 2, 31
  wr SRCMD_EN(0), (1 << 1) | 1
  wr SRCMD_EN(0), 0
  rd t3, SRCMD_EN(0)
  expect t3, (1 << 1) | 1, 32

  # revoke the write that hart 1 has done to PAGE_A, unless hart 1 already failed
3:
  la t0, done
  lw t3, 0(t0)
  bnez t3, 4f
  la t0, ready
  lw t3, 0(t0)
  beqz t3, 3b
  wr ENTRY_CFG(4), NAPOT | R
  la t0, revoked
  li t1, 1
  sw t1, 0(t0)

  # hart 1 reports through done
4:
  la t0, done
2:
  lw t3, 0(t0)
  beqz t3, 2b
  expect t3, 1, 33
  expect_err INFO(2, 2), PAGE_A, 1 | (4 << 16), 37

  li a7, 0
  j exit

# RRID 1 may write PAGE_A and read PAGE_B; once hart 0 revokes the write,
# writing PAGE_A traps although the page is in the TLB of hart 1
hart1:
  la t0, go
1:
  lw t3, 0(t0)
  beqz t3, 1b
  li t4, 2
  li t0, PAGE_A
  sw zero, 0(t0)
  bnez s10, 3f
  li t0, PAGE_B
  lw t3, 0(t0)
  bnez s10, 3f
  la t0, ready
  li t1, 1
  sw t1, 0(t0)
  la t0, revoked
2:
  lw t3, 0(t0)
  beqz t3, 2b
  li t4, 3
  li t0, PAGE_A
  sw zero, 0(t0)
  li t1, 7
  bne s10, t1, 3f
  li t4, 1
3:
  la t0, done
  sw t4, 0(t0)
4:
  wfi
  j 4b

fail:
exit:
  slli a7, a7, 1
  ori a7, a7, 1
  la t0, tohost
  sd a7, 0(t0)
1:
  j 1b

# s10 = mcause; resume after the faulting instruction, or at ra after a fetch fault
.align 2
trap:
  csrr s10, mcause
  li t6, 1
  beq s10, t6, 1f
  csrr t6, mepc
  addi t6, t6, 4
  csrw mepc, t6
  mret
1:
  csrw mepc, ra
  mret

.data
go:      .word 0
ready:   .word 0
revoked: .word 0
done:    .word 0

.section .tohost,"aw",@progbits
.balign 64
.globl tohost
tohost:
  .dword 0
.balign 64
.globl fromhost
fromhost:
  .dword 0
