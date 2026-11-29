@ My Lab on the Paradise's board: the panel's lines as the Paradise has them, put in order
@ before every transfer to the panel.
@
@ My Lab sends to its panel through two functions in the program RAM, reached over two small
@ jumps in the flash. Those jumps come here instead, and from here on to the functions. What is
@ set is what the Paradise's own firmware has on port 1 once its screen is on (examples/pins.rs):
@ the function and pull fields of P1.5 to P1.11, and P1.5 (the panel's chip select), P1.9 (its
@ power) and P1.11 as outputs held low. P1.10 stays the frame signal's input.
  .syntax unified
  .thumb
  .global pins_a
  .thumb_func
pins_a:
  push {r0, r1, r2, lr}
  bl set
  pop {r0, r1, r2, lr}
  ldr r12, to_a
  bx r12
  .global pins_b
  .thumb_func
pins_b:
  push {r0, r1, r2, lr}
  bl set
  pop {r0, r1, r2, lr}
  ldr r12, to_b
  bx r12
  .thumb_func
set:
  ldr r0, =0x40019000
  ldr r2, =0x00FFFC00        @ the two-bit fields of pins 5 to 11
  ldr r1, [r0, #0x08]
  bics r1, r2
  ldr r12, =(0x55995800 & 0x00FFFC00)
  orr r1, r12
  str r1, [r0, #0x08]
  ldr r1, [r0, #0x34]
  bics r1, r2
  ldr r12, =(0x55540140 & 0x00FFFC00)
  orr r1, r12
  str r1, [r0, #0x34]
  ldr r1, [r0, #0x00]
  bic r1, r1, #0xA20         @ P1.5, P1.9, P1.11 low
  str r1, [r0, #0x00]
  ldr r1, [r0, #0x04]
  orr r1, r1, #0xA20         @ ... and outputs
  str r1, [r0, #0x04]
  bx lr
  .align 2
  .ltorg
  .align 2
to_a: .word 0                @ filled in: where the first jump went
to_b: .word 0                @ ... and the second
