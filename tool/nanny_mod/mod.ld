SECTIONS { . = 0x100C0000; .text : { *(.text.hook) *(.text*) *(.rodata*) } }
