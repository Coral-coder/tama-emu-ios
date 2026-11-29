@ The quick way into the flash app: B and C held while the toy starts (the reset button, or a
@ key that wakes it from its sleep: both run the first program from its start).
@
@ This sits behind the toy's first program (the part the chip's own loader copies into the
@ program RAM) and is entered instead of it: the reset vector points here. With B (P0.11) and
@ C (P0.10) held down and A (P0.9) up it copies the flash app of the rescue area (0xFF0000, its load table at
@ 0xFFE000) over the program RAM and starts it; else it goes on to the program's own start.
@ "A up" makes pins that read all low (no pull-ups yet, port not clocked) the normal start.
  .syntax unified
  .thumb
  .global hook
  .thumb_func
hook:
  @ A ROM that is still being tried out (the word `toggle` set): every second start in a row
  @ without the power going is the flash app, keys or no keys. The mark lives in the mailbox RAM,
  @ which a reset keeps and a loss of power or the deep sleep clears. So: a dark screen, press
  @ reset once, and the toy is in the flash app; press it again for the ROM.
  ldr r0, toggle
  cbz r0, keys
  ldr r0, =0x20000FFC
  ldr r1, [r0]
  ldr r2, =0x31595254        @ "TRY1"
  cmp r1, r2
  bne 5f
  movs r1, #0
  str r1, [r0]
  b flashapp
5:str r2, [r0]
keys:
  @ the three keys as inputs with their pull-ups, as the firmware sets them later: right after a
  @ reset they are not, and read as anything
  ldr r0, =0x40018000
  ldr r1, [r0, #0x04]
  bic r1, r1, #0xE00         @ P0.9, P0.10, P0.11: inputs
  str r1, [r0, #0x04]
  ldr r1, [r0, #0x08]
  bic r1, r1, #0x00FC0000    @ ... as plain pins
  str r1, [r0, #0x08]
  ldr r1, [r0, #0x34]
  bic r1, r1, #0x00FC0000
  orr r1, r1, #0x00540000    @ ... pulled up
  str r1, [r0, #0x34]
  ldr r2, =200000            @ let them settle
6:subs r2, #1
  bne 6b
  ldr r2, =2000000           @ the keys have to stay down all this time: a hold, not a press
1:ldr r1, [r0]               @ (some twenty million cycles: one to two seconds at the speed the
  tst r1, #0x800             @ chip starts with, less once its clock is turned up)
  bne normal                 @ B (P0.11) up: the normal start
  tst r1, #0x400
  bne normal                 @ C (P0.10) up: the normal start
  tst r1, #0x200
  beq normal                 @ A (P0.9) down too, or nothing reads high: the normal start
  subs r2, #1
  bne 1b
flashapp:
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
@ As Paramix's own start stub starts a program (its menu's DOWNLOAD starts this same flash app
@ this way, on real toys): the 64 KB into the program RAM, then a reset asked of the core itself.
@ That reset puts every peripheral back as after power-on, keeps the program RAM and starts what
@ is in it. Jumping straight into the app instead (as this did before) left the chip as its
@ loader had it, and the app's serial line stayed dead.
copy:
  movs r0, #0
  mov r5, #0x10000
3:ldr r1, [r4, r0]
  str r1, [r0]
  adds r0, #4
  cmp r0, r5
  blo 3b
  dsb
  isb
  ldr r0, =0xE000ED08        @ VTOR = 0, as after a real reset
  movs r1, #0
  str r1, [r0]
  ldr r0, =0xE000ED0C        @ AIRCR: keep the priority grouping, SYSRESETREQ
  ldr r1, [r0]
  and r1, r1, #0x700
  ldr r2, =0x05FA0004
  orrs r1, r2
  str r1, [r0]
  dsb
4:b 4b
  .ltorg
  .align 2
copy_end:
  .ltorg
  .align 2
toggle:   .word 0            @ filled in: 1 for a ROM that is being tried out
original: .word 0            @ filled in: the program's own reset address
