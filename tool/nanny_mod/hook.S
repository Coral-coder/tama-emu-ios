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
  b.w home_screen
  @ the space screen's update handler (its scene table pointer is moved here)
  .org 0x40
  .global space_update
  .thumb_func
space_update:
  b.w space_screen
  @ the field screen's update handler (its scene table pointer is moved here)
  .org 0x60
  .global field_update
  .thumb_func
field_update:
  b.w field_screen
  @ the cell screen's update handler (its scene table pointer is moved here)
  .org 0x80
  .global cell_update
  .thumb_func
cell_update:
  b.w cell_screen
  @ the field2 screen's update handler (its scene table pointer is moved here)
  .org 0xa0
  .global field2_update
  .thumb_func
field2_update:
  b.w field2_screen
  @ the farewell screen's update handler (its scene table pointer is moved here)
  .org 0xc0
  .global dead_update
  .thumb_func
dead_update:
  b.w dead_screen
