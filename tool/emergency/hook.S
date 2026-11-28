@ The emergency way into the flash app: B held while the toy is reset.
@
@ This sits behind the toy's first program (the part the chip's own loader copies into the
@ program RAM) and is entered instead of it: the reset vector points here. With B (P0.11) held
@ down and A (P0.9) up it copies the flash app of the rescue area (0xFF0000, its load table at
@ 0xFFE000) over the program RAM and starts it; else it goes on to the program's own start.
@ "A up" makes pins that read all low (no pull-ups yet, port not clocked) the normal start.
  .syntax unified
  .thumb
  .global hook
  .thumb_func
hook:
  ldr r2, =100000            @ let the lines settle
1:subs r2, #1
  bne 1b
  ldr r0, =0x40018000
  ldr r1, [r0]
  tst r1, #0x800             @ B up: the normal start
  bne normal
  tst r1, #0x200             @ A down too, or nothing reads high: the normal start
  beq normal
  ldr r0, =0x60FFE000        @ a flash app there?
  ldr r2, [r0]
  ldr r3, =0x494E4F53        @ "SONI"
  cmp r2, r3
  bne normal
  ldr r4, [r0, #0x10]
  ldr r3, =0x60FF0000
  cmp r4, r3
  bne normal
  ldr r5, [r0, #0x14]        @ its length
  cmp r5, #0x10000
  bhi normal
  cpsid i
  adr r0, copy               @ the copy runs from the work RAM: it writes over this program
  ldr r1, =0x1801F800
  movs r2, #(copy_end - copy)
2:ldrb r3, [r0], #1
  strb r3, [r1], #1
  subs r2, #1
  bne 2b
  ldr r6, =0x1801F801
  bx r6
normal:
  ldr r0, original
  bx r0
  .align 2
copy:
  movs r0, #0
3:ldr r1, [r4, r0]
  str r1, [r0]
  adds r0, #4
  cmp r0, r5
  blo 3b
  dsb
  isb
  movs r0, #0
  ldr r1, [r0]
  msr msp, r1
  ldr r1, [r0, #4]
  bx r1
  .align 2
copy_end:
  .ltorg
  .align 2
original: .word 0            @ filled in: the program's own reset address
