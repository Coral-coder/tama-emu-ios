  .syntax unified
  .thumb
  .section .text.hook,"ax"
  @ entry 1: each step of the game's time processing (both its call sites); our care after it
  .global minute
  .thumb_func
minute:
  push {r4, lr}
  bl 0x100134bc
  push {r0, r1}
  bl tick
  pop {r0, r1}
  pop {r4, pc}
  @ the home screen's update handler (its scene table pointer is moved here)
  .org 0x20
  .global home_update
  .thumb_func
home_update:
  push {r0-r3, r12, lr}
  bl touched
  pop {r0-r3, r12, lr}
  b.w 0x1001b300
  @ the space screen's update handler (its scene table pointer is moved here)
  .org 0x40
  .global space_update
  .thumb_func
space_update:
  push {r0-r3, r12, lr}
  bl touched
  pop {r0-r3, r12, lr}
  b.w 0x1001b688
  @ the field screen's update handler (its scene table pointer is moved here)
  .org 0x60
  .global field_update
  .thumb_func
field_update:
  push {r0-r3, r12, lr}
  bl touched
  pop {r0-r3, r12, lr}
  b.w 0x1001aad8
  @ the cell screen's update handler (its scene table pointer is moved here)
  .org 0x80
  .global cell_update
  .thumb_func
cell_update:
  push {r0-r3, r12, lr}
  bl touched
  pop {r0-r3, r12, lr}
  b.w 0x10019f5c
  @ the field2 screen's update handler (its scene table pointer is moved here)
  .org 0xa0
  .global field2_update
  .thumb_func
field2_update:
  push {r0-r3, r12, lr}
  bl touched
  pop {r0-r3, r12, lr}
  b.w 0x1001a400
